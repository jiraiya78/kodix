import 'models.dart';

/// Fills [t] from a Kodi .nfo file. Tolerant: many are not valid XML.
void applyNfo(Title t, String xml) {
  String? tag(String name) {
    final m = RegExp('<$name(?:\\s[^>]*)?>(.*?)</$name>', dotAll: true, caseSensitive: false).firstMatch(xml);
    final v = m == null ? '' : _text(m.group(1)!);
    return v.isEmpty ? null : v;
  }

  t.name = tag('title') ?? t.name;
  t.year = int.tryParse(tag('year') ?? '') ?? int.tryParse((tag('premiered') ?? '').split('-').first) ?? t.year;
  t.overview = tag('plot') ?? tag('outline') ?? t.overview;
  t.tagline = tag('tagline') ?? t.tagline;
  t.runtime = int.tryParse(tag('runtime') ?? '') ?? t.runtime;
  t.certification = tag('mpaa') ?? t.certification;
  final rating = RegExp(r'<rating[^>]*>\s*(?:<value>)?\s*([\d.]+)', caseSensitive: false).firstMatch(xml);
  t.rating = double.tryParse(rating?.group(1) ?? '') ?? t.rating;
  final genres = [
    for (final m in RegExp(r'<genre[^>]*>(.*?)</genre>', dotAll: true, caseSensitive: false).allMatches(xml))
      ..._text(m.group(1)!).split('/').map((g) => g.trim()).where((g) => g.isNotEmpty),
  ];
  if (genres.isNotEmpty) t.genres = genres;
  final cast = [
    for (final m in RegExp(r'<actor>.*?<name>(.*?)</name>', dotAll: true, caseSensitive: false).allMatches(xml))
      _text(m.group(1)!),
  ];
  if (cast.isNotEmpty) t.cast = cast.take(8).toList();
  final id =
      RegExp(r'<uniqueid[^>]*type="tmdb"[^>]*>\s*(\d+)', caseSensitive: false).firstMatch(xml) ??
      RegExp(r'<tmdbid>\s*(\d+)', caseSensitive: false).firstMatch(xml) ??
      RegExp(r'themoviedb\.org/(?:movie|tv)/(\d+)').firstMatch(xml);
  t.tmdbId = int.tryParse(id?.group(1) ?? '') ?? t.tmdbId;
}

String _text(String s) => s
    .replaceAll(RegExp(r'<!\[CDATA\[|\]\]>'), '')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&#39;', "'")
    .replaceAll('&amp;', '&')
    .trim();
