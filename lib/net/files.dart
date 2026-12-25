import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'random_reader.dart';

typedef Listing = ({List<String> folders, List<String> files});
typedef FileFacts = ({DateTime modified, int size});

/// The only folder on a source that Kodix ever writes to.
const storeFolder = '.kodix';

/// Shares on systems that have no paths for them. See shares!.
abstract class ShareAccess {
  Future<Listing> list(String path);
  Future<FileFacts> facts(String path);

  /// Creates one folder; fine when it is already there.
  Future<void> makeFolder(String path);

  /// Replaces a whole file in one step, so nobody ever reads half of it.
  Future<void> write(String path, Uint8List bytes);
  Future<RandomReader> open(String path);

  /// 0 when it worked, else the matching Windows error number.
  Future<int> connect(String path, String? user, String? password);
  Future<bool> save(String path, String user, String password);
  Future<Map<String, String>> users();

  /// The shared folders of [server].
  Future<List<String>> shareNames(String server, String? user, String? password);
  Future<void> forget(String server);
}

/// Set once per isolate on Android; null on Windows, which opens shares itself.
ShareAccess? shares;

bool isShareUrl(String path) => path.startsWith('smb://');

Future<RandomReader> openReader(String path) => isShareUrl(path) ? shares!.open(path) : FileReader.open(path);

/// Names and types come with the listing itself; nothing is asked per file.
Future<Listing> listFolder(String path) async {
  if (isShareUrl(path)) return shares!.list(path);
  final folders = <String>[], files = <String>[];
  await for (final e in Directory(path).list(followLinks: false).timeout(const Duration(seconds: 30))) {
    if (e is Directory) {
      folders.add(e.path);
    } else if (e is File) {
      files.add(e.path);
    }
  }
  return (folders: folders, files: files);
}

Future<Uint8List> readWhole(String path) async {
  if (!isShareUrl(path)) return File(path).readAsBytes();
  final r = await shares!.open(path);
  try {
    final size = await r.length();
    final out = Uint8List(size);
    for (var at = 0; at < size; at += 1 << 20) {
      final part = await r.readAt(at, min(1 << 20, size - at));
      if (part.isEmpty) throw FileSystemException('Short read', path);
      out.setAll(at, part);
    }
    return out;
  } finally {
    await r.close();
  }
}

Future<FileFacts> factsOf(String path) async {
  if (isShareUrl(path)) return shares!.facts(path);
  final s = await File(path).stat();
  if (s.type == FileSystemEntityType.notFound) throw FileSystemException('Not found', path);
  return (modified: s.modified, size: s.size);
}

/// Films must never be touched, whatever goes wrong elsewhere.
void _onlyInStore(String path) {
  if (!path.split(RegExp(r'[/\\]')).contains(storeFolder)) throw ArgumentError('Kodix does not write here: $path');
}

Future<void> makeFolder(String path) async {
  _onlyInStore(path);
  if (isShareUrl(path)) return shares!.makeFolder(path);
  try {
    await Directory(path).create();
  } on FileSystemException {
    // Where only .kodix itself may be written to, some servers refuse instead
    // of saying that it is there already.
    if (!await Directory(path).exists()) rethrow;
  }
}

final _device = Random().nextInt(1 << 32).toRadixString(36);
var _writes = 0;

Future<void> writeWhole(String path, Uint8List bytes) async {
  _onlyInStore(path);
  if (isShareUrl(path)) return shares!.write(path, bytes);
  final tmp = File('$path.$_device${_writes++}.tmp');
  try {
    await tmp.writeAsBytes(bytes);
    await tmp.rename(path);
  } on FileSystemException {
    try {
      await tmp.delete();
    } on FileSystemException {
      // It may never have been created.
    }
    rethrow;
  }
}
