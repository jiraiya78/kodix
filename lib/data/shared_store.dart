import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../net/files.dart';
import 'models.dart';

enum Sharing { unknown, on, readOnly, unreachable }

/// Raised when matching gets better, so that titles without a match get another try.
const matcherVersion = 3;

/// Artwork and details kept in a .kodix folder on the source itself, so one
/// device downloads them and every other device copies them from there.
///
/// Every title has its own file. Two devices can work at once without
/// overwriting each other's results.
class SharedStore {
  SharedStore(this.source);
  final String source;
  Sharing state = Sharing.unknown;

  static const _limit = Duration(seconds: 60);
  static const _about =
      'Kodix keeps artwork and descriptions here, so that every device in the house can use them.\r\n'
      'It is safe to delete this folder. Kodix makes it again when needed.\r\n';

  String _path(String folder, [String? file]) => file == null
      ? p.join(source, storeFolder, folder)
      : p.join(source, storeFolder, folder, file);

  bool covers(Title t) => t.items.any((i) => p.isWithin(source, i.path));

  /// Finds out whether this device may write here.
  Future<void> open() async {
    try {
      await makeFolder(p.join(source, storeFolder)).timeout(_limit);
      await makeFolder(_path('titles')).timeout(_limit);
      await makeFolder(_path('art')).timeout(_limit);
      await writeWhole(p.join(source, storeFolder, 'about.txt'), utf8.encode(_about)).timeout(_limit);
      state = Sharing.on;
    } on FileSystemException catch (e) {
      failed(e);
    } on TimeoutException {
      state = Sharing.unreachable;
    }
  }

  void failed(FileSystemException e) {
    debugPrint('Shared folder on $source: $e');
    // 5: access denied, 13 and 30: the same on Android, 19: write protected.
    state = const {5, 13, 19, 30, 1314}.contains(e.osError?.errorCode) ? Sharing.readOnly : Sharing.unreachable;
  }

  /// Names without extension of what is already there.
  Future<Set<String>> list(String folder) async => {
    for (final f in (await listFolder(_path(folder)).timeout(_limit)).files)
      if (!f.endsWith('.tmp')) p.basenameWithoutExtension(f),
  };

  Future<Map<String, dynamic>?> details(String key) async {
    final bytes = await _read(_path('titles', '$key.json'));
    if (bytes == null) return null;
    try {
      return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } on Object catch (e) {
      debugPrint('Shared details $key: $e');
      return null;
    }
  }

  Future<Uint8List?> art(String name) => _read(_path('art', '$name.art'));

  Future<Uint8List?> _read(String path) async {
    if (state == Sharing.unreachable) return null;
    try {
      return await readWhole(path).timeout(_limit);
    } on FileSystemException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  Future<void> putDetails(String key, Map<String, dynamic> record) =>
      writeWhole(_path('titles', '$key.json'), utf8.encode(jsonEncode(record))).timeout(_limit);

  Future<void> putArt(String name, Uint8List bytes) => writeWhole(_path('art', '$name.art'), bytes).timeout(_limit);
}

String _episodeKey(VideoItem i) => 'S${i.season}E${i.episode}';

/// What other devices need to know about a title. No paths: they differ per device.
Map<String, dynamic> recordOf(Title t) => {
  'matcher': matcherVersion,
  'id': t.id,
  'name': t.name,
  'year': t.year,
  'overview': t.overview,
  'tagline': t.tagline,
  'cert': t.certification,
  'genres': t.genres,
  'cast': t.cast,
  'sets': t.collections,
  'rating': t.rating,
  'runtime': t.runtime,
  'tmdb': t.tmdbId,
  'backdropRemote': t.backdropRemote,
  'tint': t.tint,
  'art': [if (t.poster != null) 'poster', if (t.backdrop != null) 'backdrop', if (t.logo != null) 'logo'],
  'episodes': {
    for (final i in t.items)
      if (i.isEpisode) _episodeKey(i): {'n': i.name, 'o': i.overview, 'r': i.runtime, 'still': i.still != null},
  },
};

/// Fills [t] from a record. [art] lists which pictures the record has, by kind.
/// [complete] is false when it misses an episode that is here.
({Set<String> art, bool complete}) applyRecord(Title t, Map<String, dynamic> r) {
  // Everything is read before anything is changed: a damaged file must not leave a half-filled title.
  final name = r['name'] as String, year = r['year'] as int?;
  final overview = r['overview'] as String?, tagline = r['tagline'] as String?, cert = r['cert'] as String?;
  final genres = (r['genres'] as List).cast<String>().toList(), cast = (r['cast'] as List).cast<String>().toList();
  final rating = (r['rating'] as num?)?.toDouble(), runtime = r['runtime'] as int?;
  final tmdb = r['tmdb'] as int?, remote = r['backdropRemote'] as String?, tint = r['tint'] as int?;
  final art = {...(r['art'] as List).cast<String>()};
  final sets = (r['sets'] as List?)?.cast<String>().toList();
  final known = {
    for (final MapEntry(:key, :value) in (r['episodes'] as Map<String, dynamic>).entries)
      key: (
        name: (value as Map)['n'] as String?,
        overview: value['o'] as String?,
        runtime: value['r'] as int?,
        still: value['still'] as bool? ?? false,
      ),
  };
  t
    ..name = name
    ..year = year ?? t.year
    ..overview = overview ?? t.overview
    ..tagline = tagline ?? t.tagline
    ..certification = cert ?? t.certification
    ..genres = genres.isEmpty ? t.genres : genres
    ..cast = cast.isEmpty ? t.cast : cast
    ..collections = sets ?? t.collections
    ..rating = rating ?? t.rating
    ..runtime = runtime ?? t.runtime
    ..tmdbId = tmdb ?? t.tmdbId
    ..backdropRemote = remote ?? t.backdropRemote
    ..tint = tint ?? t.tint;
  var complete = true;
  for (final i in t.items.where((i) => i.isEpisode)) {
    final e = known[_episodeKey(i)];
    if (e == null) {
      complete = false;
      continue;
    }
    i
      ..name = e.name ?? i.name
      ..overview = e.overview ?? i.overview
      ..runtime = e.runtime ?? i.runtime;
    if (e.still) art.add(_episodeKey(i));
  }
  return (art: art, complete: complete);
}
