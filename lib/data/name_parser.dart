/// Turns messy release names into clean titles, years, seasons and episodes.
library;

class ParsedName {
  const ParsedName(this.title, this.year);
  final String title;
  final int? year;
}

class ParsedEpisode {
  const ParsedEpisode(this.showFromFile, this.season, this.episode, this.name);

  /// Text before the SxxEyy marker; empty when the file name has none.
  final String showFromFile;
  final int season;
  final int episode;
  final String? name;
}

final _year = RegExp(r'(?<![\w])(19\d{2}|20[0-3]\d)(?![\w])');
final _junk = RegExp(
  r'(?<![\w])(480[pi]|576[pi]|720[pi]|1080[pi]|1440p|2160p|4k|uhd|hdr10?|dolby|blu-?ray|b[rd]rip|bdremux|remux|'
  r'web-?dl|web-?rip|webrip|hdtv|hdrip|dvdrip|dvdscr|dvd[59]?|hdcam|camrip|x26[45]|h\.?26[45]|hevc|avc|xvid|divx|'
  r'aac\d?|ac3|e-?ac-?3|ddp?5|dts|truehd|atmos|10bit|8bit|proper|repack|extended|unrated|remastered|imax|'
  r'multi|dual[ .]audio|yify|yts|rarbg|amzn|nf|dsnp|hmax|internal|limited|complete)(?![\w])',
  caseSensitive: false,
);
final _sxe = RegExp(r'(?<![a-z0-9])s(\d{1,2})[ ._-]*e(\d{1,3})(?:-?e?\d{1,3})*', caseSensitive: false);
final _nxn = RegExp(r'(?<![\w])(\d{1,2})x(\d{2,3})(?![\w])', caseSensitive: false);
/// "One Piece - 300", "Show - 01v2 (extra) [1080p]": anime style, counted from the first episode.
final _dashNumber = RegExp(r'^(.*\S)\s+-\s+(\d{2,4})(?:v\d|x)?(?=\s*(?:$|[-\[(]))', caseSensitive: false);
/// "(SDBH EP21)": a second numbering that would only confuse.
final _altNumber = RegExp(r'\s*\([^()]*\bEP ?\d+\)', caseSensitive: false);
final _groupDir = RegExp(r'\b(arc|saga|cour|batch)\b(?!.*\bseason\b)|^\d+\s*-\s*(\d+|latest|end)$|^(part|vol(ume)?|disc|cd)[ ._-]*\d+', caseSensitive: false);
final _epOnly = RegExp(r'(?<![a-z])(?:episode|ep|e)[ ._-]*(\d{1,3})(?![\d])', caseSensitive: false);
final _leadingNumber = RegExp(r'^\s*(\d{1,3})(?=[ ._-]|$)');
final _seasonDir = RegExp(r'^(?:season|series|staffel|musim|s)[ ._-]*(\d{1,2})(?![\d])', caseSensitive: false);
final _seasonTail = RegExp(r'[ ._(-]+(?:s\d{1,2}(?:[ ._-]*e\d{1,3})?|season[ ._-]*\d{1,2})(?![\w]).*$', caseSensitive: false);

/// "Night Garden S2", "Show Season 2": the season said at the end of a show's name.
/// Not "S1-S3", which says how much is there.
final _seasonSaid = RegExp(r'(?<![a-z0-9])(?<!s\d{1,2}[ ._]?[-+&][ ._]?)(?:s|season[ ._-]*)(\d{1,2})\s*$', caseSensitive: false);

/// "Show - (11+12)": two episodes in one file.
final _double = RegExp(r'^(.*\S)\s+-\s+\((\d{1,3})\+(\d{1,3})\)');

/// What such a file is called, and how it is told apart from single episodes.
final doubleEpisodeName = RegExp(r'^Episodes \d+\+\d+$');

int? seasonSaid(String name) {
  final m = _seasonSaid.firstMatch(name.replaceAll(RegExp(r'\[[^\]]*\]|\([^)]*\)|\{[^}]*\}'), ' ').replaceAll('_', ' ').trim());
  return m == null ? null : int.parse(m.group(1)!);
}

String _spaces(String s) {
  final hasSpaces = s.trim().contains(' ');
  var out = s.replaceAll('_', ' ');
  // Dots are separators only in dotted release names ("Mr. Nobody" keeps its dot).
  if (!hasSpaces) out = out.replaceAll('.', ' ');
  return out;
}

