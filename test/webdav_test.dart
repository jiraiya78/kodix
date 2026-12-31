import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/data/scanner.dart';
import 'package:kodix/data/source_path.dart';
import 'package:kodix/net/files.dart';
import 'package:kodix/net/smb_login.dart';
import 'package:kodix/net/stream_server.dart';
import 'package:kodix/net/webdav.dart';

void main() {
  test('web addresses are cleaned and kept readable', () {
    for (final windows in [true, false]) {
      expect(cleanSourcePath(' "HTTPS://me:pw@Films.Example.com/My%20Films/" ', windows: windows), 'https://films.example.com/My Films');
      expect(cleanSourcePath('http://10.0.0.2:8080', windows: windows), 'http://10.0.0.2:8080');
    }
    expect(sourcePathProblem('https://'), isNotNull);
    expect(sourcePathProblem('https://films.example.com'), isNull);
  });

  test('awkward names survive the trip into an address', () {
    final uri = webUri('https://h:8443/Films/50% off #1?.mkv');
    expect(uri.pathSegments, ['Films', '50% off #1?.mkv']);
    expect(uri.port, 8443);
    expect(uri.hasQuery || uri.hasFragment, isFalse);
    // Windows joins with backslashes.
    expect(webUri(r'https://h/Films\.kodix\titles').path, '/Films/.kodix/titles');
    expect(webLoginName('https://H:8443/a'), 'web:h:8443');
  });

  test('nothing is ever written to a web folder', () async {
    await expectLater(makeFolder('https://h/Films/.kodix'), throwsA(anything));
  });

  // Against a real server: KODIX_DAV=http://127.0.0.1:8765 KODIX_DAV_USER=.. KODIX_DAV_PASSWORD=..
  // with the folder it serves in KODIX_DAV_DIR.
  webServerTests();
}

void webServerTests() {
  final env = Platform.environment;
  final url = env['KODIX_DAV'];
  group('a WebDAV server', skip: url == null ? 'KODIX_DAV is not set' : null, () {
    test('signs in, lists, and reads parts of files', () async {
      final user = env['KODIX_DAV_USER']!, password = env['KODIX_DAV_PASSWORD']!;
      expect(await webConnect(url!, user, 'wrong'), 1326);
      expect(await webConnect(url, user, password), 0);
      // Settings lists the folder before it saves the password.
      expect((await listFolder(url)).folders, isNotEmpty);
      await SmbLogin.save(url, user, password);
      addTearDown(() => SmbLogin.forget(SmbLogin.serverOf(url)!));

      final dir = env['KODIX_DAV_DIR']!;
      var checked = 0;
      Future<void> walk(String at, Directory local) async {
        final listed = await listFolder(at);
        final here = local.listSync();
        String name(String x) => x.split(RegExp(r'[/\\]')).last;
        expect(listed.folders.map(name).toSet(), here.whereType<Directory>().map((e) => name(e.path)).toSet());
        expect(listed.files.map(name).toSet(), here.whereType<File>().map((e) => name(e.path)).toSet());
        for (final f in listed.files) {
          final bytes = File('${local.path}/${name(f)}').readAsBytesSync();
          expect((await factsOf(f)).size, bytes.length);
          final r = await openReader(f);
          final from = bytes.length ~/ 3, count = min(100000, bytes.length - from);
          expect(await r.readAt(from, count), bytes.sublist(from, from + count));
          await r.close();
          if (bytes.length < 1 << 20) expect(await readWhole(f), bytes);
          checked++;
        }
        for (final d in listed.folders) {
          await walk(d, Directory('${local.path}/${name(d)}'));
        }
      }

      await walk(url, Directory(dir));
      expect(checked, greaterThan(0));

      final found = (await scan([
        MediaSource('$url/Movies', SourceKind.movies),
        MediaSource('$url/Series', SourceKind.series),
      ], (_, _) {}))!;
      expect(found.failedDirs, isEmpty);
      expect(found.titles.map((t) => '${t.name} ${t.items.length}').toSet(), {'Blue Harbour 1', 'Amber Field 1', 'Demo Show 2'});
      // What the player is given: the loopback server, fetching from the web folder.
      final film = found.titles.expand((t) => t.items).firstWhere((i) => i.path.endsWith('.mp4')).path;
      final original = File('$dir${film.substring(url.length)}').readAsBytesSync();
      final streams = await StreamServer.start();
      final web = HttpClient();
      final request = await web.getUrl(Uri.parse(streams.url(film)));
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=5000000-5999999');
      final part = await (await request.close()).fold<List<int>>([], (a, b) => a..addAll(b));
      expect(listEquals(part, original.sublist(5000000, 6000000)), isTrue);
      await streams.release(film);
      web.close(force: true);

      expect(found.titles.expand((t) => t.items).where((i) => i.subtitles.isNotEmpty).length, 1);
    });
  });
}
