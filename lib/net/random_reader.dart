import 'dart:io';
import 'dart:typed_data';

/// Positional reads from one file. SmbChannel has the Android version for shares.
abstract class RandomReader {
  Future<int> length();
  Future<Uint8List> readAt(int offset, int count);
  Future<void> close();
}

typedef ReaderFactory = Future<RandomReader> Function(String path);

/// Local disks and, on Windows, UNC shares.
class FileReader implements RandomReader {
  FileReader._(this._file);
  final RandomAccessFile _file;

  static Future<RandomReader> open(String path) async => FileReader._(await File(path).open());

  @override
  Future<int> length() => _file.length();

  @override
  Future<Uint8List> readAt(int offset, int count) async {
    await _file.setPosition(offset);
    final first = await _file.read(count);
    if (first.length == count) return first;
    final out = BytesBuilder(copy: false)..add(first);
    while (out.length < count) {
      final more = await _file.read(count - out.length);
      if (more.isEmpty) break;
      out.add(more);
    }
    return out.takeBytes();
  }

  @override
  Future<void> close() async {
    try {
      await _file.close();
    } on FileSystemException {
      // The share went away; nothing left to close.
    }
  }
}
