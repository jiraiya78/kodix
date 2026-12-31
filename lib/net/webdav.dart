import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import 'files.dart';
import 'random_reader.dart';
import 'smb_login.dart';

/// Folders published over the web, as `https://server/folder`. Read only.
///
/// Paths are kept as people read them (`https://server/My Films/#1.mkv`);
/// they are encoded only when a request is made.

bool isWebUrl(String path) => path.startsWith('https://') || path.startsWith('http://');

/// "server" or "server:8443", and the folder names after it.
({String scheme, String authority, List<String> parts}) splitWebUrl(String path) {
  final at = path.indexOf('://');
  // On Windows, joined paths arrive with backslashes.
  final all = path.substring(at + 3).replaceAll(r'\', '/').split('/').where((x) => x.isNotEmpty).toList();
  return (scheme: path.substring(0, at), authority: all.isEmpty ? '' : all.first, parts: all.skip(1).toList());
}

/// The name a sign-in is saved under. Apart from that of a share on the same computer.
String webLoginName(String path) => 'web:${splitWebUrl(path).authority.toLowerCase()}';

Uri webUri(String path, {bool folder = false}) {
  final p = splitWebUrl(path);
  return Uri.parse('${p.scheme}://${p.authority}').replace(pathSegments: [...p.parts, if (folder) '']);
}

final _client = HttpClient()
  ..connectionTimeout = const Duration(seconds: 15)
  ..userAgent = 'Kodix';

const _patience = Duration(seconds: 30);
final _logins = <String, (String, String)?>{};

/// After a password was saved or forgotten.
void forgetWebLogins() => _logins.clear();

/// Error numbers are those of Windows shares, so one set of messages serves both.
int _code(int status) => switch (status) {
  401 => 1326,
  403 || 405 || 501 => 5,
  404 => 2,
  _ => 59,
};

/// Sends one request. Never follows a redirect: that could hand the password
/// to another server.
Future<HttpClientResponse> _send(
  String method,
  Uri uri, {
  String? path,
  (String, String)? login,
  Map<String, String> headers = const {},
}) async {
  var saved = login;
  if (saved == null && path != null) {
    final name = webLoginName(path);
    saved = _logins.containsKey(name) ? _logins[name] : _logins[name] = await SmbLogin.webLogin(name);
  }
  HttpClientRequest? request;
  try {
    request = await _client.openUrl(method, uri).timeout(_patience);
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    if (saved != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Basic ${base64Encode(utf8.encode('${saved.$1}:${saved.$2}'))}');
    }
    final response = await request.close().timeout(_patience);
    if (response.statusCode >= 300) {
      // A changed password is read again next time.
      if (response.statusCode == 401 && path != null) _logins.remove(webLoginName(path));
      await response.drain<void>().timeout(_patience);
      throw FileSystemException('The server answered ${response.statusCode}', path, OSError('', _code(response.statusCode)));
    }
    return response;
  } on TimeoutException {
    request?.abort();
    throw FileSystemException('The server did not answer', path, const OSError('', 53));
  } on IOException catch (e) {
    if (e is FileSystemException) rethrow;
    throw FileSystemException('$e', path, const OSError('', 53));
  }
}

Future<Uint8List> _body(HttpClientResponse response, String path) async {
  try {
    final out = BytesBuilder(copy: false);
    await for (final part in response.timeout(_patience)) {
      out.add(part);
    }
    return out.takeBytes();
  } on TimeoutException {
    throw FileSystemException('The server stopped answering', path, const OSError('', 53));
  } on HttpException catch (e) {
    throw FileSystemException(e.message, path, const OSError('', 59));
  }
}

typedef _Entry = ({List<String> at, bool folder, int size, DateTime modified});

/// Asks about [path] (depth 0), or also about everything in it (depth 1).
Future<List<_Entry>> _find(String path, int depth, {bool folder = false, (String, String)? login}) async {
  final response = await _send(
    'PROPFIND',
    webUri(path, folder: folder),
    path: path,
    login: login,
    headers: {'Depth': '$depth'},
  );
  // Anything else is an ordinary web page, not a shared folder.
  if (response.statusCode != 207) {
    await response.drain<void>().timeout(_patience);
    throw FileSystemException('Not a WebDAV folder', path, const OSError('', 67));
  }
  final text = utf8.decode(await _body(response, path), allowMalformed: true);
  try {
    return [
      for (final r in XmlDocument.parse(text).findAllElements('response', namespaceUri: '*')) ?_entry(r),
    ];
  } on XmlException {
    throw FileSystemException('The server sent a list Kodix cannot read', path, const OSError('', 59));
  }
}

_Entry? _entry(XmlElement r) {
  XmlElement? first(String name) => r.findAllElements(name, namespaceUri: '*').firstOrNull;
  final href = first('href')?.innerText.trim();
  if (href == null) return null;
  // A full address or only its path; both are allowed.
  final at = Uri.tryParse(href)?.pathSegments.where((x) => x.isNotEmpty).toList();
  if (at == null) return null;
  var modified = DateTime.fromMillisecondsSinceEpoch(0);
  try {
    modified = HttpDate.parse(first('getlastmodified')?.innerText.trim() ?? '');
  } on Exception {
    // Some servers leave it out.
  }
  return (
    at: at,
    folder: first('collection') != null,
    size: int.tryParse(first('getcontentlength')?.innerText.trim() ?? '') ?? 0,
    modified: modified,
  );
}

Future<Listing> webList(String path) async {
  final all = await _find(path, 1, folder: true);
  final here = webUri(path).pathSegments.where((x) => x.isNotEmpty).length;
  final folders = <String>[], files = <String>[];
  final base = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
  for (final e in all) {
    // Only what lies directly inside; the folder itself is in the answer too.
    if (e.at.length != here + 1) continue;
    final name = e.at.last;
    if (name == '.' || name == '..' || name.contains('/') || name.contains(r'\')) continue;
    (e.folder ? folders : files).add('$base/$name');
  }
  return (folders: folders, files: files);
}

Future<FileFacts> webFacts(String path) async {
  final all = await _find(path, 0);
  if (all.isEmpty) throw FileSystemException('Not found', path, const OSError('', 2));
  return (modified: all.first.modified, size: all.first.size);
}

/// 0 when the folder can be listed, else a Windows error number.
Future<int> webConnect(String path, String? user, String? password) async {
  try {
    final login = user == null ? null : (user, password ?? '');
    await _find(path, 0, folder: true, login: login);
    // There is no session as with a share: what follows, before the password
    // is saved, has to send it again.
    if (login != null) _logins[webLoginName(path)] = login;
    return 0;
  } on FileSystemException catch (e) {
    return e.osError?.errorCode ?? 59;
  }
}

Future<RandomReader> webOpen(String path) async => _WebReader(path, (await webFacts(path)).size);

class _WebReader implements RandomReader {
  _WebReader(this.path, this._length);
  final String path;
  final int _length;

  @override
  Future<int> length() async => _length;

  @override
  Future<Uint8List> readAt(int offset, int count) async {
    if (count <= 0 || offset >= _length) return Uint8List(0);
    final response = await _send(
      'GET',
      webUri(path),
      path: path,
      headers: {HttpHeaders.rangeHeader: 'bytes=$offset-${offset + count - 1}'},
    );
    // A server that ignores the range would send the whole film.
    if (response.statusCode != HttpStatus.partialContent && !(offset == 0 && count >= _length)) {
      response.listen((_) {}).cancel().ignore();
      throw FileSystemException('The server cannot send part of a file', path, const OSError('', 59));
    }
    return _body(response, path);
  }

  @override
  Future<void> close() async {}
}
