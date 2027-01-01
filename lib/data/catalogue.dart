import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../net/files.dart';
import '../net/smb_login.dart';
import 'library.dart';
import 'models.dart';
import 'nfo.dart';
import 'scanner.dart';
import 'shared_store.dart';
import 'thumbnails.dart';
import 'tmdb.dart';

enum Stage { idle, folders, details, sharing, pictures }

class _Stopped implements Exception {}

/// Builds the library: lists the folders, collects artwork and details, and
/// leaves the results on the source for the other devices.
///
/// Each title is finished and kept on its own, so pausing, stopping or closing
/// the app never costs more than the title being worked on.
class Catalogue {
  Catalogue(this.lib);
  final Library lib;

  Stage stage = Stage.idle;
  bool get running => _run != null;

  /// What the viewer asked for. [stopped] lasts until they start it again.
  bool paused = false, stopped = false;

  int files = 0, folders = 0;

  /// Progress of the current stage, in titles.
  int total = 0, done = 0;

  /// Names being worked on, oldest first.
  final working = <String>{};

  /// Titles that went wrong this time, with the reason.
  final failed = <Title, String>{};

  /// Why the work ended early; null when it did not.
  String? problem;
  DateTime? finished;

  final _stores = <String, SharedStore>{};
  Sharing sharingOf(MediaSource s) => _stores[s.path]?.state ?? Sharing.unknown;

  /// Titles that still need artwork or details.
  int get waiting => lib.titles.where((t) => !t.looked).length;

  /// Titles TMDB does not know and that have no artwork of their own.
  List<Title> get unmatched => lib.titles.where((t) => t.looked && t.tmdbId == null && t.poster == null).toList();

  Future<void>? _run;
  bool _again = false, _stop = false;
  Completer<void>? _resume;
  ScanControl? _scan;
  Tmdb? _api;
  Timer? _retry;
  int _retries = 0;
  final _sinceSave = Stopwatch();

  /// Checks the folders and finishes whatever is missing.
  Future<void> refresh() {
    _retry?.cancel();
    if (lib.enabledSources.isEmpty) return Future.value();
    if (_run case final run?) {
      // Folders are looked at again as soon as the titles in hand are done.
      _again = true;
      resume();
      return run;
    }
    stopped = paused = _stop = false;
    return _run = _work().whenComplete(() {
      _run = null;
      lib.touch();
    });
  }

  void pause() {
    if (!running || paused) return;
    paused = true;
    _resume = Completer();
    _scan?.send(ScanCommand.pause);
    lib.touch();
  }

  void resume() {
    if (!paused) return;
    paused = false;
    _resume?.complete();
    _scan?.send(ScanCommand.resume);
    lib.touch();
  }

  Future<void> stop() async {
    _retry?.cancel();
    final run = _run;
    if (run == null) return;
    _stop = stopped = true;
    if (paused) resume();
    _scan?.send(ScanCommand.stop);
    _api?.close();
    lib.touch();
    await run;
  }

  /// Collects everything again. What is on screen stays until its replacement arrives.
  Future<void> restart() async {
    await stop();
    for (final t in lib.titles) {
      t
        ..redo = true
        ..looked = false;
    }
    await lib.saveLibrary();
    await refresh();
    lib.onArtReplaced?.call();
  }

  /// After the app was in the background, where phones cut its connections.
  void wake() {
    if (running || stopped || lib.enabledSources.isEmpty) return;
    final old = finished == null || DateTime.now().difference(finished!) > const Duration(minutes: 30);
    if (old || failed.isNotEmpty || problem != null) refresh();
  }

