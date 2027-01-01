import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../net/smb_login.dart';
import 'catalogue.dart';
import 'downloads.dart';
import 'models.dart';
import 'scanner.dart';
import 'shared_store.dart';
import 'picture.dart';
import 'sound.dart';
import 'tmdb.dart';

enum KeyStatus { none, unchecked, good, rejected }

/// Everything the interface shows. Loaded from disk once, then kept in memory,
/// so browsing never touches the network.
class Library extends ChangeNotifier {
  Library(this.root, {this.prepareIsolate, this.builtInKey = ''}) : tmdbKey = builtInKey;
  final Directory root;

  /// Used unless the viewer enters a key of their own.
  final String builtInKey;

  /// Gives a background isolate access to shares, where that takes set-up.
  final void Function()? prepareIsolate;

  List<MediaSource> sources = [];
  List<Title> titles = [];
  List<PhotoAlbum> albums = [];

  /// What the folders that are turned off hold, set aside with its artwork and
  /// details so that turning one on again costs nothing.
  List<Title> _hidden = [];
  List<PhotoAlbum> _hiddenAlbums = [];
  List<MediaSource> get enabledSources => [for (final s in sources) if (s.enabled) s];
  Map<String, WatchState> watched = {};
  Set<String> myList = {};

  /// Titles the viewer switched to the processor because the picture was wrong.
  Set<String> compatible = {};
  String tmdbKey;
  KeyStatus keyStatus = KeyStatus.none;
  String subtitleLanguage = 'English';

  /// Chosen while a film played, and kept for every film after it.
  double subtitleScale = 1;

  /// Kodix's folder on the SD card or USB drive that new downloads go to; null is
  /// the device's own storage. [downloadPlaceName] is what that drive is called.
  String? downloadPlace, downloadPlaceName;
  SoundBoost sound = SoundBoost.louder;

  /// The light loudness filter: null until the device turned out too slow or somebody chose.
  bool? lightSound;
  PictureQuality picture = PictureQuality.automatic;

  /// Android: the screen takes over the film's frame rate.
  bool matchScreen = true;

  /// Looks for a new version when the app starts.
  bool autoUpdate = true;

  /// Whether a film's page starts a preview by itself.
  bool autoPreview = true;

  late final catalogue = Catalogue(this);
  late final downloads = Downloads(this);

  /// Sources that could not be reached in the last scan.
  List<String> offline = [];

  File get _libraryFile => File(p.join(root.path, 'library.json'));
  File get _stateFile => File(p.join(root.path, 'state.json'));
  Directory get _art => Directory(p.join(root.path, 'art'));
  File art(String name) => File(p.join(_art.path, name));

  Iterable<Title> get movies => titles.where((t) => !t.isSeries);
  Iterable<Title> get series => titles.where((t) => t.isSeries);

