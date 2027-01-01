import 'dart:async';
import 'dart:collection';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../net/files.dart';
import 'models.dart';
import 'name_parser.dart';

class ScanResult {
  ScanResult(this.titles, this.albums, this.failedDirs);
  final List<Title> titles;
  final List<PhotoAlbum> albums;

  /// Folders that could not be read. Anything known below them must be kept.
  final List<String> failedDirs;
}

class _Listing {
  _Listing(this.source, this.dir);
  final MediaSource source;
  final String dir;
  final files = <String>[];
  final subdirs = <String>[];
}

const _videoExt = {
  '.mkv', '.mp4', '.m4v', '.avi', '.mov', '.wmv', '.ts', '.m2ts', '.mts', '.mpg', '.mpeg',
  '.webm', '.flv', '.divx', '.vob', '.ogm', '.rmvb', '.3gp', //
};
const _subExt = {'.srt', '.ass', '.ssa', '.sub', '.vtt', '.sup'};
const _photoExt = {'.jpg', '.jpeg', '.png', '.webp', '.bmp', '.gif'};
const _imageExt = {'.jpg', '.jpeg', '.png', '.webp'};
final _skipDir = RegExp(
  r'^(\..*|@.*|#.*|\$.*|system volume information|lost\+found|extras?|featurettes?|trailers?|samples?|'
  r'behind the scenes|deleted scenes|interviews|extrafanart|extrathumbs|\.actors)$',
  caseSensitive: false,
);
final _skipVideo = RegExp(r'(?<![a-z])(sample|trailer)$|\btrailer\s*\d*\s*[\[(].*$|-(featurette|behindthescenes|deleted|interview)$', caseSensitive: false);
final _subsDir = RegExp(r'^(subs?|subtitles?|srt)$', caseSensitive: false);
final _genericDir = RegExp(
  r'^(?:(?:all|my|other) )?(tv|tv ?shows?|shows|series|tv ?series|movies?|films?|videos?|media|downloads?|anime|dramas?|cartoons?|new|unsorted|completed?)$',
  caseSensitive: false,
);

enum ScanCommand { pause, resume, stop }

/// Steers a scan that runs on another isolate.
class ScanControl {
  SendPort? _to;
  ScanCommand? _last;

  void send(ScanCommand c) {
    _last = c;
    _to?.send(c);
  }
}

/// Lists every source on a background isolate. Null when it was stopped.
Future<ScanResult?> scanSources(
  List<MediaSource> sources,
  void Function(int files, int folders) onProgress, {
  void Function()? prepare,
  ScanControl? control,
}) async {
  final port = ReceivePort();
  final sub = port.listen((m) {
    if (m is SendPort) {
      control?._to = m;
      if (control?._last case final c?) m.send(c);
    } else {
      final (files, folders) = m as (int, int);
      onProgress(files, folders);
    }
  });
  try {
    return await _scanIsolate(sources, port.sendPort, prepare);
  } finally {
    control?._to = null;
    await sub.cancel();
    port.close();
  }
}

// On its own, so the isolate closure captures nothing but these values.
Future<ScanResult?> _scanIsolate(List<MediaSource> sources, SendPort port, void Function()? prepare) => Isolate.run(() async {
  prepare?.call();
  final commands = ReceivePort();
  port.send(commands.sendPort);
  try {
    return await scan(sources, (files, folders) => port.send((files, folders)), commands: commands.cast<ScanCommand>());
  } finally {
    commands.close();
  }
});

