import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'files.dart';
import 'webdav.dart';

/// Signs in to password-protected shares.
///
/// The password is kept by Windows Credential Manager (encrypted for this
/// Windows user) or, on Android, encrypted with a key in the Android Keystore.
class SmbLogin {
  /// Who is signed in where, on Android.
  static var _users = <String, String>{};

  static Future<void> load() async {
    _users = await shares?.users() ?? {};
  }

  static final _fresh = <String, DateTime>{};

  /// "server" from \\server\share\folder, or null for local paths. Web
  /// folders have their own name, so a share and a web folder on one computer
  /// keep separate passwords.
  static String? serverOf(String path) =>
      isWebUrl(path) ? webLoginName(path) : _parts(path)?.first.split(':').first.toLowerCase();

  /// The saved sign-in for a web folder.
  static Future<(String, String)?> webLogin(String name) async =>
      Platform.isWindows ? _read(name) : await shares?.webLogin(name);

  static List<String>? _parts(String path) {
    final url = isShareUrl(path);
    if (!url && !path.startsWith(r'\\')) return null;
    final p = path.substring(url ? 6 : 2).split(url ? '/' : r'\').where((x) => x.isNotEmpty).toList();
    return p.length < 2 ? null : p;
  }

  static String? savedUser(String path) {
    final server = serverOf(path);
    if (server == null) return null;
    return Platform.isWindows ? _read(server)?.$1 : _users[server];
  }

  /// Opens the connection to a share. Returns a Windows error code, 0 when it worked.
  ///
  /// Also worth calling without a login: left alone, Windows may first try the
  /// server as a web folder (WebDAV, port 80). A server that ignores that port
  /// costs 21 seconds before file sharing gets its turn.
  static Future<int> connect(String path, [String? user, String? password]) async {
    if (isWebUrl(path)) return webConnect(path, user, password);
    if (isShareUrl(path)) return shares!.connect(path, user, password);
    final p = _parts(path);
    if (p == null || !Platform.isWindows) return 0;
    final share = '\\\\${p[0]}\\${p[1]}';
    return Isolate.run(() => _connect(share, user, password)).timeout(const Duration(seconds: 60), onTimeout: () => 121);
  }

  /// The shared folders of a server, and a Windows error code when they could not be had.
  static Future<(List<String>, int)> shareNames(String server, [String? user, String? password]) async {
    if (!Platform.isWindows) {
      try {
        return (await shares!.shareNames(server, user, password), 0);
      } on FileSystemException catch (e) {
        return (<String>[], e.osError?.errorCode ?? 59);
      }
    }
    final saved = user == null ? _read(server.toLowerCase()) : null;
    return Isolate.run(() {
      // Signs in first; the list of folders is asked over that sign-in.
      final code = _connect('\\\\$server\\IPC\$', user ?? saved?.$1, password ?? saved?.$2);
      return code == 0 || code == 1219 ? _shareNames(server) : (<String>[], code);
    }).timeout(const Duration(seconds: 60), onTimeout: () => (<String>[], 121));
  }

  static Future<bool> save(String path, String user, String password) async {
    forgetWebLogins();
    if (Platform.isWindows) return _write(serverOf(path)!, user, password);
    final ok = isWebUrl(path)
        ? await shares!.saveWebLogin(webLoginName(path), user, password)
        : await shares!.save(path, user, password);
    await load();
    return ok;
  }

  static void forget(String server) {
    _users.remove(server);
    forgetWebLogins();
    shares?.forget(server).ignore();
    if (!Platform.isWindows) return;
    final target = _target(server).toNativeUtf16();
    _credDelete(target, 1, 0);
    calloc.free(target);
  }

  /// Opens every share, with its saved password if there is one. Cheap to repeat.
  /// Android signs in by itself whenever a connection is needed.
  static Future<void> connectSaved(Iterable<String> paths) async {
    if (!Platform.isWindows) return;
    final shares = <String, String>{};
    for (final path in paths) {
      final p = _parts(path);
      if (p != null) shares['${p[0]}\\${p[1]}'.toLowerCase()] = path;
    }
    await Future.wait([
      for (final MapEntry(key: share, value: path) in shares.entries)
        if (DateTime.now().difference(_fresh[share] ?? DateTime(2000)) > const Duration(seconds: 45))
          () async {
            final login = _read(serverOf(path)!);
            if (await connect(path, login?.$1, login?.$2) == 0) _fresh[share] = DateTime.now();
          }(),
    ]);
  }
}

/// Plain-language reason for a Windows network error; null when there is none.
String? smbProblem(int code) => switch (code) {
  0 || 1219 => null, // 1219: Windows already has a session with this server.
  5 => 'That user is not allowed to open this folder.',
  86 || 1326 => 'The user name or password is wrong.',
  1327 || 1331 || 1909 => 'The server refuses this account. It may be disabled, locked or have no password.',
  53 || 1231 || 121 || 64 => 'The server did not answer. Check that it is on and on the same network.',
  67 => 'The server has no shared folder with that name.',
  _ => 'Could not connect (error $code).',
};

String _target(String server) => 'Kodix/$server';

final class _NetResource extends Struct {
  @Uint32()
  external int scope;
  @Uint32()
  external int type;
  @Uint32()
  external int displayType;
  @Uint32()
  external int usage;
  external Pointer<Utf16> localName;
  external Pointer<Utf16> remoteName;
  external Pointer<Utf16> comment;
  external Pointer<Utf16> provider;
}

final class _Credential extends Struct {
  @Uint32()
  external int flags;
  @Uint32()
  external int type;
  external Pointer<Utf16> targetName;
  external Pointer<Utf16> comment;
  @Uint64()
  external int lastWritten;
  @Uint32()
  external int blobSize;
  external Pointer<Uint8> blob;
  @Uint32()
  external int persist;
  @Uint32()
  external int attributeCount;
  external Pointer<Void> attributes;
  external Pointer<Utf16> targetAlias;
  external Pointer<Utf16> userName;
}

final _addConnection = DynamicLibrary.open('mpr.dll').lookupFunction<
  Uint32 Function(Pointer<_NetResource>, Pointer<Utf16>, Pointer<Utf16>, Uint32),
  int Function(Pointer<_NetResource>, Pointer<Utf16>, Pointer<Utf16>, int)
>('WNetAddConnection2W');
final _advapi = DynamicLibrary.open('advapi32.dll');
final _credWrite = _advapi.lookupFunction<
  Int32 Function(Pointer<_Credential>, Uint32),
  int Function(Pointer<_Credential>, int)
>('CredWriteW');
final _credRead = _advapi.lookupFunction<
  Int32 Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Pointer<_Credential>>),
  int Function(Pointer<Utf16>, int, int, Pointer<Pointer<_Credential>>)
