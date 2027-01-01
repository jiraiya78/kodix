import 'tmdb.dart';

final _found = <String, Future<String?>>{};
final _youtubeKey = RegExp(r'^[A-Za-z0-9_-]{6,20}$');

/// The best of TMDB's videos for a title: an official trailer on YouTube, else
/// a teaser. Gives the YouTube key.
String? pickTrailer(List<dynamic> videos) {
  int rank(Map<dynamic, dynamic> v) =>
      (v['type'] == 'Trailer' ? 0 : 4) + (v['official'] == true ? 0 : 2) + (v['iso_639_1'] == 'en' ? 0 : 1);
  final usable = [
    for (final v in videos.whereType<Map<dynamic, dynamic>>())
      if (v['site'] == 'YouTube' && (v['type'] == 'Trailer' || v['type'] == 'Teaser') && _youtubeKey.hasMatch('${v['key']}')) v,
  ]..sort((a, b) => rank(a).compareTo(rank(b)));
  return usable.isEmpty ? null : usable.first['key'] as String;
}

/// Asked once per run for each title; a failure is asked again.
Future<String?> trailerOf(String tmdbKey, int id, {required bool series}) {
  final name = '${series ? 'tv' : 'movie'}/$id';
  return _found[name] ??= () async {
    final api = Tmdb(tmdbKey);
    try {
      return pickTrailer(await api.videos(id, series: series));
    } on Object {
      _found.remove(name)?.ignore();
      return null;
    } finally {
      api.close();
    }
  }();
}