  Future<void> _work() async {
    _sinceSave
      ..reset()
      ..start();
    try {
      do {
        _again = false;
        problem = null;
        failed.clear();
        await _listFolders();
        await _collect();
        if (!_again) await _share();
        if (!_again) await _pictures();
      } while (_again);
      if (failed.isEmpty) _retries = 0;
    } on _Stopped {
      debugPrint('Cataloguing stopped');
    } on Object catch (e, st) {
      problem = 'Something went wrong: $e';
      debugPrint('Cataloguing: $e\n$st');
    } finally {
      stage = Stage.idle;
      working.clear();
      _api?.close();
      _api = null;
      _scan = null;
      finished = DateTime.now();
      await lib.saveLibrary();
    }
    // Short network trouble sorts itself out: 1, 2, 4 ... minutes apart.
    if (!_stop && failed.isNotEmpty && _retries < 6) {
      _retry = Timer(Duration(minutes: 1 << _retries++), refresh);
    }
  }

  /// Every worker passes here between steps; this is where pause and stop take hold.
  Future<void> _gate() async {
    while (paused && !_stop) {
      await _resume!.future;
    }
    if (_stop) throw _Stopped();
  }

  void _begin(Stage s, int titles) {
    stage = s;
    total = titles;
    done = 0;
    working.clear();
    lib.touch();
  }

  /// Runs [work] on [parallel] items at a time and waits for all of them, also after an error.
  Future<void> _each<T>(Iterable<T> list, int parallel, Future<void> Function(T) work) async {
    final it = list.iterator;
    var over = false;
    await Future.wait([
      for (var n = 0; n < parallel; n++)
        () async {
          try {
            while (!over && it.moveNext()) {
              final item = it.current;
              await _gate();
              await work(item);
            }
          } on Object {
            over = true;
            rethrow;
          }
        }(),
    ]);
  }

  // ---- Pictures from the videos ----

  /// Takes a frame for everything that has no artwork: a title's poster and
  /// background come from its first video, an episode's picture from its own.
  Future<void> _pictures() async {
    final maker = thumbnails;
    if (maker == null) return;
    maker.retry();
    bool lacks(String? name) => name == null || !lib.art(name).existsSync();
    final wanted = <String, String>{};
    for (final t in lib.titles.toList()..sort((a, b) => b.added.compareTo(a.added))) {
      if (t.items.isEmpty) continue;
      final bare = lacks(t.poster);
      for (final i in [
        if (bare || lacks(t.backdrop)) t.items.first,
        ...t.items.where((i) => (i.isEpisode || bare) && lacks(i.still)),
      ]) {
        final away = lib.offline.any((o) => p.isWithin(o, i.path)) && lib.downloads.local(i.path) == null;
        if (!away && !maker.fileFor(i.path).existsSync()) wanted[i.path] = t.name;
      }
    }
    if (wanted.isEmpty) return;
    _begin(Stage.pictures, wanted.length);
    for (final MapEntry(key: path, value: name) in wanted.entries) {
      await _gate();
      if (_again) return;
      working.add(name);
      lib.touchSoon();
      await maker.of(path);
      working.remove(name);
      done++;
      lib.touchSoon();
    }
  }

  // ---- Folders ----

  Future<void> _listFolders() async {
    files = folders = 0;
    _begin(Stage.folders, 0);
    await SmbLogin.connectSaved([for (final s in lib.enabledSources) s.path]);
    await _gate();
    final scan = _scan = ScanControl();
    final r = await scanSources(
      lib.enabledSources,
      (f, d) {
        files = f;
        folders = d;
        lib.touchSoon();
      },
      prepare: lib.prepareIsolate,
      control: scan,
    );
    _scan = null;
    if (r == null) throw _Stopped();
    lib.merge(r);

    // Only files never seen before are asked for their date and size.
    bool offline(String f) => lib.offline.any((o) => p.isWithin(o, f));
    final fresh = [
      for (final t in lib.titles) ...t.items.where((i) => (i.added == 0 || i.size == null) && !offline(i.path)),
    ];
    await _each(fresh, 16, (i) async {
      try {
        final f = await factsOf(i.path).timeout(const Duration(seconds: 30));
        if (i.added == 0) i.added = f.modified.millisecondsSinceEpoch;
        i.size = f.size;
      } on Exception {
        if (i.added == 0) i.added = 1;
      }
    });
    await lib.saveLibrary();

    final wanted = {for (final s in lib.enabledSources) if (s.kind != SourceKind.photos && !lib.offline.contains(s.path)) s.path};
    _stores.removeWhere((k, _) => !wanted.contains(k));
    await _each(wanted, 4, (path) => (_stores[path] ??= SharedStore(path)).open());
  }

