import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../app.dart';
import '../net/device.dart';
import '../net/files.dart';
import '../net/smb_login.dart';
import 'library.dart';
import 'models.dart';

enum DownloadState { waiting, loading, paused, failed, done }

/// One film or episode kept on this device.
class Download {
  Download(this.title, this.folder, {this.state = DownloadState.waiting, this.size = 0, this.got = 0, this.added = 0, this.base});

  /// The title as it was when asked for, with this one file. It stays usable
  /// when the server, or the folder in Settings, is gone.
  final Title title;

  /// Folder name below the downloads folder.
  final String folder;

  /// The downloads folder on another drive; null when it is the device's own.
  final String? base;
  DownloadState state;

  /// On a drive that is not plugged in. The file is not lost.
  bool get away => base != null && !Directory(base!).parent.existsSync();

  /// Bytes of the video, and how many of them are here.
  int size, got;
  final int added;
  String? problem;
  bool _removed = false;

  VideoItem get item => title.items.single;

  /// Where the video comes from. Watch progress is remembered by this too.
  String get source => item.path;
  double get fraction => size <= 0 ? 0 : (got / size).clamp(0, 1).toDouble();

  Map<String, dynamic> toJson() => {
    'title': title.toJson(),
    'folder': folder,
    'state': state == DownloadState.loading ? DownloadState.waiting.name : state.name,
    'size': size,
    'added': added,
    if (base != null) 'base': base,
    if (problem != null) 'problem': problem,
  };
}

/// What a download would do to the space where it goes. [away]: the chosen drive
/// is not there. [tooBig]: a FAT32 drive can't hold it; [unsure]: it might be one.
typedef Space = ({int size, int free, bool away, bool tooBig, bool unsure});

const _fat32Problem = 'The drive is FAT32, which can\'t hold files over 4 GB.';

/// Space that downloads leave untouched; a full device misbehaves.
const spareBytes = 500 << 20;

/// Copies films to this device, one after another, and keeps track of them.
/// Listeners hear about the list; [progress] ticks while bytes arrive.
class Downloads extends ChangeNotifier {
  Downloads(this.library);
  final Library library;

  final progress = ValueNotifier<int>(0);
  final _all = <String, Download>{};

  /// Newest first.
  List<Download> get all => _all.values.toList()..sort((a, b) => b.added.compareTo(a.added));
  Download? operator [](String source) => _all[source];
  bool get busy => _all.values.any((d) => d.state == DownloadState.loading || d.state == DownloadState.waiting);

  String get folder => p.join(library.root.path, 'downloads');
  File get _list => File(p.join(library.root.path, 'downloads.json'));
  String _dir(Download d) => p.join(d.base ?? folder, d.folder);

  /// Where a new download goes.
  String? get _newBase => library.downloadPlace == null ? null : p.join(library.downloadPlace!, 'downloads');
  String get target => _newBase ?? folder;

  /// The drive [base] is on, or null when it can't be told.
  Future<Storage?> _driveOf(String base) async =>
      (await storages()).where((s) => p.isWithin(s.path, base)).firstOrNull;
  String _file(Download d, String source) => p.join(_dir(d), source.split(RegExp(r'[/\\]')).last);

  /// The copy on this device, once it is complete.
  String? local(String source) {
    final d = _all[source];
    return d == null || d.state != DownloadState.done || d.away ? null : _file(d, source);
  }

  /// What to play: the copy when there is one.
  String sourceOf(String path) => local(path) ?? path;

  String? localSubtitle(String video, String subtitle) {
    final d = _all[video];
    if (d == null) return null;
    final f = _file(d, subtitle);
    return File(f).existsSync() ? f : null;
  }

  /// Titles with at least one complete download, newest first.
  List<Title> titles() {
    final out = <String, Title>{};
    for (final d in all) {
      if (d.state != DownloadState.done || d.away) continue;
      final known = library.titles.where((t) => t.id == d.title.id).firstOrNull;
      if (known != null) {
        out[d.title.id] = known;
        continue;
      }
      // Gone from the library: put the downloaded files together again.
      final t = out[d.title.id];
      if (t == null) {
        out[d.title.id] = Title.fromJson(d.title.toJson());
      } else {
        t.items.add(d.item);
      }
    }
    return out.values.toList();
  }

