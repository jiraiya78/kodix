import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/data/catalogue.dart';
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/data/shared_store.dart';
import 'package:kodix/data/tmdb.dart';
import 'package:kodix/ui/collections.dart';
import 'package:kodix/net/files.dart';
import 'package:kodix/ui/catalogue_panel.dart' show insideOf, sizeText, thousands;
import 'package:path/path.dart' as p;

final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');

/// Stands in for themoviedb.org.
class FakeTmdb {
  late final HttpServer _http;
  final asked = <String>[];
  Completer<void>? hold;
  bool broken = false;
  String overview = 'First';
  int get pictures => asked.where((a) => a.startsWith('/t/')).length;

  Future<void> start() async {
    _http = await HttpServer.bind('127.0.0.1', 0);
    Tmdb.route = (u) => Uri.http('127.0.0.1:${_http.port}', u.path, u.queryParameters);
    _http.listen((r) async {
      asked.add(r.uri.path);
      await hold?.future;
      try {
        if (broken) r.response.statusCode = 404;
        if (broken) return;
        if (r.uri.path.startsWith('/t/')) return r.response.add(_png);
        r.response.write(jsonEncode(_answer(r.uri)));
      } finally {
        await r.response.close();
      }
    });
  }

  Map<String, dynamic> _answer(Uri u) {
    final q = u.queryParameters['query'];
    if (u.path.contains('/search/movie')) {
      return {'results': q == 'Nobody Knows' ? [] : [{'id': 7, 'title': q}]};
    }
    if (u.path.contains('/search/tv')) {
      return {
        'results': switch (q) {
          'Runner' => [{'id': 9, 'name': 'Runner'}],
          'Heroes' => [{'id': 8, 'name': 'Other Heroes'}, {'id': 10, 'name': 'Heroes'}],
          _ => [],
        },
      };
    }
    if (u.path.endsWith('/season/2')) {
      return {'episodes': [for (var i = 101; i <= 120; i++) {'episode_number': i, 'name': 'Number $i', 'still_path': '/s$i.jpg'}]};
    }
    if (u.path.contains('/season/')) return {'episodes': []};
    return {
      'id': 1,
      if (u.path.contains('/movie/')) ...{
        'belongs_to_collection': {'name': 'Iron Man Collection'},
        'keywords': {'keywords': [{'id': 180547, 'name': 'marvel'}]},
      },
      if (u.path.contains('/tv/')) 'name': 'TMDB name',
      'overview': overview,
      'poster_path': '/p.jpg',
      'backdrop_path': '/b.jpg',
      'genres': [{'name': 'Drama'}],
      'seasons': [
        {'season_number': 0, 'episode_count': 4},
        {'season_number': 1, 'episode_count': 100},
        {'season_number': 2, 'episode_count': 20},
      ],
    };
  }

  Future<void> close() => _http.close(force: true);
}