Future<ScanResult?> scan(
  List<MediaSource> sources,
  void Function(int files, int folders) progress, {
  Stream<ScanCommand>? commands,
}) async {
  final failed = <String>[];
  final listings = <String, _Listing>{};
  final queue = Queue<_Listing>.of([for (final s in sources) _Listing(s, s.path)]);
  var running = 0, found = 0, paused = false, stopped = false;
  final sent = Stopwatch()..start();
  final finished = Completer<void>();

  // Many folders are listed at once: over WiFi the wait is round trips, not data.
  void pump() {
    while (!paused && !stopped && running < 16 && queue.isNotEmpty) {
      final l = queue.removeFirst();
      if (listings.containsKey(l.dir)) continue;
      listings[l.dir] = l;
      running++;
      _list(l)
          .then((_) {
            for (final d in l.subdirs) {
              if (!_skipDir.hasMatch(p.basename(d))) queue.add(_Listing(l.source, d));
            }
            found += l.files.length;
            if (sent.elapsedMilliseconds > 150) {
              progress(found, listings.length);
              sent.reset();
            }
          }, onError: (Object e) {
            // In the device's log, for finding out why a folder can't be read.
            // ignore: avoid_print
            print('Could not list ${l.dir}: $e');
            failed.add(l.dir);
          })
          .whenComplete(() {
            running--;
            pump();
          });
    }
    if (running == 0 && queue.isEmpty && !finished.isCompleted) finished.complete();
  }

  commands?.listen((c) {
    paused = c == ScanCommand.pause;
    if (c == ScanCommand.stop) {
      stopped = true;
      if (!finished.isCompleted) finished.complete();
    } else {
      pump();
    }
  });
  pump();
  await finished.future;
  if (stopped) return null;
  progress(found, listings.length);

  final titles = <String, Title>{};
  final albums = <PhotoAlbum>[];
  for (final l in listings.values) {
    if (l.source.kind == SourceKind.photos) {
      final photos = [for (final f in l.files) if (_photoExt.contains(_ext(f))) f]..sort(naturalOrder);
      if (photos.isNotEmpty) albums.add(PhotoAlbum(l.dir, p.basename(l.dir), photos));
    } else {
      _videos(l, listings, titles);
    }
  }
  for (final t in titles.values) {
    t.items.sort((a, b) {
      final s = (a.season ?? 0).compareTo(b.season ?? 0);
      if (s != 0) return s;
      final e = (a.episode ?? 0).compareTo(b.episode ?? 0);
      return e != 0 ? e : naturalOrder(a.path, b.path);
    });
  }
  albums.sort((a, b) => naturalOrder(a.name, b.name));
  return ScanResult(titles.values.toList(), albums, failed);
}

Future<void> _list(_Listing l) async {
  final r = await listFolder(l.dir);
  l.subdirs.addAll(r.folders);
  l.files.addAll(r.files);
}

String _ext(String f) => p.extension(f).toLowerCase();
String _stem(String f) => p.basenameWithoutExtension(f);

void _videos(_Listing l, Map<String, _Listing> all, Map<String, Title> titles) {
  final videos = [
    for (final f in l.files)
      if (_videoExt.contains(_ext(f)) && !_skipVideo.hasMatch(_stem(f)) && !p.basename(f).startsWith('.')) f,
  ];
  if (videos.isEmpty) return;
  final isRoot = p.equals(l.dir, l.source.path);
  final folderSeason = seasonFromFolder(p.basename(l.dir));
  final seriesSource = l.source.kind == SourceKind.series;

  final saidSeason = seasonSaid(p.basename(l.dir));
  final runs = episodeRuns([for (final v in videos) _stem(v)], folderSeason: folderSeason, saidSeason: saidSeason);

  for (final v in videos) {
    final stem = _stem(v);
    final ep =
        parseEpisode(
          stem,
          loose: seriesSource || folderSeason != null,
          many: videos.length > 1,
          folderSeason: folderSeason,
          saidSeason: saidSeason,
        ) ??
        runs[stem];
    if (ep != null) {
      _episode(l, v, ep, videos, all, titles);
      continue;
    }
    // A folder that holds one film names it better than most file names do.
    var name = parseTitle(stem);
    // Not when subfolders hold more of it, like a special beside its seasons.
    final leaf = !l.subdirs.any((d) => !_skipDir.hasMatch(p.basename(d)) && !_subsDir.hasMatch(p.basename(d)));
    if (!isRoot && leaf && videos.length == 1 && !_genericDir.hasMatch(p.basename(l.dir))) {
      final folder = parseTitle(p.basename(l.dir));
      if (folder.year != null || name.year == null) name = ParsedName(folder.title, folder.year ?? name.year);
    }
    final id = 'm:${normalizeTitle(name.title)}:${name.year ?? ''}';
    final t = titles.putIfAbsent(id, () => Title(id: id, isSeries: false, name: name.title, year: name.year, items: []));
    t.items.add(VideoItem(path: v, subtitles: _subtitles(l, v, videos, all)));
    if (t.extras.isEmpty) t.extras = _extras(l.files, stem, folderArt: videos.length == 1 && !isRoot);
  }
}