String _tidy(String s) => s
    .replaceAll(RegExp(r'\[[^\]]*\]|\{[^}]*\}'), ' ')
    .replaceAll(RegExp(r'\(\s*\)|[\[({]\s*$'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r'^[\s\-–.,]+|[\s\-–,(\[]+$'), '')
    .trim();

ParsedName parseTitle(String raw) {
  final s = _spaces(raw.replaceAll(_altNumber, ''));
  var cut = s.length;
  int? year;
  final junk = _junk.allMatches(s).where((m) => m.start > 0);
  if (junk.isNotEmpty) cut = junk.first.start;
  // The release year is the last year that is not the very start ("2012 (2009)").
  final years = _year.allMatches(s).where((m) => _tidy(s.substring(0, m.start)).isNotEmpty).toList();
  if (years.isNotEmpty) {
    final beforeJunk = years.where((m) => m.start < cut).toList();
    final pick = beforeJunk.isNotEmpty ? beforeJunk.last : years.last;
    year = int.parse(pick.group(1)!);
    if (pick.start < cut) cut = pick.start;
  }
  final title = _tidy(s.substring(0, cut));
  return ParsedName(title.isEmpty ? _tidy(s) : title, year);
}

/// Folders that split one show into arcs or number ranges.
bool isGroupFolder(String name) => _groupDir.hasMatch(name);

ParsedName parseShowFolder(String raw) => parseTitle(
  raw
      .replaceAll(RegExp(r'\((?:tv )?(?:mini[- ]?)?series\s*(\d{4})[^)]*\)', caseSensitive: false), r'(year)')
      .replaceAllMapped('(year)', (_) => '(${RegExp(r'\d{4}').firstMatch(raw)?[0] ?? ''})')
      .replaceAll(RegExp(r'\((?:batch|complete)[^)]*\)', caseSensitive: false), '')
      .replaceFirst(_seasonTail, ''),
);

int? seasonFromFolder(String name) {
  if (RegExp(r'^specials?$', caseSensitive: false).hasMatch(name.trim())) return 0;
  final m = _seasonDir.firstMatch(name.trim());
  return m == null ? null : int.parse(m.group(1)!);
}

/// [many] means the folder holds several videos, so a running number is an episode.
/// [loose] also accepts "Episode 5" and "05 - Name", used inside series folders.
///
/// [folderSeason] comes from a "Season 2" folder, [saidSeason] from a folder
/// called "Show S2".
ParsedEpisode? parseEpisode(String raw, {bool loose = false, bool many = false, int? folderSeason, int? saidSeason}) {
  int season(String before) => folderSeason ?? seasonSaid(before) ?? saidSeason ?? 1;
  final stem = _episodeStem(raw);
  final m = _sxe.firstMatch(stem) ?? _nxn.firstMatch(stem);
  if (m != null) {
    return ParsedEpisode(
      _episodeShow(stem.substring(0, m.start)),
      int.parse(m.group(1)!),
      int.parse(m.group(2)!),
      _episodeName(stem.substring(m.end)),
    );
  }
  if (many || loose) {
    final two = _double.firstMatch(stem);
    if (two != null) {
      return ParsedEpisode(
        _episodeShow(two.group(1)!),
        season(two.group(1)!),
        int.parse(two.group(2)!),
        'Episodes ${int.parse(two.group(2)!)}+${int.parse(two.group(3)!)}',
      );
    }
    final d = _dashNumber.firstMatch(stem);
    final n = d == null ? 0 : int.parse(d.group(2)!);
    if (d != null && !(n >= 1950 && n <= 2039)) {
      return ParsedEpisode(_episodeShow(d.group(1)!), season(d.group(1)!), n, _episodeName(stem.substring(d.end)));
    }
    final w = RegExp(r'\bepisode[ ._-]*(\d{1,4})(?:v\d)?(?!\d)', caseSensitive: false).firstMatch(stem);
    if (w != null) {
      return ParsedEpisode(
        _episodeShow(stem.substring(0, w.start)),
        season(stem.substring(0, w.start)),
        int.parse(w.group(1)!),
        _episodeName(stem.substring(w.end)),
      );
    }
  }
  if (!loose) return null;
  final e = _epOnly.firstMatch(stem) ?? _leadingNumber.firstMatch(stem);
  if (e == null) return null;
  return ParsedEpisode(
    _episodeShow(stem.substring(0, e.start)),
    season(stem.substring(0, e.start)),
    int.parse(e.group(1)!),
    _episodeName(stem.substring(e.end)),
  );
}

