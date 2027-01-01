import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'models.dart';
import 'name_parser.dart';

class TmdbKeyRejected implements Exception {}

typedef TmdbArt = ({String? poster, String? backdrop, String? logo, Map<VideoItem, String> stills});

const _wait = Duration(seconds: 20);

/// Looks titles up on themoviedb.org. Only names, years and TMDB ids are sent.
class Tmdb {
  Tmdb(this._key);
  final String _key;
  final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..maxConnectionsPerHost = 8;

  /// Tests point this at a server of their own.
  static Uri Function(Uri) route = (u) => u;

  void close() => _http.close(force: true);

  Future<Map<String, dynamic>> _get(String path, [Map<String, String> query = const {}]) async {
    // Long keys are v4 bearer tokens, short ones are v3 API keys.
    final bearer = _key.length > 40;
    final uri = Uri.https('api.themoviedb.org', '/3$path', {...query, if (!bearer) 'api_key': _key});
    for (var attempt = 0; ; attempt++) {
      final req = await _http.getUrl(route(uri)).timeout(_wait);
      if (bearer) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_key');
      final res = await req.close().timeout(_wait);
      // A connection can also go silent halfway through an answer.
      final body = await utf8.decodeStream(res.timeout(_wait));
      if (res.statusCode == 200) return jsonDecode(body) as Map<String, dynamic>;
      if (res.statusCode == 401) throw TmdbKeyRejected();
      if (res.statusCode == 404) return const {};
      if (attempt == 3) throw HttpException('TMDB answered ${res.statusCode}');
      final wait = int.tryParse(res.headers.value('retry-after') ?? '') ?? (1 << attempt);
      await Future<void>.delayed(Duration(seconds: wait.clamp(1, 10)));
    }
  }

  Future<void> checkKey() => _get('/configuration');

  Future<Uint8List?> image(String path, String size) async {
    final req = await _http.getUrl(route(Uri.https('image.tmdb.org', '/t/p/$size$path'))).timeout(_wait);
    final res = await req.close().timeout(_wait);
    if (res.statusCode != 200) {
      await res.drain<void>().timeout(_wait);
      if (res.statusCode == 404) return null;
      throw HttpException('TMDB pictures answered ${res.statusCode}');
    }
    final out = BytesBuilder(copy: false);
    await res.timeout(_wait).forEach(out.add);
    return out.takeBytes();
  }

  Future<int?> _search(String name, int? wantYear, {required bool series, bool exact = false}) async {
    final kind = series ? 'tv' : 'movie';
    Future<List<Map<String, dynamic>>> find(int? year) async {
      final r = await _get('/search/$kind', {
        'query': name,
        if (year != null) (series ? 'first_air_date_year' : 'year'): '$year',
      });
      return (r['results'] as List? ?? const []).cast<Map<String, dynamic>>();
    }

    var results = await find(wantYear);
    if (results.isEmpty && wantYear != null) results = await find(null);
    if (results.isEmpty) return null;
    final want = normalizeTitle(name);
    bool same(Map<String, dynamic> r) =>
        [r['title'], r['name'], r['original_title'], r['original_name']].whereType<String>().map(normalizeTitle).contains(want);
    if (exact) return results.where(same).firstOrNull?['id'] as int?;
    int score(Map<String, dynamic> r) {
      final date = (r['release_date'] ?? r['first_air_date']) as String? ?? '';
      final year = int.tryParse(date.split('-').first);
      return (same(r) ? 4 : 0) +
          (wantYear != null && year != null && (year - wantYear).abs() <= 1 ? 3 : 0) +
          (r['backdrop_path'] != null ? 1 : 0);
    }

    // Results arrive by popularity, so ties keep the earlier one.
    var best = results.first;
    for (final r in results.skip(1).take(9)) {
      if (score(r) > score(best)) best = r;
    }
    return best['id'] as int;
  }