  Future<void> load() async {
    await _art.create(recursive: true);
    await downloads.load();
    final s = await _read(_stateFile);
    if (s != null) {
      sources = [for (final x in s['sources'] as List) MediaSource.fromJson(x as Map<String, dynamic>)];
      watched = (s['watched'] as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, WatchState.fromJson(v as Map<String, dynamic>)),
      );
      myList = {...(s['myList'] as List).cast<String>()};
      compatible = {...(s['compatible'] as List? ?? const []).cast<String>()};
      final own = s['tmdbKey'] as String? ?? '';
      if (own.isNotEmpty) tmdbKey = own;
      picture = PictureQuality.values.asNameMap()[s['picture']] ?? picture;
      matchScreen = s['matchScreen'] as bool? ?? matchScreen;
      autoUpdate = s['autoUpdate'] as bool? ?? autoUpdate;
      autoPreview = s['autoPreview'] as bool? ?? autoPreview;
      sound = SoundBoost.values.asNameMap()[s['sound']] ?? sound;
      lightSound = s['lightSound'] as bool?;
      subtitleLanguage = s['subtitleLanguage'] as String? ?? subtitleLanguage;
      subtitleScale = (s['subtitleScale'] as num?)?.toDouble() ?? subtitleScale;
      downloadPlace = s['downloadPlace'] as String?;
      downloadPlaceName = s['downloadPlaceName'] as String?;
    }
    keyStatus = tmdbKey.isEmpty ? KeyStatus.none : KeyStatus.unchecked;
    // Kept, so that it survives an update to a version without a key of its own.
    if (builtInKey.isNotEmpty && (s?['tmdbKey'] as String? ?? '').isEmpty) unawaited(_saveState());
    final l = await _read(_libraryFile);
    if (l != null) {
      titles = [for (final x in l['titles'] as List) Title.fromJson(x as Map<String, dynamic>)];
      albums = [for (final x in l['albums'] as List) PhotoAlbum.fromJson(x as Map<String, dynamic>)];
      _hidden = [for (final x in l['hidden'] as List? ?? const []) Title.fromJson(x as Map<String, dynamic>)];
      _hiddenAlbums = [for (final x in l['hiddenAlbums'] as List? ?? const []) PhotoAlbum.fromJson(x as Map<String, dynamic>)];
      _arrange();
      if ((l['matcher'] as int? ?? 1) < matcherVersion) {
        for (final t in [...titles, ..._hidden]) {
          if (t.tmdbId == null || t.items.any((i) => i.isEpisode && i.still == null)) t.looked = false;
        }
      }
    }
  }

  static Future<Map<String, dynamic>?> _read(File f) async {
    for (final c in [f, File('${f.path}.bak')]) {
      try {
        if (await c.exists()) return jsonDecode(await c.readAsString()) as Map<String, dynamic>;
      } on Exception catch (e) {
        debugPrint('Could not read ${c.path}: $e');
      }
    }
    return null;
  }

  // Writes go one after another and through a temp file, so a crash can't leave half a file.
  Future<void> _writes = Future.value();
  Future<void> _write(File f, Map<String, dynamic> data) => _writes = _writes.then((_) async {
    try {
      final text = await _encode(data);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      if (await f.exists()) await f.rename('${f.path}.bak');
      await tmp.rename(f.path);
    } on Exception catch (e) {
      debugPrint('Could not save ${f.path}: $e');
    }
  });

  Future<void> _saveState() => _write(_stateFile, {
    'sources': [for (final s in sources) s.toJson()],
    'watched': watched.map((k, v) => MapEntry(k, v.toJson())),
    'myList': myList.toList(),
    'compatible': compatible.toList(),
    if (tmdbKey.isNotEmpty) 'tmdbKey': tmdbKey,
    'autoUpdate': autoUpdate,
    'autoPreview': autoPreview,
    'subtitleLanguage': subtitleLanguage,
    'subtitleScale': subtitleScale,
    if (downloadPlace != null) 'downloadPlace': downloadPlace,
    if (downloadPlaceName != null) 'downloadPlaceName': downloadPlaceName,
    'sound': sound.name,
    'lightSound': lightSound,
    'picture': picture.name,
    'matchScreen': matchScreen,
  });

  Future<void> saveLibrary() => _write(_libraryFile, {
    'titles': [for (final t in titles) t.toJson()],
    'albums': [for (final a in albums) a.toJson()],
    'hidden': [for (final t in _hidden) t.toJson()],
    'hiddenAlbums': [for (final a in _hiddenAlbums) a.toJson()],
    'matcher': matcherVersion,
  });

  Future<void> flush() => Future.wait([_writes, downloads.flush()]);

  // ---- Settings ----

  Future<void> addSource(MediaSource s) async {
    // Servers don't care about capital letters. A folder that is there already
    // keeps its spelling, as watch progress is remembered by the path.
    final same = sources.where((x) => p.equals(x.path.toLowerCase(), s.path.toLowerCase())).firstOrNull;
    if (same != null) s = MediaSource(same.path, s.kind);
    sources = [...sources.where((x) => x != same), s];
    _arrange();
    notifyListeners();
    await _saveState();
    await refresh();
  }

  Future<void> removeSource(MediaSource s) async {
    sources = sources.where((x) => x != s).toList();
    final server = SmbLogin.serverOf(s.path);
    if (server != null && !sources.any((x) => SmbLogin.serverOf(x.path) == server)) SmbLogin.forget(server);
    bool gone(String f) => p.isWithin(s.path, f);
    for (final t in [...titles, ..._hidden]) {
      t.items.removeWhere((i) => gone(i.path));
    }
    titles = titles.where((t) => t.items.isNotEmpty).toList();
    _hidden = _hidden.where((t) => t.items.isNotEmpty).toList();
    albums = albums.where((a) => !gone(a.path) && !p.equals(a.path, s.path)).toList();
    _hiddenAlbums = _hiddenAlbums.where((a) => !gone(a.path) && !p.equals(a.path, s.path)).toList();
    _arrange();
    offline = offline.where((o) => o != s.path).toList();
    notifyListeners();
    await _saveState();
    await saveLibrary();
    // A scan in progress still has the old list.
    if (catalogue.running) await refresh();
  }

  /// Turns a folder on or off without forgetting anything about it.
  Future<void> setSourceEnabled(MediaSource s, bool on) async {
    sources = [for (final x in sources) x == s ? MediaSource(x.path, x.kind, enabled: on) : x];
    _arrange();
    offline = offline.where((o) => enabledSources.any((x) => x.path == o)).toList();
    notifyListeners();
    await _saveState();
    await saveLibrary();
    // Turned on: look for what is new. A scan in progress still has the old list.
    if (on || catalogue.running) await refresh();
  }

  /// Sorts everything into what is shown and what is set aside. One title can
  /// have files in both: the same film from a share and from a web folder.
  void _arrange() {
    bool covers(MediaSource s, String f) => p.isWithin(s.path, f) || p.equals(s.path, f);
    bool aside(String f) =>
        !sources.any((s) => s.enabled && covers(s, f)) && sources.any((s) => !s.enabled && covers(s, f));

    final shown = <String, Title>{for (final t in titles) t.id: t};
    final other = <String, Title>{for (final t in _hidden) t.id: t};
    final nowShown = <Title>[], nowHidden = <Title>[];
    for (final id in {...shown.keys, ...other.keys}) {
      final a = shown[id], b = other[id];
      final base = a ?? b!;
      if (a != null && b != null && !a.looked && b.looked) a.copyDetailsFrom(b);
      final items = {for (final t in [?a, ?b]) for (final i in t.items) i.path: i}.values.toList()
        ..sort((x, y) => ((x.season ?? 0) * 1000 + (x.episode ?? 0)).compareTo((y.season ?? 0) * 1000 + (y.episode ?? 0)));
      final on = [for (final i in items) if (!aside(i.path)) i];
      final off = [for (final i in items) if (aside(i.path)) i];
      if (on.isNotEmpty) nowShown.add(base..items = on);
      if (off.isNotEmpty) nowHidden.add((on.isEmpty ? base : Title.fromJson(base.toJson()))..items = off);
    }
    titles = nowShown;
    _hidden = nowHidden;

    final all = {for (final a in [..._hiddenAlbums, ...albums]) a.path: a}.values;
    albums = [for (final a in all) if (!aside(a.path)) a];
    _hiddenAlbums = [for (final a in all) if (aside(a.path)) a];
  }

  Future<void> setTmdbKey(String key) async {
    tmdbKey = key.trim().isEmpty ? builtInKey : key.trim();
    keyStatus = tmdbKey.isEmpty ? KeyStatus.none : KeyStatus.unchecked;
    notifyListeners();
    await _saveState();
    if (tmdbKey.isEmpty) return;
    final api = Tmdb(tmdbKey);
    try {
      await api.checkKey();
      keyStatus = KeyStatus.good;
    } on TmdbKeyRejected {
      keyStatus = KeyStatus.rejected;
    } on Exception {
      keyStatus = KeyStatus.unchecked;
    } finally {
      api.close();
    }
    notifyListeners();
    if (keyStatus == KeyStatus.good) await refresh();
  }

  void setSubtitleLanguage(String v) {
    subtitleLanguage = v;
    notifyListeners();
    _saveState();
  }

  void setDownloadPlace(String? path, String? name) {
    downloadPlace = path;
    downloadPlaceName = name;
    _saveState();
    notifyListeners();
  }

  void setSubtitleScale(double v) {
    subtitleScale = v;
    _saveState();
  }

  void setAutoPreview(bool v) {
    autoPreview = v;
    _saveState();
    notifyListeners();
  }

  void setAutoUpdate(bool v) {
    autoUpdate = v;
    _saveState();
    notifyListeners();
  }

  void setSound(SoundBoost v) {
    sound = v;
    notifyListeners();
    _saveState();
  }

  void setLightSound(bool v) {
    lightSound = v;
    notifyListeners();
    _saveState();
  }

  void setPicture(PictureQuality v) {
    picture = v;
    notifyListeners();
    _saveState();
  }

  void setMatchScreen(bool v) {
    matchScreen = v;
    notifyListeners();
    _saveState();
  }

  void setCompatible(Title t, bool on) {
    on ? compatible.add(t.id) : compatible.remove(t.id);
    notifyListeners();
    _saveState();
  }

  void toggleMyList(Title t) {
    if (!myList.remove(t.id)) myList.add(t.id);
    notifyListeners();
    _saveState();
  }

  // ---- Watching ----

  void setProgress(String path, Duration position, Duration duration, {bool notify = false}) {
    if (duration.inSeconds < 1) return;
    final left = duration - position;
    // Credits are long on films and short on episodes.
    final done = left.inSeconds < duration.inSeconds * 0.06;
    watched[path] = WatchState(
      position.inSeconds,
      duration.inSeconds,
      DateTime.now().millisecondsSinceEpoch,
      done: done,
    );
    if (notify) notifyListeners();
    _saveState();
  }

  void markWatched(VideoItem i, bool done) {
    if (done) {
      watched[i.path] = WatchState(0, 0, DateTime.now().millisecondsSinceEpoch, done: true);
    } else {
      watched.remove(i.path);
    }
    notifyListeners();
    _saveState();
  }

  /// What the Play button starts.
  VideoItem nextUp(Title t) {
    if (!t.isSeries) return t.items.first;
    final regular = t.items.where((i) => i.season != 0).toList();
    final list = regular.isEmpty ? t.items : regular;
    var last = -1, stamp = 0;
    for (var i = 0; i < list.length; i++) {
      final u = watched[list[i].path]?.updated ?? 0;
      if (u > stamp) {
        stamp = u;
        last = i;
      }
    }
    if (last < 0) return list.first;
    if (!watched[list[last].path]!.done) return list[last];
    return last + 1 < list.length ? list[last + 1] : list.first;
  }

  VideoItem? after(Title t, VideoItem i) {
    if (!i.isEpisode) return null;
    // Two files of the same episode count once.
    final rest = t.items.skip(t.items.indexOf(i) + 1);
    for (final n in rest) {
      if (n.season != i.season || n.episode != i.episode) return n;
    }
    return null;
  }

  List<Title> continueWatching() {
    final out = <(int, Title)>[];
    for (final t in titles) {
      var stamp = 0;
      for (final i in t.items) {
        final u = watched[i.path]?.updated ?? 0;
        if (u > stamp) stamp = u;
      }
      if (stamp == 0) continue;
      final next = nextUp(t);
      final w = watched[next.path];
      final more = t.isSeries && w == null && next != t.items.first;
      if (more || (w != null && w.resumable)) out.add((stamp, t));
    }
    out.sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final x in out) x.$2];
  }

  // ---- Cataloguing: see catalogue.dart ----

  Future<void> refresh() => catalogue.refresh();

  /// Called when pictures were replaced under their old names.
  VoidCallback? onArtReplaced;

  void merge(ScanResult r) {
    offline = [for (final s in enabledSources) if (r.failedDirs.any((d) => p.equals(d, s.path))) s.path];
    bool unreachable(String f) => r.failedDirs.any((d) => p.isWithin(d, f) || p.equals(d, f));
    bool wanted(String f) => enabledSources.any((s) => p.isWithin(s.path, f) || p.equals(s.path, f));

    // Details of a film already known from a folder that is off serve too.
    final old = {for (final t in _hidden) t.id: t, for (final t in titles) t.id: t};
    final fresh = {for (final t in r.titles) t.id: t};
    // A sleeping server must not empty the library.
    for (final t in titles) {
      final keep = t.items.where((i) => unreachable(i.path) && wanted(i.path)).toList();
      if (keep.isEmpty) continue;
      final f = fresh[t.id];
      if (f == null) {
        t.items = keep;
        fresh[t.id] = t;
      } else {
        final have = {for (final i in f.items) i.path};
        f.items = [...f.items, ...keep.where((i) => !have.contains(i.path))]
          ..sort((a, b) => ((a.season ?? 0) * 1000 + (a.episode ?? 0)).compareTo((b.season ?? 0) * 1000 + (b.episode ?? 0)));
      }
    }
    for (final t in fresh.values) {
      final o = old[t.id];
      if (o != null && !identical(o, t)) t.copyDetailsFrom(o);
    }
    titles = fresh.values.where((t) => t.items.isNotEmpty).toList();
    final have = {for (final a in r.albums) a.path};
    albums = [
      ...r.albums,
      ...albums.where((a) => !have.contains(a.path) && unreachable(a.path) && wanted(a.path)),
    ];
    // A folder may have been turned off while this scan ran.
    _arrange();
    notifyListeners();
  }

  final _sharp = <String, Future<File?>>{};

  /// Full-resolution backdrop, fetched the first time a title fills the screen.
  Future<File?> sharpBackdrop(Title t) => _sharp[t.id] ??= () async {
    if (t.backdropRemote == null) return null;
    final f = art('${artName(t.id, 'full')}.img');
    if (await f.exists()) return f;
    try {
      final bytes = await catalogue.fullBackdrop(t);
      if (bytes == null) return null;
      return art(await keepArt(t, 'full', bytes));
    } on Exception {
      _sharp.remove(t.id)?.ignore();
      return null;
    }
  }();

  var _parts = 0;
  Future<String> keepArt(Title t, String kind, List<int> bytes) async {
    final name = '${artName(t.id, kind)}.img';
    final tmp = File('${art(name).path}.${_parts++}.tmp');
    await tmp.writeAsBytes(bytes);
    await tmp.rename(art(name).path);
    return name;
  }

  Timer? _notify;

  /// Tells the interface, at most a few times a second.
  void touchSoon() => _notify ??= Timer(const Duration(milliseconds: 400), () {
    _notify = null;
    notifyListeners();
  });
  void touch() => notifyListeners();

  Future<void> setTint(Title t) async {
    final name = t.backdrop ?? t.poster;
    if (name == null) return;
    try {
      t.tint = await dominantColor(await art(name).readAsBytes());
    } on Object catch (e) {
      debugPrint('Colour for ${t.name}: $e');
    }
  }
}

Future<String> _encode(Map<String, dynamic> data) => Isolate.run(() => jsonEncode(data));

/// Average colour weighted towards vivid pixels, as 0xAARRGGBB.
Future<int> dominantColor(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes, targetWidth: 32, targetHeight: 18);
  final image = (await codec.getNextFrame()).image;
  final data = (await image.toByteData())!;
  image.dispose();
  codec.dispose();
  double r = 0, g = 0, b = 0, w = 0;
  for (var i = 0; i < data.lengthInBytes; i += 4) {
    final x = data.getUint8(i), y = data.getUint8(i + 1), z = data.getUint8(i + 2);
    final hi = [x, y, z].reduce((a, b) => a > b ? a : b), lo = [x, y, z].reduce((a, b) => a < b ? a : b);
    final weight = hi == 0 ? 0.0 : ((hi - lo) / hi) * (hi / 255) + 0.02;
    r += x * weight;
    g += y * weight;
    b += z * weight;
    w += weight;
  }
  if (w == 0) return 0xFF20242C;
  return 0xFF000000 | (r ~/ w) << 16 | (g ~/ w) << 8 | (b ~/ w);
}
