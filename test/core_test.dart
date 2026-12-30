import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/data/decoding.dart';
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/data/name_parser.dart';
import 'package:kodix/data/scanner.dart';
import 'package:kodix/data/source_path.dart';
import 'package:kodix/data/picture.dart';
import 'package:kodix/net/disk_store.dart';
import 'package:kodix/net/parallel_reader.dart';
import 'package:kodix/net/random_reader.dart';
import 'package:kodix/net/smb_login.dart';
import 'package:kodix/net/stream_server.dart';
import 'package:path/path.dart' as p;

class FakeReader implements RandomReader {
  FakeReader(this.data, this.fail);
  final Uint8List data;
  final bool Function() fail;
  @override
  Future<int> length() async => data.length;
  @override
  Future<Uint8List> readAt(int o, int n) async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    if (fail()) throw const FileSystemException('network gone');
    return Uint8List.sublistView(data, o, o + n);
  }

  @override
  Future<void> close() async {}
}

void main() {
  test('film names', () {
    const cases = {
      'Blade.Runner.2049.2017.2160p.UHD.BluRay.x265': ('Blade Runner 2049', 2017),
      '1917.2019.1080p.WEB-DL': ('1917', 2019),
      '2012 (2009)': ('2012', 2009),
      'Wonder.Woman.1984.2020.1080p': ('Wonder Woman 1984', 2020),
      'The Matrix [1999] 1080p': ('The Matrix', 1999),
      'Mr. Nobody (2009)': ('Mr. Nobody', 2009),
      'Inception 1920x1080': ('Inception 1920x1080', null),
      'Up': ('Up', null),
      'Munafik_2_2018_720p': ('Munafik 2', 2018),
      'Se7en.1995.REMASTERED.mkv': ('Se7en', 1995),
    };
    cases.forEach((raw, want) {
      final r = parseTitle(raw);
      expect((r.title, r.year), want, reason: raw);
    });
  });

  test('episode names', () {
    final a = parseEpisode('Breaking.Bad.S02E05.Breakage.720p.BluRay')!;
    expect((a.showFromFile, a.season, a.episode, a.name), ('Breaking Bad', 2, 5, 'Breakage'));
    final b = parseEpisode('The Office 3x07 - Branch Closing')!;
    expect((b.showFromFile, b.season, b.episode, b.name), ('The Office', 3, 7, 'Branch Closing'));
    final c = parseEpisode('05 - The Name', loose: true, folderSeason: 4)!;
    expect((c.season, c.episode, c.name), (4, 5, 'The Name'));
    expect(parseEpisode('Ocean.11.2001.1080p'), isNull);
    expect(parseShowFolder('Breaking.Bad.S01.1080p.BluRay').title, 'Breaking Bad');
    expect(parseShowFolder('The Office (2005)').year, 2005);
  });

  test('running episode numbers, arcs and release groups', () async {
    ParsedEpisode e(String s, {int? season}) => parseEpisode(s, many: true, folderSeason: season)!;
    var x = e('[Anime Time] Dragon Ball GT - 017 - Pan\'s Gambit', season: 2);
    expect((x.showFromFile, x.season, x.episode, x.name), ('Dragon Ball GT', 2, 17, 'Pan\'s Gambit'));
    x = e('One Piece - 300');
    expect((x.showFromFile, x.episode), ('One Piece', 300));
    x = e('Super Dragon Ball Heroes Big Bang Mission - 01 (SDBH EP21) [1080p]');
    expect((x.showFromFile, x.episode, x.name), ('Super Dragon Ball Heroes Big Bang Mission', 1, null));
    x = e('[Desu is dead] Super Dragon Ball Heroes Meteor Mission Episode 3v2 (SDBH EP53) [1080p]');
    expect((x.showFromFile, x.episode), ('Super Dragon Ball Heroes Meteor Mission', 3));
    expect(parseEpisode('Film - 2012', many: true), isNull);
    expect(parseEpisode('Greenland.2.Migration.2026.1080p', many: true), isNull);

    final tmp = await Directory.systemTemp.createTemp('kodix');
    addTearDown(() => tmp.delete(recursive: true));
    for (final f in [
      'Heroes (TV Series 2018 )/Prison Planet Arc (2018)/Episode 1 Goku vs. Goku!.mkv',
      'Heroes (TV Series 2018 )/Prison Planet Arc (2018)/Episode 2 Rampage.mkv',
      'Heroes (TV Series 2018 )/Conflict Arc (2019-2020)/Episode 10 Counterattack!.mkv',
      'Heroes (TV Series 2018 )/Conflict Arc (2019-2020)/Episode 11 Fierce Fight!.mkv',
      'One Piece/300-339/One Piece - 300.avi',
      'One Piece/300-339/One Piece - 301.avi',
      'GT Complete Series (Season 01 to 04+Special)/GT - A Legacy.mkv',
      'GT Complete Series (Season 01 to 04+Special)/Season 1 Black Star Saga/GT - 001 - A Wish.mkv',
      'Hall (2025) [1080p]/Hall.2025.mp4',
      'Hall (2025) [1080p]/Subs/British _ Forced.eng.srt',
      'Hall (2025) [1080p]/Subs/British _ SDH.eng.HI.srt',
      'Hall (2025) [1080p]/Subs/English.srt',
    ]) {
      await File(p.join(tmp.path, f)).create(recursive: true);
    }
    final r = (await scan([MediaSource(tmp.path, SourceKind.movies)], (_, _) {}))!;
    final by = {for (final t in r.titles) t.name: t};
    expect(by.keys, unorderedEquals(['Heroes', 'One Piece', 'GT', 'GT - A Legacy', 'Hall']));
    expect(by['Heroes']!.items.map((i) => i.episode), [1, 2, 10, 11]);
    expect(by['Heroes']!.year, 2018);
    expect(by['Hall']!.items.single.subtitles.map((s) => p.basename(s.path)), [
      'English.srt',
      'British _ SDH.eng.HI.srt',
      'British _ Forced.eng.srt',
    ]);
    expect(by['Hall']!.items.single.subtitles.map((s) => s.language).toSet(), {'English'});
  });

  test('episodes known by their neighbours; sequels and recordings stay single', () {
    Map<int, String> of(List<String> s) => episodeRuns(s).map((_, e) => MapEntry(e.episode, e.showFromFile));
    expect(of([for (var i = 9; i < 13; i++) '[K-F&AKUPX]_One_Piece_0${'$i'.padLeft(2, '0')}_[9A20CC3$i]']), {
      for (var i = 9; i < 13; i++) i: 'One Piece',
    });
    expect(of(['one-piece-340', 'one-piece-341', 'one-piece-342', 'one-piece-344']).keys, [340, 341, 342, 344]);
    expect(of(['naruto-shippuuden227-lq', 'Naruto Shippuuden 055', 'Naruto_Shippuuden_238__400p__DL', 'Naruto_Shippuuden_051_052']).keys, [227, 55, 238, 51]);
    expect(of([for (var i = 1; i < 6; i++) 'Teman Lelaki Upahan Episod $i']).length, 5);
    expect(of([for (var i = 1; i < 6; i++) 'Teduhan Kasih.E0$i']), {for (var i = 1; i < 6; i++) i: 'Teduhan Kasih'});
    expect(of(['001-002', '003', '49.flv', '50']).keys, [1, 3, 49, 50]);
    // A different release fills the gap.
    expect(of(['Boys_Over_Flowers_01_x', for (var i = 2; i < 14; i++) '_www.di-4.com_Hana-Yori-Dango-Eps$i']).length, 13);
    for (final films in [
      ['Movie 01 The Dead Zone', 'Movie 02 B', 'Movie 03 C', 'Movie 04 Lord Slug'],
      ['Critters.1986.720p', 'Critters.2.1988.720p', 'Critters.3.1991.720p', 'Critters.4.1992.720p', 'Critters.5.1993'],
      ['Young & Dangerous 4', 'Young & Dangerous 5', 'Young & Dangerous 6 - Born', 'Young & Dangerous 7'],
      ['VID_20200203_212641', 'VID_20200204_212641', 'IMG_0001', 'IMG_0002', 'IMG_0003', 'IMG_0004'],
      ['Detective Conan - Movie 11v2 - J', 'Detective Conan - Movie 12 - F', 'Detective Conan - Movie 13 - T', 'Detective Conan - Movie 14 - L'],
      ['O11.2001.BRRip', 'O12.2004.BRRip', 'O13.2007.BRRip'],
    ]) {
      expect(of(films), isEmpty, reason: films.first);
    }
  });

  test('subtitle languages', () {
    expect(subtitleLanguage('Film.2019.en', videoStem: 'Film.2019'), 'English');
    expect(subtitleLanguage('Film.2019.may', videoStem: 'Film.2019'), 'Malay');
    expect(subtitleLanguage('2_English'), 'English');
    expect(subtitleLanguage('Film.2019', videoStem: 'Film.2019'), isNull);
    expect(subtitleLanguage('Finding.My.Id.Card.2019'), isNull);
  });

  test('scan groups films, episodes, subtitles, artwork and photos', () async {
    final tmp = await Directory.systemTemp.createTemp('kodix');
    addTearDown(() => tmp.delete(recursive: true));
    for (final f in [
      'Movies/Loose.Film.2010.1080p.mkv',
      'Movies/Loose.Film.2010.1080p.en.srt',
      'Movies/Loose.Film.2.2012.mkv',
      'Movies/Dune (2021)/dune.part.one.sample.mkv',
      'Movies/Dune (2021)/d1.mkv',
      'Movies/Dune (2021)/whatever.srt',
      'Movies/Dune (2021)/poster.jpg',
      'Movies/Dune (2021)/Subs/3_Malay.srt',
      'TV/Dark/Season 1/Dark.S01E01.mkv',
      'TV/Dark/Season 1/Dark.S01E02.mkv',
      'TV/Dark/Season 2/01 - Beginnings.mkv',
      'TV/Lost.S01E01.Pilot.mkv',
      'Photos/Trip/10.jpg',
      'Photos/Trip/9.jpg',
    ]) {
      await File(p.join(tmp.path, f)).create(recursive: true);
    }
    MediaSource src(String d, SourceKind k) => MediaSource(p.join(tmp.path, d), k);
    final r = (await scan([
      src('Movies', SourceKind.movies),
      src('TV', SourceKind.series),
      src('Photos', SourceKind.photos),
      src('Missing', SourceKind.movies),
    ], (_, _) {}))!;
    final by = {for (final t in r.titles) t.id: t};
    expect(by.keys, unorderedEquals(['m:loose film:2010', 'm:loose film 2:2012', 'm:dune:2021', 's:dark', 's:lost']));
    expect(by['m:loose film:2010']!.items.single.subtitles.single.language, 'English');
    expect(by['m:loose film 2:2012']!.items.single.subtitles, isEmpty);
    expect(by['m:dune:2021']!.items.single.subtitles.map((s) => s.language), [null, 'Malay']);
    expect(by['m:dune:2021']!.extras.poster, endsWith('poster.jpg'));
    expect(by['s:dark']!.items.map((i) => i.code), ['S01 E01', 'S01 E02', 'S02 E01']);
    expect(r.albums.single.photos.map(p.basename), ['9.jpg', '10.jpg']);
    expect(r.failedDirs.single, endsWith('Missing'));
  });

  test('library scans, keeps titles while the server is away, and reloads', () async {
    final tmp = await Directory.systemTemp.createTemp('kodix');
    addTearDown(() => tmp.delete(recursive: true));
    final films = p.join(tmp.path, 'Films');
    await File(p.join(films, 'Dune (2021)', 'dune.mkv')).create(recursive: true);
    final lib = Library(await Directory(p.join(tmp.path, 'data')).create());
    await lib.load();
    await lib.addSource(MediaSource(films, SourceKind.movies));
    expect(lib.titles.single.name, 'Dune');

    await Directory(films).rename('$films-away');
    await lib.refresh();
    expect(lib.offline, [films]);
    expect(lib.titles.single.name, 'Dune');
    await lib.flush();

    final again = Library(lib.root);
    await again.load();
    expect(again.titles.single.items.single.path, endsWith('dune.mkv'));
    await Directory('$films-away').rename(films);
    await File(p.join(films, 'Dune (2021)', 'dune.mkv')).delete();
    await again.refresh();
    expect(again.titles, isEmpty);
    await again.flush();
  });

  test('old containers go to the processor on Android', () {
    bool f(String path, {bool android = true, bool asked = false}) => processorDecodes(path, android: android, asked: asked);
    expect(f('smb://nas/One Piece/One Piece - 300.AVI'), isTrue);
    expect(f(r'\\nas\One Piece - 300.avi', android: false), isFalse);
    expect(f('smb://nas/Film.2160p.mkv'), isFalse);
    expect(f('smb://nas/Film.mkv', asked: true), isTrue);
  });

  test('only the Mi Box jumps to whole pictures', () {
    expect(jumpsToWholePictures('MIBOX4\n'), isTrue);
    expect(jumpsToWholePictures('AQUOS TV\n'), isFalse);
    expect(jumpsToWholePictures(''), isFalse);
  });

  test('Android share paths', () {
    String clean(String s) => cleanSourcePath(s, windows: false);
    for (final typed in [r'\\mediabox\all Films 2\', 'smb://user@mediabox/all Films 2', 'mediabox/all Films 2/', '//mediabox//all Films 2']) {
      expect(clean(typed), 'smb://mediabox/all Films 2', reason: typed);
    }
    expect(clean('/storage/emulated/0/Movies'), '/storage/emulated/0/Movies');
    expect(sourcePathProblem(clean('mediabox')), isNotNull);
    expect(sourcePathProblem(clean('mediabox/films')), isNull);
    expect(SmbLogin.serverOf('smb://Mediabox:4450/films/a.mkv'), 'mediabox');
    // Android's path rules must hold for these too: grouping and "is it below" depend on them.
    final posix = p.Context(style: p.Style.posix, current: '/data');
    expect(posix.dirname('smb://mediabox/films/Up (2009)/Up.mkv'), 'smb://mediabox/films/Up (2009)');
    expect(posix.isWithin('smb://mediabox/films', 'smb://mediabox/films/Up (2009)/Up.mkv'), isTrue);
    expect(posix.isWithin('smb://mediabox/films', 'smb://mediabox/films2/Up.mkv'), isFalse);
    expect(posix.equals('smb://mediabox/films', 'smb://mediabox/films'), isTrue);
  });

  test('server passwords are stored by Windows and can be removed', () async {
    const path = r'\\kodix-test-server\share\films';
    expect(SmbLogin.serverOf(path), 'kodix-test-server');
    expect(SmbLogin.serverOf(r'D:\Films'), isNull);
    expect(SmbLogin.savedUser(path), isNull);
    addTearDown(() => SmbLogin.forget('kodix-test-server'));
    expect(await SmbLogin.save(path, 'tester', 'not-a-real-password'), isTrue);
    expect(SmbLogin.savedUser(path), 'tester');
    SmbLogin.forget('kodix-test-server');
    expect(SmbLogin.savedUser(path), isNull);
  }, skip: !Platform.isWindows);

  group('parallel reader', () {
    final data = Uint8List.fromList(List.generate(300007, (i) => (i * 31 + i ~/ 977) & 255));
    ParallelReader make({bool Function()? fail, int maxBlocks = 12}) => ParallelReader(
      'x',
      open: (_) async => FakeReader(data, fail ?? () => false),
      blockSize: 4096,
      readAhead: 6,
      maxBlocks: maxBlocks,
    );
    Future<Uint8List> all(Stream<Uint8List> s) async {
      final b = BytesBuilder();
      await s.forEach(b.add);
      return b.takeBytes();
    }

    test('returns exact bytes for any range, also with eviction', () async {
      final r = make();
      expect(await all(r.read(0, data.length)), data);
      expect(await all(r.read(299000, 999999)), data.sublist(299000));
      expect(await all(r.read(4095, 4097)), data.sublist(4095, 4097));
      expect(await all(r.read(100, 200000)), data.sublist(100, 200000));
    });

    test('recovers from network errors', () async {
      var n = 0;
      final r = make(fail: () => ++n % 9 == 0);
      expect(await all(r.read(0, data.length)), data);
    });

    test('abandoned reads do not block later ones', () async {
      final r = make();
      await r.read(0, data.length).first;
      expect(r.active, isFalse);
      expect(await all(r.read(150000, 160000)), data.sublist(150000, 160000));
    });
  });

  group('film kept on disk', () {
    const block = 4096;
    final data = Uint8List.fromList(List.generate(200 * block + 77, (i) => (i * 31 + i ~/ 977) & 255));
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('kodix_disk'));
    tearDown(() => dir.deleteSync(recursive: true));
    ParallelReader make(int slots, {bool Function()? fail, String? at}) => ParallelReader(
      'x',
      open: (_) async => FakeReader(data, fail ?? () => false),
      blockSize: block,
      readAhead: 6,
      maxBlocks: 12,
      disk: DiskStore(File(at ?? p.join(dir.path, 'a', '0.part')), block, slots),
    );
    Future<void> until(bool Function() ok) async {
      for (var i = 0; i < 400 && !ok(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ok(), isTrue);
    }

    test('plays on while the network is gone, then gives the space back', () async {
      var gone = false;
      final r = make(80, fail: () => gone);
      final got = BytesBuilder();
      final film = StreamIterator(r.read(0, data.length));
      await film.moveNext();
      got.add(film.current);
      await until(() => r.stats()['aheadBytes']! >= 70 * block);
      gone = true;
      while (got.length < 60 * block) {
        await film.moveNext().timeout(const Duration(seconds: 2));
        got.add(film.current);
      }
      gone = false;
      while (await film.moveNext()) {
        got.add(film.current);
      }
      expect(got.takeBytes(), data);
      expect(File(p.join(dir.path, 'a', '0.part')).lengthSync(), lessThanOrEqualTo(80 * block));
      await r.rest();
      expect(File(p.join(dir.path, 'a', '0.part')).existsSync(), isFalse);
      expect(await r.read(0, data.length).fold<int>(0, (n, b) => n + b.length), data.length, reason: 'usable again');
      await r.dispose();
    });

    test('jumps and a small store still give exact bytes', () async {
      final r = make(16);
      for (final (from, to) in [(0, 300000), (700000, data.length), (5, 400000), (390000, 800000)]) {
        final b = BytesBuilder();
        await r.read(from, to).forEach(b.add);
        expect(b.takeBytes(), data.sublist(from, to));
      }
      await r.dispose();
    });

    test('a disk that refuses costs nothing but the buffer', () async {
      File(p.join(dir.path, 'blocked')).createSync();
      final r = make(80, at: p.join(dir.path, 'blocked', '0.part'));
      final b = BytesBuilder();
      await r.read(0, data.length).forEach(b.add);
      expect(b.takeBytes(), data);
      await r.dispose();
    });
  });

  test('films are drawn at screen size in their own shape', () {
    expect(fitInside(const Size(640, 480), const Size(1920, 1080)), const Size(1440, 1080));
    expect(fitInside(const Size(3840, 1600), const Size(1920, 1080)), const Size(1920, 800));
    expect(fitInside(const Size(0, 0), const Size(1920, 1080)), isNull);
    expect(PictureQuality.automatic.on(android: false), PictureQuality.high);
    expect(PictureQuality.automatic.on(android: false, tooHeavy: true), PictureQuality.fast);
    expect(PictureQuality.automatic.on(android: true), PictureQuality.fast);
    expect(PictureQuality.high.on(android: true, tooHeavy: true), PictureQuality.high);
  });

  test('source paths', () {
    expect(cleanSourcePath('smb://nas/Media/Movies/'), r'\\nas\Media\Movies');
    expect(cleanSourcePath(r'"\\nas\Media"'), r'\\nas\Media');
    expect(cleanSourcePath('D:/Films'), r'D:\Films');
    expect(sourcePathProblem(r'\\nas'), isNotNull);
    expect(sourcePathProblem(r'\\nas\Media'), isNull);
  }, skip: !Platform.isWindows);

  test('range headers', () {
    expect(parseRange(null, 100), (0, 100, false));
    expect(parseRange('bytes=10-19', 100), (10, 20, true));
    expect(parseRange('bytes=90-', 100), (90, 100, true));
    expect(parseRange('bytes=-5', 100), (95, 100, true));
    expect(parseRange('bytes=100-', 100), isNull);
  });

  test('stream server serves ranges and refuses other callers', () async {
    final tmp = await Directory.systemTemp.createTemp('kodix');
    addTearDown(() => tmp.delete(recursive: true));
    final bytes = Uint8List.fromList(List.generate(3 << 20, (i) => (i ^ (i >> 9)) & 255));
    final f = await File(p.join(tmp.path, 'film é.mkv')).writeAsBytes(bytes);
    final s = await StreamServer.start();
    await HttpOverrides.runWithHttpOverrides(() async {
      final http = HttpClient();
      Future<(int, List<int>)> get(String url, [String? range]) async {
        final req = await http.getUrl(Uri.parse(url));
        if (range != null) req.headers.set('range', range);
        final res = await req.close();
        return (res.statusCode, await res.expand((x) => x).toList());
      }

      final whole = await get(s.url(f.path));
      expect(whole.$1, 200);
      expect(listEquals(whole.$2, bytes), isTrue);
      final (code, part) = await get(s.url(f.path), 'bytes=1048570-1048580');
      expect(code, 206);
      expect(part, bytes.sublist(1048570, 1048581));
      expect((await get(s.url('${f.path}.nope'))).$1, 404);
      final u = Uri.parse(s.url(f.path));
      expect((await get(u.replace(pathSegments: ['wrong', ...u.pathSegments.skip(1)]).toString())).$1, 404);
      http.close(force: true);
      await s.release(f.path);
    }, _RealHttp());
  });
}

class _RealHttp extends HttpOverrides {}
