import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/app.dart' as app;
import 'package:kodix/data/downloads.dart';
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/net/stream_server.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root, server;
  late Uint8List film;
  late VideoItem item;
  late Title title;

  setUpAll(() async => app.streams = await StreamServer.start());

  setUp(() async {
    root = Directory.systemTemp.createTempSync('kodix_downloads');
    server = Directory.systemTemp.createTempSync('kodix_server');
    final r = Random(1);
    film = Uint8List.fromList(List.generate(5 << 20, (_) => r.nextInt(256)));
    final path = p.join(server.path, 'Film (2010).mkv'), sub = p.join(server.path, 'Film (2010).en.srt');
    File(path).writeAsBytesSync(film);
    File(sub).writeAsStringSync('1');
    item = VideoItem(path: path, subtitles: [SubtitleFile(sub, 'English')]);
    title = Title(id: 'm:film', isSeries: false, name: 'Film', items: [item]);
    app.library = Library(root);
  });

  tearDown(() async {
    await app.library.flush();
    for (final d in [root, server]) {
      if (d.existsSync()) d.deleteSync(recursive: true);
    }
  });

  Future<void> finished(Download d) async {
    for (var i = 0; i < 500 && (d.state == DownloadState.waiting || d.state == DownloadState.loading); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('copies the film and its subtitles, and is still there after a restart', () async {
    final downloads = app.library.downloads;
    final room = await downloads.room(item);
    expect(room.size, film.length);
    expect(room.free, greaterThan(0));

    await downloads.add(title, item, room.size);
    final d = downloads[item.path]!;
    await finished(d);
    expect(d.state, DownloadState.done, reason: d.problem);
    final copy = downloads.local(item.path)!;
    expect(File(copy).readAsBytesSync(), film);
    expect(downloads.sourceOf(item.path), copy);
    expect(File(downloads.localSubtitle(item.path, item.subtitles.single.path)!).readAsStringSync(), '1');
    await app.library.flush();

    // Away from home: the server is gone and the library is empty.
    server.deleteSync(recursive: true);
    final again = Library(root);
    await again.load();
    expect(again.downloads.local(item.path), copy);
    expect(again.downloads.titles().single.name, 'Film');

    await again.downloads.remove(again.downloads[item.path]!);
    expect(File(copy).existsSync(), isFalse);
    expect(again.downloads.all, isEmpty);
    await again.flush();
  });

  test('carries on from a part that is already there', () async {
    final downloads = app.library.downloads;
    await downloads.add(title, item, film.length);
    final d = downloads[item.path]!;
    downloads.pause(d);
    // Let the cut connection unwind before writing the part.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final folder = p.join(downloads.folder, d.folder);
    Directory(folder).createSync(recursive: true);
    File(p.join(folder, 'Film (2010).mkv.part')).writeAsBytesSync(film.sublist(0, 1234567));
    expect(downloads.local(item.path), isNull);

    downloads.resume(d);
    await finished(d);
    expect(d.state, DownloadState.done, reason: d.problem);
    expect(File(downloads.local(item.path)!).readAsBytesSync(), film);
  });

  test('a server that is out of reach is reported, and tried again', () async {
    final downloads = app.library.downloads;
    final path = item.path;
    final away = File(path).renameSync('$path.away');
    await downloads.add(title, item, film.length);
    final d = downloads[path]!;
    await finished(d);
    expect(d.state, DownloadState.failed);
    expect(d.problem, isNotNull);

    away.renameSync(path);
    downloads.retryFailed();
    await finished(d);
    expect(d.state, DownloadState.done, reason: d.problem);
  });
}