void _episode(_Listing l, String v, ParsedEpisode ep, List<String> videos, Map<String, _Listing> all, Map<String, Title> titles) {
  // Show folder: nearest one above the file that is not a season folder.
  var dir = l.dir;
  bool splits(String d) => seasonFromFolder(p.basename(d)) != null || (isGroupFolder(p.basename(d)) && !p.equals(p.dirname(d), l.source.path));
  while (!p.equals(dir, l.source.path) && splits(dir)) {
    dir = p.dirname(dir);
  }
  final folder = p.basename(dir);
  final usable = !p.equals(dir, l.source.path) && !_genericDir.hasMatch(folder);
  var show = usable ? parseShowFolder(folder) : ParsedName(ep.showFromFile, null);
  if (show.title.isEmpty) show = parseShowFolder(folder);

  final id = 's:${normalizeTitle(show.title)}';
  final t = titles.putIfAbsent(id, () => Title(id: id, isSeries: true, name: show.title, year: show.year, items: []));
  if (t.altName == null && ep.showFromFile.isNotEmpty && normalizeTitle(ep.showFromFile) != normalizeTitle(show.title)) {
    t.altName = ep.showFromFile;
  }
  t.year ??= show.year;
  t.fileYear ??= show.year;
  t.items.add(
    VideoItem(path: v, season: ep.season, episode: ep.episode, name: ep.name, subtitles: _subtitles(l, v, videos, all)),
  );
  if (t.extras.isEmpty && usable && all[dir] != null) {
    t.extras = _extras(all[dir]!.files, 'tvshow', folderArt: true);
  }
}

List<SubtitleFile> _subtitles(_Listing l, String video, List<String> videos, Map<String, _Listing> all) {
  final stem = _stem(video).toLowerCase();
  final out = <SubtitleFile>[];
  final alone = videos.length == 1;

  void take(Iterable<String> files, {required bool any}) {
    for (final f in files) {
      if (!_subExt.contains(_ext(f))) continue;
      final s = _stem(f).toLowerCase();
      // "Film 2.srt" must not attach to "Film.mkv" when both films share a folder.
      final mine = s == stem || (s.startsWith(stem) && RegExp(r'^[ ._\-\[(]').hasMatch(s.substring(stem.length)));
      if (mine || any) out.add(SubtitleFile(f, subtitleLanguage(_stem(f), videoStem: _stem(video))));
    }
  }

  take(l.files, any: alone);
  for (final d in l.subdirs) {
    if (!_subsDir.hasMatch(p.basename(d))) continue;
    final subs = all[d];
    if (subs == null) continue;
    take(subs.files, any: alone);
    for (final inner in subs.subdirs) {
      if (p.basename(inner).toLowerCase() == stem) take(all[inner]?.files ?? const [], any: true);
    }
  }
  // Full subtitles first; "forced" ones hold only a few lines.
  return [
    for (var rank = 0; rank < 3; rank++) ...out.where((s) => subtitleRank(_stem(s.path)) == rank),
  ];
}

LocalExtras _extras(List<String> files, String stem, {required bool folderArt}) {
  final byName = {for (final f in files) p.basename(f).toLowerCase(): f};
  final s = stem.toLowerCase();
  String? image(List<String> names) {
    for (final n in names) {
      for (final e in _imageExt) {
        final hit = byName['$n$e'];
        if (hit != null) return hit;
      }
    }
    return null;
  }

  return LocalExtras(
    nfo: byName['$s.nfo'] ?? (folderArt ? byName['movie.nfo'] ?? byName['tvshow.nfo'] : null),
    poster: image(['$s-poster', if (folderArt) ...['poster', 'folder', 'cover', 'movie'], s]),
    fanart: image(['$s-fanart', '$s-backdrop', if (folderArt) ...['fanart', 'backdrop', 'background', 'landscape']]),
    logo: image(['$s-clearlogo', '$s-logo', if (folderArt) ...['clearlogo', 'logo']]),
  );
}

final _digits = RegExp(r'\d+|\D+');

/// Like a person sorts: 9 before 10.
int naturalOrder(String a, String b) {
  final x = _digits.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final y = _digits.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final m = BigInt.tryParse(x[i]), n = BigInt.tryParse(y[i]);
    final c = m != null && n != null ? m.compareTo(n) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}