/// Without the release group in front: "[K-F]_One_Piece_010", "_C12__Naruto_-_286".
String _episodeStem(String raw) => raw
    .replaceAll(_altNumber, '')
    .replaceFirst(RegExp(r'^_[^_\s]+_+(?=[^_])'), '')
    .replaceAll('_', ' ')
    .replaceFirst(RegExp(r'^\s*\[[^\]]*\]\s*'), '');

final _numbered = RegExp(r'^(.*?[^\W\d][)!?.]?)[ .-]*?(?<mark>(?<![a-z])(?:episode?|eps?|e)[ .-]*)?(\d{1,4})(?:v\d)?(?=$|[ .\-(\[])', caseSensitive: false);
final _bareNumber = RegExp(r'^\s*(\d{1,4})(?:-\d{1,4})?(?:\.(?:flv|avi|mp4|mkv))*$', caseSensitive: false);

/// Numbered things that are films, parts of one or camera recordings, not episodes.
final _notEpisodes = RegExp(
  r'(?:^|[ .-])(?:movies?|films?|parts?|pt|vol(?:ume)?|cd|dis[ck]|chapter|ova|specials?|season|top|'
  r'img|vid|dsc[nf]?|mov|mvi|pxl|gopr|dji|wa|videos?|clip|track|title|scene|rec(?:ord(?:ing)?)?|cam(?:era)?)$',
  caseSensitive: false,
);

/// Finds episodes that only their neighbours give away: "One_Piece_010" is one
/// because the folder also has 011, 012 and 013. Keys are the names in [stems].
///
/// Four numbers of one show are needed, so film sequels stay films.
Map<String, ParsedEpisode> episodeRuns(List<String> stems, {int? folderSeason, int? saidSeason}) {
  final found = <String, ({String key, String show, int number, String rest})>{};
  final numbers = <String, Set<int>>{};
  for (final raw in stems) {
    final stem = _episodeStem(raw);
    final bare = _bareNumber.firstMatch(stem), m = bare == null ? _numbered.firstMatch(stem) : null;
    if (bare == null && m == null) continue;
    final digits = bare?.group(1) ?? m!.group(3)!, number = int.parse(digits);
    if (number >= 1950 && number <= 2039) continue;
    // "Rocky 2" needs more to go by than "Rocky 02" or "Rocky Episode 2".
    if (digits.length == 1 && m?.namedGroup('mark') == null) continue;
    final show = m == null ? '' : _spaces(m.group(1)!).replaceAll(RegExp(r'[\s\-.]+$'), '').trim();
    if (m != null && _notEpisodes.hasMatch(show)) continue;
    final key = show.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    if (m != null && key.length < 3) continue;
    found[raw] = (key: key, show: show, number: number, rest: m == null ? '' : stem.substring(m.end));
    (numbers[key] ??= {}).add(number);
  }
  if (numbers.isEmpty) return const {};
  final longest = numbers.values.reduce((a, b) => b.length > a.length ? b : a);
  return {
    for (final MapEntry(key: raw, value: f) in found.entries)
      if (numbers[f.key]!.length >= 4 ||
          // One odd name among many fills a gap in the count: same show, other release group.
          (longest.length >= 10 && !longest.contains(f.number) && f.number <= longest.reduce((a, b) => a > b ? a : b)))
        raw: ParsedEpisode(f.show.isEmpty ? '' : _episodeShow(f.show.replaceAll('-', ' ')), folderSeason ?? seasonSaid(f.show) ?? saidSeason ?? 1, f.number, _runName(f.rest)),
  };
}

/// Release leftovers such as "-lq" or a web address are not episode names.
String? _runName(String rest) {
  final n = _episodeName(rest);
  return n == null || !n.contains(' ') || RegExp(r'\d{3}|\.(com|org|net)|\blq\b|anime|\bdl\b', caseSensitive: false).hasMatch(n) ? null : n;
}

String _episodeShow(String s) {
  if (_tidy(s).isEmpty) return '';
  final bare = s.trim().replaceFirst(_seasonSaid, '');
  return parseTitle(_tidy(bare).isEmpty ? s : bare).title;
}