  Future<void> load() async {
    try {
      if (!await _list.exists()) return;
      for (final j in jsonDecode(await _list.readAsString()) as List) {
        final m = j as Map<String, dynamic>;
        final d = Download(
          Title.fromJson(m['title'] as Map<String, dynamic>),
          m['folder'] as String,
          state: DownloadState.values.byName(m['state'] as String),
          size: m['size'] as int,
          added: m['added'] as int,
          base: m['base'] as String?,
        )..problem = m['problem'] as String?;
        final full = File(_file(d, d.source)), part = File('${full.path}.part');
        if (d.away) {
          // Nothing can be checked; it is believed as it was.
          if (d.state == DownloadState.done) d.got = d.size;
        } else if (await full.exists()) {
          d
            ..state = DownloadState.done
            ..got = d.size;
        } else {
          if (d.state == DownloadState.done) {
            d
              ..state = DownloadState.failed
              ..problem = 'The file is no longer on this device.';
          }
          if (await part.exists()) d.got = await part.length();
        }
        _all[d.source] = d;
      }
    } on Object catch (e) {
      debugPrint('Could not read the downloads: $e');
    }
  }

  Future<void> _writes = Future.value();
  Future<void> _save() {
    final text = jsonEncode([for (final d in _all.values) d.toJson()]);
    return _writes = _writes.then((_) async {
      try {
        final tmp = File('${_list.path}.tmp');
        await tmp.writeAsString(text, flush: true);
        await tmp.rename(_list.path);
      } on FileSystemException catch (e) {
        debugPrint('Could not save the downloads: $e');
      }
    });
  }

  Future<void> flush() => _writes;

  /// Size of [item] and the room for it. Throws when the server can't be asked.
  Future<Space> room(VideoItem item) async {
    await SmbLogin.connectSaved([item.path]);
    final size = (await factsOf(item.path).timeout(const Duration(seconds: 45))).size;
    final base = _newBase;
    if (base != null && !await Directory(library.downloadPlace!).exists()) {
      return (size: size, free: 0, away: true, tooBig: false, unsure: false);
    }
    await Directory(target).create(recursive: true);
    // What is queued already for the same drive will need its share.
    final promised = _all.values.fold<int>(
      0,
      (a, d) => d.state == DownloadState.done || d.base != base ? a : a + max(0, d.size - d.got),
    );
    final drive = base == null ? null : await _driveOf(base);
    final big = size > fat32Limit;
    return (
      size: size,
      free: max(0, await freeBytes(target) - promised),
      away: false,
      tooBig: big && drive?.fat32 == true,
      unsure: big && base != null && drive?.fat32 == null,
    );
  }

  Future<void> add(Title title, VideoItem item, int size) async {
    if (_all.containsKey(item.path)) return;
    final one = Title.fromJson({
      ...title.toJson(),
      'items': [item.toJson()],
    });
    _all[item.path] = Download(
      one,
      sha1.convert(utf8.encode(item.path)).toString().substring(0, 16),
      size: size,
      added: DateTime.now().millisecondsSinceEpoch,
      base: _newBase,
    );
    notifyListeners();
    await _save();
    unawaited(start());
  }

  void pause(Download d) {
    d.state = DownloadState.paused;
    if (d == _current) _client?.close(force: true);
    notifyListeners();
    _save();
  }

  void resume(Download d) {
    d
      ..state = DownloadState.waiting
      ..problem = null;
    notifyListeners();
    _save();
    unawaited(start());
  }

  /// Tries again what failed, typically because the server was out of reach.
  void retryFailed() {
    for (final d in _all.values.where((d) => d.state == DownloadState.failed).toList()) {
      resume(d);
    }
  }

  Future<void> remove(Download d) async {
    d._removed = true;
    _all.remove(d.source);
    notifyListeners();
    await _save();
    // The one being written is cleared away once its file is closed.
    if (d == _current) {
      _client?.close(force: true);
    } else {
      await _delete(d);
    }
  }