  // ---- Artwork and details ----

  Future<void> _collect() async {
    // Newest first: that is what the home screen shows.
    bool unsorted(Title t) => !t.isSeries && t.tmdbId != null && t.collections == null && lib.tmdbKey.isNotEmpty;
    final todo = lib.titles.where((t) => !t.looked || t.redo || (t.poster == null && t.extras.poster != null) || unsorted(t)).toList()
      ..sort((a, b) => b.added.compareTo(a.added));
    if (todo.isEmpty) return;
    _begin(Stage.details, todo.length);
    final useTmdb = lib.tmdbKey.isNotEmpty && lib.keyStatus != KeyStatus.rejected;
    _api = useTmdb ? Tmdb(lib.tmdbKey) : null;
    var inARow = 0;
    await _each(todo, 5, (t) async {
      // Someone added a folder: list it first, then come back to the rest.
      if (_again || problem != null) return;
      working.add(t.name);
      final shown = t.name;
      lib.touchSoon();
      try {
        await _title(t);
        inARow = 0;
      } on _Stopped {
        rethrow;
      } on TmdbKeyRejected {
        lib.keyStatus = KeyStatus.rejected;
        problem = 'TMDB does not accept your key.';
      } on Object catch (e, st) {
        if (_stop) throw _Stopped();
        debugPrint('Details for ${t.name}: $e${e is Error ? '\n$st' : ''}');
        failed[t] = switch (e) {
          SocketException() || TimeoutException() => 'TMDB did not answer',
          FileSystemException() => 'The server did not answer',
          // A mistake in Kodix. It must cost this one title and never the rest.
          Error() => 'Kodix could not handle this title ($e)',
          _ => 'TMDB had a problem',
        };
        // No point in letting a thousand titles wait for a dead line.
        if (e is! Error && ++inARow >= 10) problem = 'The connection to TMDB is not working. Kodix tries again by itself.';
      } finally {
        working.remove(shown);
      }
      done++;
      lib.touchSoon();
      if (_sinceSave.elapsed > const Duration(seconds: 15)) {
        _sinceSave.reset();
        await lib.saveLibrary();
      }
    });
    _api?.close();
    _api = null;
    await lib.saveLibrary();
  }