String? _episodeName(String s) {
  var t = _spaces(s);
  final j = _junk.firstMatch(t);
  if (j != null) t = t.substring(0, j.start);
  t = _tidy(t);
  return t.length < 2 ? null : t;
}

const _languages = {
  'en': 'English', 'eng': 'English', 'english': 'English',
  'ms': 'Malay', 'may': 'Malay', 'msa': 'Malay', 'malay': 'Malay', 'bm': 'Malay', 'melayu': 'Malay',
  'id': 'Indonesian', 'ind': 'Indonesian', 'indonesian': 'Indonesian',
  'ar': 'Arabic', 'ara': 'Arabic', 'arabic': 'Arabic',
  'zh': 'Chinese', 'chi': 'Chinese', 'zho': 'Chinese', 'chs': 'Chinese', 'cht': 'Chinese', 'chinese': 'Chinese',
  'ta': 'Tamil', 'tam': 'Tamil', 'tamil': 'Tamil',
  'hi': 'Hindi', 'hin': 'Hindi', 'hindi': 'Hindi',
  'ja': 'Japanese', 'jpn': 'Japanese', 'japanese': 'Japanese',
  'ko': 'Korean', 'kor': 'Korean', 'korean': 'Korean',
  'fr': 'French', 'fre': 'French', 'fra': 'French', 'french': 'French',
  'es': 'Spanish', 'spa': 'Spanish', 'spanish': 'Spanish',
  'de': 'German', 'ger': 'German', 'deu': 'German', 'german': 'German',
  'pt': 'Portuguese', 'por': 'Portuguese', 'portuguese': 'Portuguese', 'brazilian': 'Portuguese',
  'nl': 'Dutch', 'dut': 'Dutch', 'nld': 'Dutch', 'dutch': 'Dutch',
  'it': 'Italian', 'ita': 'Italian', 'italian': 'Italian',
  'ru': 'Russian', 'rus': 'Russian', 'russian': 'Russian',
  'tr': 'Turkish', 'tur': 'Turkish', 'turkish': 'Turkish',
  'vi': 'Vietnamese', 'vie': 'Vietnamese', 'vietnamese': 'Vietnamese',
  'pl': 'Polish', 'pol': 'Polish', 'polish': 'Polish',
  'sv': 'Swedish', 'swe': 'Swedish', 'swedish': 'Swedish',
  'th': 'Thai', 'tha': 'Thai', 'thai': 'Thai',
};

String? languageName(String? code) => code == null ? null : _languages[code.toLowerCase()];

/// Reads the language from the end of a subtitle name ("Movie.en.srt", "2_English.srt").
String? subtitleLanguage(String stem, {String videoStem = ''}) {
  final rest = videoStem.isNotEmpty && stem.toLowerCase().startsWith(videoStem.toLowerCase())
      ? stem.substring(videoStem.length)
      : stem;
  final parts = rest.toLowerCase().split(RegExp(r'[ ._\-\[\]()]+')).where((p) => p.isNotEmpty).toList();
  // "eng.HI" means hearing impaired, not Hindi.
  if (parts.length > 1 && parts.last == 'hi') parts.removeLast();
  final tail = parts.length > 3 ? parts.sublist(parts.length - 3) : parts;
  for (final p in tail.reversed) {
    // Two-letter codes are only trusted after the video's own name.
    if (p.length == 2 && rest.length == stem.length && parts.length > 1 && p != tail.last) continue;
    final hit = _languages[p];
    if (hit != null) return hit;
  }
  return null;
}

/// 0 for a full subtitle, 1 for hearing impaired, 2 for forced (foreign lines only).
int subtitleRank(String stem) => RegExp(r'\bforced\b', caseSensitive: false).hasMatch(stem)
    ? 2
    : RegExp(r'\b(sdh|hi|cc)\b', caseSensitive: false).hasMatch(stem)
    ? 1
    : 0;

/// Comparison key: ignores case, accents-free punctuation and leading articles.
String normalizeTitle(String s) => s
    .toLowerCase()
    .replaceAll('&', 'and')
    .replaceAll(RegExp(r"['’`]"), '')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

String sortKey(String s) => normalizeTitle(s).replaceFirst(RegExp(r'^(the|a|an) '), '');