  Future<void> _delete(Download d) async {
    try {
      final dir = Directory(_dir(d));
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException catch (e) {
      debugPrint('Could not delete ${d.folder}: $e');
    }
  }

  Download? _current;
  HttpClient? _client;
  bool _running = false;

  /// Works through the queue.
  Future<void> start() async {
    if (_running) return;
    _running = true;
    try {
      while (true) {
        final next = all.reversed.where((d) => d.state == DownloadState.waiting).firstOrNull;
        if (next == null) break;
        await keepDownloading(next.title.name);
        // Paused or removed while the device was being asked.
        if (next.state == DownloadState.waiting && !next._removed) await _fetch(next);
      }
    } finally {
      _running = false;
      await doneDownloading();
    }
  }

  Future<void> _fetch(Download d) async {
    _current = d;
    d
      ..state = DownloadState.loading
      ..problem = null;
    notifyListeners();
    RandomAccessFile? out;
    final client = _client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      if (d.away) throw const _Problem('The drive is not connected.');
      await Directory(_dir(d)).create(recursive: true);
      final full = File(_file(d, d.source)), part = File('${full.path}.part');
      await SmbLogin.connectSaved([d.source]);
      d.size = (await factsOf(d.source).timeout(const Duration(seconds: 45))).size;
      d.got = await part.exists() ? await part.length() : 0;
      // The file on the server was replaced by a smaller one.
      if (d.got > d.size) d.got = 0;
      if (d.base != null && d.size > fat32Limit && (await _driveOf(d.base!))?.fat32 == true) {
        throw const _Problem(_fat32Problem);
      }
      if (await freeBytes(_dir(d)) < d.size - d.got + spareBytes) throw const _Problem('Not enough space on this device.');
      // Subtitles first: they are small, and a finished film then has them.
      for (final s in d.item.subtitles) {
        try {
          await File(_file(d, s.path)).writeAsBytes(await readWhole(s.path));
        } on Exception catch (e) {
          debugPrint('Subtitle ${s.path}: $e');
        }
      }
      if (d.state != DownloadState.loading || d._removed) return;
      if (d.got < d.size || d.size == 0) {
        final request = await client.getUrl(Uri.parse(streams.copyUrl(d.source)));
        if (d.got > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=${d.got}-');
        final answer = await request.close();
        if (answer.statusCode != HttpStatus.ok && answer.statusCode != HttpStatus.partialContent) {
          throw const _Problem('The server could not be reached.');
        }
        out = await part.open(mode: d.got > 0 ? FileMode.append : FileMode.write);
        final shown = Stopwatch()..start();
        await for (final bytes in answer.timeout(const Duration(seconds: 90))) {
          await out.writeFrom(bytes);
          d.got += bytes.length;
          if (shown.elapsedMilliseconds > 500) {
            shown.reset();
            progress.value++;
          }
          if (d.state != DownloadState.loading || d._removed) return;
        }
        await out.close();
        out = null;
      }
      if (d.got != d.size) throw const _Problem('The connection was lost.');
      await part.rename(full.path);
      d.state = DownloadState.done;
    } on Object catch (e) {
      // Pausing and removing cut the connection; that is no failure.
      if (d.state == DownloadState.loading && !d._removed) {
        debugPrint('Download ${d.source}: $e');
        d
          ..state = DownloadState.failed
          ..problem = e is _Problem
              ? e.text
              // "File too large": the drive turned out to be FAT32 after all.
              : e is FileSystemException && e.osError?.errorCode == 27
              ? _fat32Problem
              : e is FileSystemException && (e.osError?.errorCode == 28 || e.osError?.errorCode == 112)
              ? 'Not enough space on this device.'
              : 'The server could not be reached, or the connection was lost.';
      }
    } finally {
      try {
        await out?.close();
      } on FileSystemException {
        // Already closed.
      }
      client.close(force: true);
      _current = null;
      if (d._removed) await _delete(d);
      notifyListeners();
      await _save();
    }
  }
}

class _Problem implements Exception {
  const _Problem(this.text);
  final String text;
}