void main() {
  late Directory tmp;
  late String films;
  late FakeTmdb tmdb;

  setUp(() async {
    HttpOverrides.global = null;
    tmp = await Directory.systemTemp.createTemp('kodix_cat');
    films = p.join(tmp.path, 'Films');
    tmdb = FakeTmdb();
    await tmdb.start();
  });
  tearDown(() async {
    await tmdb.close();
    await tmp.delete(recursive: true);
  });

  Future<void> add(List<String> names) async {
    for (final n in names) {
      await (await File(p.join(films, n)).create(recursive: true)).writeAsString('video');
    }
  }

  Future<Library> device(String name, {String key = 'k'}) async {
    final lib = Library(await Directory(p.join(tmp.path, name)).create());
    await lib.load();
    return lib
      ..tmdbKey = key
      ..sources = [MediaSource(films, SourceKind.movies)];
  }

  test('one device downloads, the next copies from the source', () async {
    await add([
      'Up (2009)/Up.mkv',
      'Nobody Knows (2001)/a.mkv',
      'Runner/100-120/Runner - 105.avi',
      'Runner/100-120/Runner - 106.avi',
      'Heroes - Big Mission/Heroes Big Mission - 01.mkv',
      'Heroes - Big Mission/Heroes Big Mission - 02.mkv',
    ]);
    final pc = await device('pc');
    await pc.refresh();
    Title of(Library l, String id) => l.titles.singleWhere((t) => t.id == id);
    expect(pc.catalogue.problem, isNull);
    expect(pc.catalogue.failed, isEmpty);
    expect(pc.catalogue.sharingOf(pc.sources.single), Sharing.on);
    expect(of(pc, 'm:up:2009').overview, 'First');
    expect(of(pc, 'm:up:2009').items.single.size, 5);
    expect(pc.catalogue.unmatched.map((t) => t.name), ['Nobody Knows']);
    // Running numbers find their season.
    expect(of(pc, 's:runner').items.map((i) => i.name), ['Number 105', 'Number 106']);
    // Only the parent show is known: its artwork, not its name.
    final heroes = of(pc, 's:heroes big mission');
    expect((heroes.name, heroes.overview, heroes.poster != null, heroes.tmdbId), ('Heroes - Big Mission', 'First', true, null));

    // Nothing left to do: no new questions.
    var before = tmdb.asked.length;
    await pc.refresh();
    expect(tmdb.asked.length, before);

    // A picture put beside a title that has none is picked up.
    File(p.join(films, 'Nobody Knows (2001)', 'poster.jpg')).writeAsBytesSync(_png);
    await pc.refresh();
    expect(pc.catalogue.unmatched, isEmpty);
    expect(of(pc, 'm:nobody knows:2001').poster, isNotNull);
    expect(tmdb.asked.length, before);

    // No key at all on the phone.
    final phone = await device('phone', key: '');
    await phone.refresh();
    expect(tmdb.asked.length, before);
    expect(phone.catalogue.waiting, 0);
    for (final t in pc.titles) {
      final o = of(phone, t.id);
      expect((o.name, o.overview, o.tmdbId, o.poster), (t.name, t.overview, t.tmdbId, t.poster));
      if (o.poster != null) expect(await phone.art(o.poster!).readAsBytes(), _png);
    }
    expect(of(phone, 's:runner').items.map((i) => i.still != null && phone.art(i.still!).existsSync()), [true, true]);

    // A new episode: only the phone with a key asks, and the PC gets it back from the source.
    await add(['Runner/100-120/Runner - 107.avi']);
    phone.tmdbKey = 'k';
    await phone.refresh();
    expect(of(phone, 's:runner').items.last.name, 'Number 107');
    before = tmdb.asked.length;
    await pc.refresh();
    expect(of(pc, 's:runner').items.last.name, 'Number 107');
    expect(tmdb.asked.length, before);
    // Nothing but the store was added beside the films.
    expect(Directory(films).listSync().map((e) => p.basename(e.path)).toSet(),
        {'.kodix', 'Up (2009)', 'Nobody Knows (2001)', 'Runner', 'Heroes - Big Mission'});
    expect(Directory(p.join(films, '.kodix')).listSync(recursive: true).where((e) => e.path.endsWith('.tmp')), isEmpty);
  });

  test('pause, resume, stop and continue', () async {
    await add([for (var i = 0; i < 30; i++) 'Film $i (2001)/f.mkv']);
    final lib = await device('pc');
    final c = lib.catalogue;
    Future<void> until(bool Function() ok) async {
      for (var i = 0; i < 500 && !ok(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ok(), isTrue);
    }

    // Held up on purpose, so that the test decides when things move.
    tmdb.hold = Completer();
    final run = lib.refresh();
    await until(() => c.stage == Stage.details && c.working.length == 5);
    c.pause();
    tmdb.hold!.complete();
    tmdb.hold = null;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final asked = tmdb.asked.length, done = c.done;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect((tmdb.asked.length, c.done, c.running), (asked, done, true));
    expect(done, lessThan(30));

    c.resume();
    await until(() => c.done > 5);
    await c.stop();
    await run;
    expect((c.running, c.stopped, c.problem, c.failed.length), (false, true, null, 0));
    final left = c.waiting;
    expect(left, inInclusiveRange(1, 29));

    // What was done survives a restart of the app.
    await lib.flush();
    final again = await device('pc');
    expect(again.catalogue.waiting, left);
    await again.refresh();
    expect((again.catalogue.waiting, again.catalogue.stopped), (0, false));

    // Stopped before it began to work, and while paused.
    final late = lib.refresh();
    c.pause();
    await c.stop();
    await late;
    expect(c.running, isFalse);
  });

  test('movies are grouped, also those catalogued before', () async {
    await add(['Iron Man (2008)/a.mkv', 'Iron Man 2 (2010)/b.mkv']);
    final pc = await device('pc');
    await pc.refresh();
    expect(pc.titles.map((t) => t.collections), everyElement(['Marvel', 'Iron Man']));
    final found = filmCollections(pc.movies);
    expect(found.keys, ['Iron Man', 'Marvel']);
    expect(found['Marvel']!.map((t) => t.year), [2008, 2010]);
    // As saved by an earlier version: one question each, no pictures.
    for (final t in pc.titles) {
      t.collections = null;
    }
    final asked = tmdb.asked.length, pictures = tmdb.pictures;
    await pc.refresh();
    expect(pc.titles.map((t) => t.collections), everyElement(['Marvel', 'Iron Man']));
    expect((tmdb.asked.length - asked, tmdb.pictures), (2, pictures));
  });

  test('start over replaces details here and on the source', () async {
    await add(['Up (2009)/Up.mkv']);
    final pc = await device('pc');
    await pc.refresh();
    pc.watched['x'] = const WatchState(1, 2, 3);
    tmdb.overview = 'Second';
    await pc.refresh();
    expect(pc.titles.single.overview, 'First');
    await pc.catalogue.restart();
    expect((pc.titles.single.overview, pc.titles.single.redo, pc.titles.single.unsaved), ('Second', false, false));
    expect(pc.watched, contains('x'));
    final phone = await device('phone', key: '');
    await phone.refresh();
    expect(phone.titles.single.overview, 'Second');

    // Without a key, starting over reads the source again and loses nothing.
    await phone.catalogue.restart();
    expect((phone.titles.single.overview, phone.titles.single.poster != null), ('Second', true));
  });

  test('episode 0 and a title Kodix cannot handle do not stop the rest', () async {
    await add(['Runner/Runner - 000.avi', 'Runner/Runner S01E00.avi', 'Runner/Runner - 105.avi', 'Odd (2001)/a.mkv', 'Up (2009)/Up.mkv']);
    final pc = await device('pc');
    final route = Tmdb.route;
    // An answer of the wrong shape raises an Error, not an Exception.
    Tmdb.route = (u) => u.queryParameters['query'] == 'Odd' ? throw RangeError.range(-1, 0, null) : route(u);
    await pc.refresh();
    expect(pc.catalogue.problem, isNull);
    expect(pc.catalogue.failed.keys.map((t) => t.name), ['Odd']);
    expect(pc.titles.where((t) => t.looked).map((t) => t.id), unorderedEquals(['s:runner', 'm:up:2009']));
    expect(pc.titles.singleWhere((t) => t.isSeries).items.map((i) => i.name), contains('Number 105'));
    expect(pc.titles.singleWhere((t) => t.isSeries).items.map((i) => i.episode), contains(0));
    await pc.catalogue.stop();
  });

  test('two files of each episode share one picture', () async {
    await add([for (var i = 101; i < 113; i++) ...['Runner/Runner - $i.avi', 'Runner/Runner - $i.mkv']]);
    final pc = await device('pc');
    await pc.refresh();
    expect(pc.catalogue.failed, isEmpty);
    expect(pc.titles.single.items, hasLength(24));
    expect(pc.titles.single.items.map((i) => i.still).toSet(), hasLength(12));
    expect(pc.titles.single.items.every((i) => i.still != null), isTrue);
    expect(tmdb.asked.where((a) => a.contains('/s1')), hasLength(12));
  });

  test('trouble is reported and does not lose anything', () async {
    await add(['Up (2009)/Up.mkv', 'Down (2010)/Down.mkv']);
    final pc = await device('pc');
    final route = Tmdb.route;
    Tmdb.route = (_) => Uri.parse('http://127.0.0.1:1/');
    await pc.refresh();
    expect(pc.catalogue.failed.length, 2);
    expect(pc.catalogue.waiting, 2);
    Tmdb.route = route;
    await pc.refresh();
    expect((pc.catalogue.failed.length, pc.catalogue.waiting), (0, 0));

    // A damaged file on the source is skipped, and TMDB answers instead.
    for (final f in Directory(p.join(films, '.kodix', 'titles')).listSync()) {
      File(f.path).writeAsStringSync('{"name": 3');
    }
    final phone = await device('phone');
    await phone.refresh();
    expect(phone.titles.map((t) => t.overview), ['First', 'First']);
  });

  test('a read-only source still works', () async {
    await add(['Up (2009)/Up.mkv']);
    final user = Platform.environment['USERNAME']!;
    await Process.run('icacls', [films, '/deny', '$user:(WD,AD)']);
    addTearDown(() => Process.run('icacls', [films, '/remove:d', user]));
    final pc = await device('pc');
    await pc.refresh();
    await Process.run('icacls', [films, '/remove:d', user]);
    expect(pc.catalogue.sharingOf(pc.sources.single), Sharing.readOnly);
    expect(pc.titles.single.overview, 'First');
    expect(Directory(p.join(films, '.kodix')).existsSync(), isFalse);
    // Once writing is allowed, the results follow.
    await pc.refresh();
    expect(Directory(p.join(films, '.kodix', 'titles')).listSync(), hasLength(1));
  }, skip: !Platform.isWindows);

  test('Kodix never writes outside its own folder', () {
    expect(() => writeWhole(p.join(films, 'Up.mkv'), _png), throwsArgumentError);
    expect(() => makeFolder(p.join(films, 'x')), throwsArgumentError);
  });

  test('folders and numbers', () {
    expect(insideOf(r'\\nas\films', r'\\nas\films\Up\Up.mkv'), r'Up\Up.mkv');
    expect(insideOf(r'\\nas\films', r'\\nas\films2\Up.mkv'), isNull);
    expect(insideOf(r'D:\', r'D:\Up.mkv'), 'Up.mkv');
    expect(insideOf('smb://nas/films', 'smb://nas/films/Up.mkv'), 'Up.mkv');
    expect([thousands(12), thousands(1234567)], ['12', '1,234,567']);
    expect([sizeText(5 << 20), sizeText(3 << 30), sizeText(2500 << 30)], ['5 MB', '3.0 GB', '2.4 TB']);
  });
}