>('CredReadW');
final _credDelete = _advapi.lookupFunction<
  Int32 Function(Pointer<Utf16>, Uint32, Uint32),
  int Function(Pointer<Utf16>, int, int)
>('CredDeleteW');
final _credFree = _advapi.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('CredFree');

int _connect(String share, String? user, String? password) => using((a) {
  Pointer<Utf16> text(String? s) => s == null ? nullptr : s.toNativeUtf16(allocator: a);
  final r = a<_NetResource>()
    ..ref.type = 1 // disk
    ..ref.remoteName = share.toNativeUtf16(allocator: a)
    // File sharing only; this is what skips the web folder attempt.
    ..ref.provider = 'Microsoft Windows Network'.toNativeUtf16(allocator: a);
  // Temporary: Windows does not restore it at logon, Kodix signs in itself.
  return _addConnection(r, text(password), text(user), 4);
}, calloc);

final class _ShareInfo extends Struct {
  external Pointer<Utf16> name;
  @Uint32()
  external int type;
  external Pointer<Utf16> remark;
}

(List<String>, int) _shareNames(String server) => using((a) {
  final netapi = DynamicLibrary.open('netapi32.dll');
  final ask = netapi.lookupFunction<
    Uint32 Function(Pointer<Utf16>, Uint32, Pointer<Pointer<_ShareInfo>>, Uint32, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint32>),
    int Function(Pointer<Utf16>, int, Pointer<Pointer<_ShareInfo>>, int, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint32>)
  >('NetShareEnum');
  final free = netapi.lookupFunction<Uint32 Function(Pointer<Void>), int Function(Pointer<Void>)>('NetApiBufferFree');
  final buffer = a<Pointer<_ShareInfo>>(), read = a<Uint32>(), total = a<Uint32>();
  // Level 1: name and kind. No limit on the size of the answer.
  final code = ask('\\\\$server'.toNativeUtf16(allocator: a), 1, buffer, 0xFFFFFFFF, read, total, nullptr);
  if (code != 0) return (<String>[], code);
  final names = <String>[
    for (var i = 0; i < read.value; i++)
      // Folders only, without the hidden administration shares.
      if ((buffer.value + i).ref.type == 0 && !(buffer.value + i).ref.name.toDartString().endsWith(r'$'))
        (buffer.value + i).ref.name.toDartString(),
  ]..sort((x, y) => x.toLowerCase().compareTo(y.toLowerCase()));
  free(buffer.value.cast());
  return (names, 0);
}, calloc);

bool _write(String server, String user, String password) => using((a) {
  final bytes = utf8.encode(password);
  final blob = a<Uint8>(bytes.length + 1);
  blob.asTypedList(bytes.length).setAll(0, bytes);
  final c = a<_Credential>()
    ..ref.type =
        1 // generic
    ..ref.persist =
        2 // this PC only
    ..ref.targetName = _target(server).toNativeUtf16(allocator: a)
    ..ref.userName = user.toNativeUtf16(allocator: a)
    ..ref.blobSize = bytes.length
    ..ref.blob = blob;
  return _credWrite(c, 0) != 0;
}, calloc);

(String, String)? _read(String server) => using((a) {
  final out = a<Pointer<_Credential>>();
  if (_credRead(_target(server).toNativeUtf16(allocator: a), 1, 0, out) == 0) return null;
  final c = out.value.ref;
  final password = utf8.decode(Uint8List.fromList(c.blob.asTypedList(c.blobSize)));
  final result = (c.userName.toDartString(), password);
  _credFree(out.value.cast());
  return result;
}, calloc);