  /// Asks only for what a movie belongs to, for one catalogued before that was kept.
  /// Trailers, teasers and the like, as TMDB lists them.
  Future<List<dynamic>> videos(int id, {required bool series}) async =>
      (await _get('/${series ? 'tv' : 'movie'}/$id/videos'))['results'] as List? ?? const [];

  Future<List<String>> collections(int id) async => _collections(await _get('/movie/$id', {'append_to_response': 'keywords'}));

  /// Finds "One Piece - 300" in a show that TMDB splits into seasons.
  Future<Map<dynamic, dynamic>?> _running(int id, Map<String, dynamic> show, int number, Map<int, List<Map<dynamic, dynamic>>> known) async {
    // Episode 0 is a prologue or special; it has no place in a running count.
    if (number < 1) return null;
    var before = 0;
    for (final s in (show['seasons'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      final season = s['season_number'] as int? ?? 0, count = s['episode_count'] as int? ?? 0;
      if (season == 0) continue;
      if (number <= before + count) {
        final all = known[season] ??= ((await _get('/tv/$id/season/$season'))['episodes'] as List? ?? const []).cast<Map<dynamic, dynamic>>();
        // Some seasons keep the running number, others start again at 1.
        return all.where((e) => e['episode_number'] == number).firstOrNull ?? all.elementAtOrNull(number - before - 1);
      }
      before += count;
    }
    return null;
  }

  /// Returns the remote artwork paths, or null when TMDB does not know the title.
  /// [name] and [year] are what to search for when no [id] is known yet.
  Future<TmdbArt?> fill(Title t, {required String name, int? year, int? id}) async {
    id ??= await _search(name, year, series: t.isSeries);
    if (t.altName case final alt? when id == null) id = await _search(alt, null, series: t.isSeries);
    // "01 Star Wars Episode I - George Lucas (1999)": the year keeps the shorter name honest.
    if (id == null && !t.isSeries && year != null) {
      final short = name
          .replaceFirst(RegExp(r'^\d{1,2}[ .]+(?=\D)'), '')
          .replaceFirst(RegExp(r'\s*[\[(].*$'), '')
          .split(' - ')
          .first
          .trim();
      if (short.length > 2 && short != name) id = await _search(short, year, series: false);
    }
    // "Heroes - Big Bang Mission" is often listed only as "Heroes". Its artwork
    // and description fit; its name and episode list do not.
    final part = id == null && t.isSeries && name.contains(' - ');
    if (part) id = await _search(name.split(' - ').first.trim(), null, series: true, exact: true);
    if (id == null) return null;
    final d = await _get('/${t.isSeries ? 'tv' : 'movie'}/$id', {
      'append_to_response': 'credits,images,${t.isSeries ? 'content_ratings' : 'release_dates,keywords'}',
      'include_image_language': 'en,null',
    });
    if (d.isEmpty) return null;
    String? str(String k) => (d[k] as String?)?.trim().isEmpty ?? true ? null : (d[k] as String).trim();

    if (!part) {
      t
        ..tmdbId = id
        ..name = str('title') ?? str('name') ?? t.name
        ..year = int.tryParse((str('release_date') ?? str('first_air_date') ?? '').split('-').first) ?? t.year;
    }
    t
      ..overview = str('overview') ?? t.overview
      ..tagline = str('tagline') ?? t.tagline
      ..runtime = _positive(d['runtime']) ?? t.runtime
      ..rating = ((d['vote_count'] as int? ?? 0) > 0 ? (d['vote_average'] as num?)?.toDouble() : null) ?? t.rating
      ..genres = [for (final g in d['genres'] as List? ?? const []) (g as Map)['name'] as String]
      ..cast = [for (final c in ((d['credits'] as Map?)?['cast'] as List? ?? const []).take(8)) (c as Map)['name'] as String]
      ..certification = _certification(d) ?? t.certification;
    if (!t.isSeries) t.collections = _collections(d);

    final stills = <VideoItem, String>{};
    if (t.isSeries && !part) {
      Map<int, Map<dynamic, dynamic>>? first;
      final known = <int, List<Map<dynamic, dynamic>>>{};
      for (final s in t.seasons) {
        final season = await _get('/tv/$id/season/$s');
        final eps = {for (final e in season['episodes'] as List? ?? const []) (e as Map)['episode_number'] as int: e};
        final here = t.items.where((i) => i.season == s).toList();
        final numberOf = s == 0 ? null : seasonNumbers(here, eps.keys);
        for (final i in here) {
          // Two episodes in one file: TMDB has no single entry for it.
          if (doubleEpisodeName.hasMatch(i.name ?? '')) continue;
          final number = numberOf == null ? i.episode : numberOf(i.episode!);
          if (number == null) continue;
          var e = eps[number];
          if (e == null && s > 1) {
            // Some shows count straight through; TMDB may hold them as one season.
            first ??= {
              for (final x in (await _get('/tv/$id/season/1'))['episodes'] as List? ?? const [])
                (x as Map)['episode_number'] as int: x,
            };
            e = first[number];
          }
          if (e == null && s == 1) e = await _running(id, d, number, known);
          if (e == null) continue;
          i
            ..name = (e['name'] as String?) ?? i.name
            ..overview = (e['overview'] as String?) ?? i.overview
            ..runtime = _positive(e['runtime']) ?? i.runtime;
          if (e['still_path'] != null) stills[i] = e['still_path'] as String;
        }
      }
    }
    final logos = ((d['images'] as Map?)?['logos'] as List? ?? const [])
        .cast<Map<String, dynamic>>()
        .where((l) => l['iso_639_1'] == 'en' && !(l['file_path'] as String).endsWith('.svg'));
    return (
      poster: d['poster_path'] as String?,
      backdrop: d['backdrop_path'] as String?,
      logo: logos.isEmpty ? null : logos.first['file_path'] as String,
      stills: stills,
    );
  }
}

/// Fansubs often count a double episode in a season's numbers, where TMDB lists
/// it among the specials: files 1-10, then 13-22, for a season of 20. Gives the
/// TMDB number for a file's number, or null for one that is not in the season.
int? Function(int)? seasonNumbers(List<VideoItem> items, Iterable<int> there) {
  if (there.isEmpty) return null;
  final single = {for (final i in items) if (!doubleEpisodeName.hasMatch(i.name ?? '')) i.episode!};
  if (single.isEmpty) return null;
  final last = there.reduce(max), extra = single.reduce(max) - last;
  if (extra < 1) return null;
  for (var from = 2; from <= last; from++) {
    final hole = [for (var n = from; n < from + extra; n++) n];
    if (single.contains(from - 1) && single.contains(from + extra) && !hole.any(single.contains)) {
      return (n) => n < from ? n : (n < from + extra ? null : n - extra);
    }
  }
  return null;
}

/// TMDB's keyword for the films of the Marvel Cinematic Universe, which are many collections.
const _marvel = 180547;

List<String> _collections(Map<String, dynamic> d) {
  final own = (d['belongs_to_collection'] as Map?)?['name'] as String?;
  final keywords = (d['keywords'] as Map?)?['keywords'] as List? ?? const [];
  return [
    if (keywords.any((k) => (k as Map)['id'] == _marvel)) 'Marvel',
    if (own != null) own.replaceFirst(RegExp(r' Collection$'), ''),
  ];
}

int? _positive(Object? v) => v is int && v > 0 ? v : null;

String? _certification(Map<String, dynamic> d) {
  final tv = (d['content_ratings'] as Map?)?['results'] as List?;
  final film = (d['release_dates'] as Map?)?['results'] as List?;
  for (final r in (tv ?? film ?? const []).cast<Map<String, dynamic>>()) {
    if (r['iso_3166_1'] != 'US') continue;
    if (tv != null) return r['rating'] as String?;
    for (final x in r['release_dates'] as List) {
      final c = (x as Map)['certification'] as String? ?? '';
      if (c.isNotEmpty) return c;
    }
  }
  return null;
}