  Future<void> _title(Title t) async {
    // Complete but for its collections: one small question, and nothing else changes.
    if (t.looked && !t.redo && !t.isSeries && t.collections == null && (t.poster != null || t.extras.poster == null)) {
      if ((_api, t.tmdbId) case (final api?, final id?)) {
        t.collections = await api.collections(id);
        t.unsaved = true;
      }
      return;
    }
    // Pictures in here are right already and need no replacement.
    final have = {
      if (!t.redo) ...{
        if (t.poster != null) 'poster',
        if (t.backdrop != null) 'backdrop',
        if (t.logo != null) 'logo',
      },
    };
    var name = t.fileName, year = t.fileYear;
    var id = t.redo ? null : t.tmdbId;
    if (!t.extras.isEmpty && !have.contains('poster')) {
      final before = t.tmdbId;
      t.tmdbId = null;
      final nfo = await _besideTheVideo(t, have);
      if (nfo) (name, year) = (t.name, t.year);
      id = t.tmdbId ?? id;
      t.tmdbId ??= before;
      lib.touchSoon();
    }
    await _gate();

    // Starting over means asking TMDB again, unless there is no key to do so.
    if (!t.redo || _api == null) {
      for (final s in _storesOf(t)) {
        if (await _fromStore(t, s, have)) return _finish(t);
      }
    }
    await _gate();

    final api = _api;
    if (api == null) {
      t.redo = false;
      return;
    }
    final found = await api.fill(t, name: name, year: year, id: id);
    if (found != null) {
      Future<String?> get(String? remote, String kind, String size, String? old) async {
        if (remote == null || have.contains(kind)) return old;
        await _gate();
        final bytes = await api.image(remote, size);
        return bytes == null ? old : lib.keepArt(t, kind, bytes);
      }

      final backdropIsOurs = have.contains('backdrop') && t.backdropRemote == null;
      t.poster = await get(found.poster, 'poster', 'w500', t.poster);
      t.backdrop = await get(found.backdrop, 'backdrop', 'w1280', t.backdrop);
      if (!backdropIsOurs) t.backdropRemote = found.backdrop;
      t.logo = await get(found.logo, 'logo', 'w500', t.logo);
      await lib.setTint(t);
      lib.touchSoon();
      // Two files of one episode share one picture.
      final byEpisode = <String, List<VideoItem>>{};
      for (final i in found.stills.keys) {
        (byEpisode[stillKind(i)] ??= []).add(i);
      }
      await _each(byEpisode.entries, 3, (e) async {
        final same = e.value;
        if (!t.redo && same.every((i) => i.still != null)) return;
        final old = same.map((i) => i.still).nonNulls.firstOrNull;
        final still = old != null && !t.redo ? old : await get(found.stills[same.first], e.key, 'w300', old);
        for (final i in same) {
          i.still = still;
        }
      });
    }
    lib.keyStatus = KeyStatus.good;
    t.unsaved = true;
    if (t.redo) t.replaced = true;
    _finish(t);
  }

  void _finish(Title t) => t
    ..looked = true
    ..redo = false;

  Iterable<SharedStore> _storesOf(Title t) => _stores.values.where((s) => s.covers(t));

  /// Copies artwork and NFO details that sit next to the videos. True when there was an NFO file.
  Future<bool> _besideTheVideo(Title t, Set<String> have) async {
    final x = t.extras;
    Future<Uint8List> read(String f) => readWhole(f).timeout(const Duration(seconds: 60));
    try {
      if (x.nfo != null) applyNfo(t, utf8.decode(await read(x.nfo!), allowMalformed: true));
      for (final (kind, file) in [('poster', x.poster), ('backdrop', x.fanart), ('logo', x.logo)]) {
        if (file == null || have.contains(kind)) continue;
        _setArt(t, kind, await lib.keepArt(t, kind, await read(file)));
        have.add(kind);
        if (kind == 'backdrop') t.backdropRemote = null;
      }
      await lib.setTint(t);
    } on FileSystemException catch (e) {
      debugPrint('Local details for ${t.name}: $e');
    } on TimeoutException {
      debugPrint('Local details for ${t.name}: no answer');
    }
    return x.nfo != null;
  }

  static void _setArt(Title t, String kind, String name) {
    switch (kind) {
      case 'poster':
        t.poster = name;
      case 'backdrop':
        t.backdrop = name;
      case 'logo':
        t.logo = name;
      default:
        for (final i in t.items) {
          if (i.isEpisode && stillKind(i) == kind) i.still = name;
        }
    }
  }

  /// Takes what another device left on the source. True when nothing is missing after that.
  Future<bool> _fromStore(Title t, SharedStore s, Set<String> have) async {
    final r = await s.details(artKey(t.id));
    if (r == null) return false;
    // A missing match is worth another look when matching has improved since.
    if (r['tmdb'] == null && (r['matcher'] as int? ?? 0) < matcherVersion && _api != null) return false;
    final ({Set<String> art, bool complete}) got;
    try {
      got = applyRecord(t, r);
    } on Object catch (e) {
      debugPrint('Shared details for ${t.name}: $e');
      return false;
    }
    var all = got.complete;
    final stills = {for (final i in t.items) if (i.still != null && !t.redo) stillKind(i)};
    await _each(got.art.where((k) => !have.contains(k) && !stills.contains(k)), 4, (kind) async {
      final bytes = await s.art(artName(t.id, kind));
      if (bytes == null) {
        all = false;
      } else {
        _setArt(t, kind, await lib.keepArt(t, kind, bytes));
        have.add(kind);
      }
    });
    lib.touchSoon();
    return all;
  }

