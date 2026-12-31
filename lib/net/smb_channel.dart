import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'files.dart';
import 'random_reader.dart';

/// Shares on Android, which has no `\\server\share` paths of its own.
/// The work is done by SmbShares.kt; paths look like smb://server/share/folder.
class SmbChannel implements ShareAccess {
  static const _calls = MethodChannel('kodix/smb');
  static const _reads = BasicMessageChannel<ByteData>('kodix/smb/read', BinaryCodec());

  static void attachMain() {
    if (Platform.isAndroid) shares = SmbChannel();
  }

  /// Returns the set-up to run inside another isolate that touches shares.
  static void Function() forIsolate() {
    final token = RootIsolateToken.instance;
    return () {
      if (!Platform.isAndroid || token == null) return;
      BackgroundIsolateBinaryMessenger.ensureInitialized(token);
      shares = SmbChannel();
    };
  }

  static Future<T> _ask<T>(String method, Map<String, Object?> arguments) async {
    try {
      return await _calls.invokeMethod<Object>(method, arguments) as T;
    } on PlatformException catch (e) {
      throw FileSystemException(e.message ?? method, arguments['path'] as String?, OSError('', int.tryParse(e.code) ?? 59));
    }
  }

  @override
  Future<Listing> list(String path) async {
    final r = await _ask<Map<Object?, Object?>>('list', {'path': path});
    List<String> names(String key) => [for (final n in r[key]! as List) '$path/$n'];
    return (folders: names('folders'), files: names('files'));
  }

  @override
  Future<FileFacts> facts(String path) async {
    final r = await _ask<List<Object?>>('facts', {'path': path});
    return (modified: DateTime.fromMillisecondsSinceEpoch(r[0]! as int), size: r[1]! as int);
  }

  @override
  Future<void> makeFolder(String path) => _ask<Object?>('makeFolder', {'path': path});

  @override
  Future<void> write(String path, Uint8List bytes) => _ask<Object?>('write', {'path': path, 'bytes': bytes});

  @override
  Future<int> connect(String path, String? user, String? password) async {
    try {
      return await _ask<int>('connect', {'path': path, 'user': user, 'password': password});
    } on FileSystemException catch (e) {
      return e.osError!.errorCode;
    }
  }

  @override
  Future<bool> save(String path, String user, String password) =>
      _ask<bool>('save', {'path': path, 'user': user, 'password': password});

  @override
  Future<List<String>> shareNames(String server, String? user, String? password) async =>
      (await _ask<List<Object?>>('shares', {'server': server, 'user': user, 'password': password})).cast<String>();

  @override
  Future<Map<String, String>> users() async =>
      (await _ask<Map<Object?, Object?>>('users', {})).cast<String, String>();

  @override
  Future<void> forget(String server) => _ask<Object?>('forget', {'server': server});

  @override
  Future<(String, String)?> webLogin(String name) async {
    final r = await _ask<List<Object?>?>('webLogin', {'server': name});
    return r == null ? null : (r[0]! as String, r[1]! as String);
  }

  @override
  Future<bool> saveWebLogin(String name, String user, String password) =>
      _ask<bool>('saveWebLogin', {'server': name, 'user': user, 'password': password});

  @override
  Future<RandomReader> open(String path) async {
    final r = await _ask<List<Object?>>('open', {'path': path});
    return _ShareReader(r[0]! as int, r[1]! as int);
  }
}

class _ShareReader implements RandomReader {
  _ShareReader(this._id, this._length);
  final int _id, _length;

  @override
  Future<int> length() async => _length;

  @override
  Future<Uint8List> readAt(int offset, int count) async {
    final ask = ByteData(16)
      ..setInt32(0, _id, Endian.little)
      ..setInt32(4, count, Endian.little)
      ..setInt64(8, offset, Endian.little);
    final data = await SmbChannel._reads.send(ask);
    if (data == null) throw const FileSystemException('The share stopped answering');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  @override
  Future<void> close() async {
    try {
      await SmbChannel._ask<Object?>('close', {'id': _id});
    } on FileSystemException {
      // The share went away; nothing left to close.
    }
  }
}
