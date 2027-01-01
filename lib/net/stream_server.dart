import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'disk_store.dart';
import 'files.dart';
import 'parallel_reader.dart';
import 'smb_login.dart';

/// Loopback HTTP server that feeds the video engine from [ParallelReader]s.
///
/// Runs in its own isolate so network work never drops an interface frame.
/// Listens on 127.0.0.1 only, and every URL carries a random token.
class StreamServer {
  StreamServer._(this._base);
  final Uri _base;
  final _client = HttpClient()..findProxy = (_) => 'DIRECT';

  /// [diskBytes] is how much of a film may be kept in the temporary folder [disk].
  static Future<StreamServer> start({void Function()? prepare, String? disk, int diskBytes = 0}) async {
    final port = ReceivePort();
    await Isolate.spawn(_serve, (port.sendPort, prepare, disk, diskBytes), debugName: 'stream-server');
    return StreamServer._(Uri.parse(await port.first as String));
  }

  String url(String path) => _url('file', path);

  /// For taking a whole file, apart from anything that is playing.
  String copyUrl(String path) => _url('copy', path);

  /// For a single frame: reads little, and nothing ahead.
  Future<String> peekUrl(String path) async {
    await SmbLogin.connectSaved([path]);
    return _url('peek', path);
  }

  String _url(String verb, String path) {
    final ext = path.contains('.') ? path.substring(path.lastIndexOf('.')).toLowerCase() : '';
    final safeExt = RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(ext) ? ext : '';
    return '$_base/$verb/${base64Url.encode(utf8.encode(path))}$safeExt';
  }

  /// Warms a file so pressing play feels instant. Failures show up on play.
  Future<void> prefetch(String path) async {
    await SmbLogin.connectSaved([path]);
    await _tell('prefetch', path);
  }

  /// Loads enough of the next episode that it starts without a wait.
  Future<void> prepareNext(String path) async {
    await SmbLogin.connectSaved([path]);
    await _tell('prepare', path);
  }

  /// Lets go of the file on the server.
  Future<void> release(String path) => _tell('release', path);

  Future<void> _tell(String verb, String path) async {
    try {
      final res = await (await _client.getUrl(Uri.parse(_url(verb, path)))).close();
      await res.drain<void>();
    } on Exception {
      return;
    }
  }

  Future<Map<String, dynamic>?> stats(String path) async {
    try {
      final res = await (await _client.getUrl(Uri.parse(_url('stats', path)))).close();
      return jsonDecode(await utf8.decodeStream(res)) as Map<String, dynamic>;
    } on Exception {
      return null;
    }
  }
}

Future<void> _serve((SendPort, void Function()?, String?, int) args) async {
  final (ready, prepare, disk, diskBytes) = args;
  prepare?.call();
  final rng = Random.secure();
  final token = List.generate(16, (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.autoCompress = false;
  final readers = <String, ParallelReader>{};

  ParallelReader reader(String path) {
    final r = readers.remove(path) ?? _reader(path, disk, diskBytes);
    readers[path] = r;
    if (readers.length > 4) {
      final old = readers.keys.firstWhere((k) => !readers[k]!.active && k != path, orElse: () => '');
      if (old.isNotEmpty) unawaited(readers.remove(old)!.dispose());
    }
    return r;
  }

  Timer.periodic(const Duration(seconds: 20), (_) {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final r in readers.values) {
      if (!r.active && now - r.lastUsedMs > 60000) unawaited(r.rest());
    }
  });

  ready.send('http://127.0.0.1:${server.port}/$token');

  await for (final req in server) {
    unawaited(_handle(req, token, reader));
  }
}

var _stores = 0;

/// Phones and TV boxes have little memory: 80 MB kept there, 128 MB on a PC.
/// The disk holds more, but only for shares; local files need no help.
ParallelReader _reader(String path, String? folder, int diskBytes) {
  const block = 1 << 19;
  final remote = isRemoteUrl(path) || path.startsWith(r'\\');
  final disk = folder == null || !remote ? null : DiskStore(File(p.join(folder, '${_stores++}.part')), block, diskBytes ~/ block);
  return Platform.isAndroid
      ? ParallelReader(path, open: openReader, readAhead: 96, maxBlocks: 160, disk: disk)
      : ParallelReader(path, open: openReader, readAhead: 128, maxBlocks: 256, disk: disk);
}

Future<void> _handle(HttpRequest req, String token, ParallelReader Function(String) reader) async {
  final res = req.response;
  try {
    final seg = req.uri.pathSegments;
    if (seg.length != 3 || seg[0] != token) {
      res.statusCode = HttpStatus.notFound;
      return await res.close();
    }
    final path = utf8.decode(base64Url.decode(seg[2].split('.').first));
    if (seg[1] == 'copy' || seg[1] == 'peek') {
      // A reader of its own: no disk buffer, which would take the space twice.
      final own = seg[1] == 'copy'
          ? ParallelReader(path, open: openReader, readAhead: 16, maxBlocks: 24)
          : ParallelReader(path, open: openReader, parallel: 2, readAhead: 1, maxBlocks: 8);
      try {
        return await _send(req, own);
      } finally {
        await own.dispose();
      }
    }
    final r = reader(path);
    if (seg[1] == 'prefetch') {
      await r.prefetch();
      return await res.close();
    }
    if (seg[1] == 'prepare') {
      await r.prefetch(blocks: Platform.isAndroid ? 32 : 64);
      return await res.close();
    }
    if (seg[1] == 'release') {
      await r.rest();
      return await res.close();
    }
    if (seg[1] == 'stats') {
      res.write(jsonEncode(r.stats()));
      return await res.close();
    }
    await _send(req, r);
  } on FileSystemException {
    await _fail(res, HttpStatus.notFound);
  } on Exception {
    // The player closes connections on every seek; that is normal.
    await _fail(res, HttpStatus.badGateway);
  } on StateError {
    await _fail(res, HttpStatus.badGateway);
  }
}

Future<void> _send(HttpRequest req, ParallelReader r) async {
  final res = req.response;
  final total = await r.length();
  final range = parseRange(req.headers.value(HttpHeaders.rangeHeader), total);
  res.headers
    ..set(HttpHeaders.acceptRangesHeader, 'bytes')
    ..contentType = ContentType.binary;
  if (range == null) {
    res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
    res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
    return await res.close();
  }
  final (start, end, partial) = range;
  if (partial) {
    res.statusCode = HttpStatus.partialContent;
    res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${end - 1}/$total');
  }
  res.contentLength = end - start;
  if (req.method != 'HEAD') await res.addStream(r.read(start, end));
  await res.close();
}

Future<void> _fail(HttpResponse res, int code) async {
  try {
    res.statusCode = code;
    res.contentLength = 0;
  } catch (_) {
    // Headers already sent.
  }
  try {
    await res.close();
  } catch (_) {
    // Client already gone.
  }
}

/// Returns (start, end exclusive, partial), or null when it can't be satisfied.
(int, int, bool)? parseRange(String? header, int total) {
  final m = header == null ? null : RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
  if (m == null || (m.group(1)!.isEmpty && m.group(2)!.isEmpty)) return (0, total, false);
  if (m.group(1)!.isEmpty) {
    final n = int.parse(m.group(2)!);
    return n == 0 ? null : (max(0, total - n), total, true);
  }
  final start = int.parse(m.group(1)!);
  if (start >= total) return null;
  final end = m.group(2)!.isEmpty ? total : min(total, int.parse(m.group(2)!) + 1);
  return end <= start ? null : (start, end, true);
}