  // ---- Leaving the results on the source ----

  Future<void> _share() async {
    final jobs = <(SharedStore, Title)>[];
    final art = <SharedStore, Set<String>>{};
    for (final s in _stores.values.where((s) => s.state == Sharing.on)) {
      try {
        final there = await s.list('titles');
        art[s] = await s.list('art');
        jobs.addAll([
          for (final t in lib.titles)
            if (t.looked && s.covers(t) && (t.unsaved || !there.contains(artKey(t.id)))) (s, t),
        ]);
      } on FileSystemException catch (e) {
        s.failed(e);
      } on TimeoutException {
        s.state = Sharing.unreachable;
      }
    }
    if (jobs.isEmpty) return;
    _begin(Stage.sharing, jobs.length);
    final missed = <Title>{};
    await _each(jobs, 3, (job) async {
      final (s, t) = job;
      if (_again || s.state != Sharing.on) {
        missed.add(t);
        return;
      }
      working.add(t.name);
      lib.touchSoon();
      try {
        final kinds = {
          if (t.poster != null) 'poster': t.poster!,
          if (t.backdrop != null) 'backdrop': t.backdrop!,
          if (t.logo != null) 'logo': t.logo!,
          for (final i in t.items)
            if (i.still != null) stillKind(i): i.still!,
        };
        for (final MapEntry(key: kind, value: file) in kinds.entries) {
          final name = artName(t.id, kind);
          if (art[s]!.contains(name) && !t.replaced) continue;
          await _gate();
          final picture = lib.art(file);
          // Missing here says nothing about the server.
          if (!await picture.exists()) continue;
          await s.putArt(name, await picture.readAsBytes());
        }
        // Last, so that whoever finds it also finds the pictures.
        await s.putDetails(artKey(t.id), recordOf(t));
      } on FileSystemException catch (e) {
        missed.add(t);
        s.failed(e);
      } on TimeoutException {
        missed.add(t);
        s.state = Sharing.unreachable;
      } on _Stopped {
        rethrow;
      } on Object catch (e, st) {
        missed.add(t);
        debugPrint('Sharing ${t.name}: $e\n$st');
      } finally {
        working.remove(t.name);
      }
      done++;
      lib.touchSoon();
    });
    for (final (_, t) in jobs) {
      if (!missed.contains(t)) t.unsaved = t.replaced = false;
    }
  }

  /// The full-size backdrop, from the source or else from TMDB.
  Future<Uint8List?> fullBackdrop(Title t) async {
    final name = artName(t.id, 'full');
    final stores = _storesOf(t).toList();
    for (final s in stores) {
      if (await s.art(name) case final bytes?) return bytes;
    }
    if (lib.tmdbKey.isEmpty) return null;
    final api = Tmdb(lib.tmdbKey);
    try {
      final bytes = await api.image(t.backdropRemote!, 'original');
      if (bytes == null) return null;
      for (final s in stores.where((s) => s.state == Sharing.on)) {
        s.putArt(name, bytes).ignore();
      }
      return bytes;
    } finally {
      api.close();
    }
  }
}

String stillKind(VideoItem i) => 'S${i.season}E${i.episode}';

/// Name of a picture, the same on every device.
String artName(String titleId, String kind) => '${artKey(titleId)}_$kind';

/// Stable, file-name-safe key (FNV-1a, 64 bit).
String artKey(String id) {
  var h = 0xcbf29ce484222325;
  for (final b in utf8.encode(id)) {
    h = (h ^ b) * 0x100000001b3;
  }
  return h.toRadixString(16).replaceFirst('-', 'n');
}
