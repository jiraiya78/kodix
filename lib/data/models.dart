enum SourceKind { movies, series, photos }

class MediaSource {
  const MediaSource(this.path, this.kind, {this.enabled = true});
  final String path;
  final SourceKind kind;

  /// Off: kept in the list, but not read and its titles not shown.
  final bool enabled;

  Map<String, dynamic> toJson() => {'path': path, 'kind': kind.name, if (!enabled) 'off': true};
  factory MediaSource.fromJson(Map<String, dynamic> j) =>
      MediaSource(j['path'] as String, SourceKind.values.byName(j['kind'] as String), enabled: j['off'] != true);
}

class SubtitleFile {
  const SubtitleFile(this.path, this.language);
  final String path;
  final String? language;

  Map<String, dynamic> toJson() => {'p': path, if (language != null) 'l': language};
  factory SubtitleFile.fromJson(Map<String, dynamic> j) => SubtitleFile(j['p'] as String, j['l'] as String?);
}

/// One playable file: a film, a version of a film, or an episode.
class VideoItem {
  VideoItem({
    required this.path,
    this.season,
    this.episode,
    this.name,
    this.overview,
    this.still,
    this.runtime,
    this.added = 0,
    this.size,
    this.subtitles = const [],
  });

  final String path;
  final int? season;
  final int? episode;
  String? name;
  String? overview;

  /// File name inside the artwork cache.
  String? still;
  int? runtime;

  /// File date in milliseconds; 0 until known.
  int added;

  /// Bytes; null until known.
  int? size;
  List<SubtitleFile> subtitles;

  bool get isEpisode => episode != null;
  String get code => 'S${'$season'.padLeft(2, '0')} E${'$episode'.padLeft(2, '0')}';

  Map<String, dynamic> toJson() => {
    'p': path,
    if (season != null) 's': season,
    if (episode != null) 'e': episode,
    if (name != null) 'n': name,
    if (overview != null) 'o': overview,
    if (still != null) 'i': still,
    if (runtime != null) 'r': runtime,
    'a': added,
    if (size != null) 'z': size,
    if (subtitles.isNotEmpty) 'u': [for (final s in subtitles) s.toJson()],
  };

  factory VideoItem.fromJson(Map<String, dynamic> j) => VideoItem(
    path: j['p'] as String,
    season: j['s'] as int?,
    episode: j['e'] as int?,
    name: j['n'] as String?,
    overview: j['o'] as String?,
    still: j['i'] as String?,
    runtime: j['r'] as int?,
    added: j['a'] as int? ?? 0,
    size: j['z'] as int?,
    subtitles: [for (final s in j['u'] as List? ?? const []) SubtitleFile.fromJson(s as Map<String, dynamic>)],
  );
}

/// Artwork and NFO files found next to the videos.
class LocalExtras {
  const LocalExtras({this.nfo, this.poster, this.fanart, this.logo});
  final String? nfo, poster, fanart, logo;
  bool get isEmpty => nfo == null && poster == null && fanart == null && logo == null;
}

class Title {
  Title({required this.id, required this.isSeries, required this.name, this.year, required this.items})
    : fileName = name,
      fileYear = year;

  final String id;
  final bool isSeries;
  String name;
  int? year;

  /// As read from the file names, before TMDB or an NFO file had a say.
  final String fileName;
  int? fileYear;

  /// What the files call a show when its folder says something else.
  String? altName;
  List<VideoItem> items;

  String? overview, tagline, certification;
  List<String> genres = [];
  List<String> cast = [];

  /// Film series and universes this movie belongs to; null until TMDB was asked.
  List<String>? collections;
  double? rating;
  int? runtime;
  int? tmdbId;

  /// File names inside the artwork cache.
  String? poster, backdrop, logo;

  /// TMDB path used to fetch a full-resolution backdrop on demand.
  String? backdropRemote;
  int? tint;

  /// True once TMDB answered, also when it had no match.
  bool looked = false;

  /// Set by Start over: look it up again even though everything is here.
  bool redo = false;

  /// Details here are newer than the ones on the source; [replaced] also covers the artwork.
  bool unsaved = false, replaced = false;
  LocalExtras extras = const LocalExtras();

  int get added => items.fold(0, (a, i) => i.added > a ? i.added : a);
  List<int> get seasons => {for (final i in items) i.season ?? 1}.toList()
    ..sort((a, b) => a == 0 ? 1 : (b == 0 ? -1 : a.compareTo(b)));

  void copyDetailsFrom(Title o) {
    if (o.looked || o.overview != null) {
      name = o.name;
      year = o.year;
    }
    overview = o.overview;
    tagline = o.tagline;
    certification = o.certification;
    genres = o.genres;
    cast = o.cast;
    collections = o.collections;
    rating = o.rating;
    runtime = o.runtime;
    tmdbId = o.tmdbId;
    poster = o.poster;
    backdrop = o.backdrop;
    logo = o.logo;
    backdropRemote = o.backdropRemote;
    tint = o.tint;
    looked = o.looked;
    redo = o.redo;
    unsaved = o.unsaved;
    replaced = o.replaced;
    final old = {for (final i in o.items) i.path: i};
    for (final i in items) {
      final p = old[i.path];
      if (p == null) {
        // A new episode needs its own details.
        if (isSeries) looked = false;
        continue;
      }
      i
        ..added = p.added
        ..size = p.size;
      // Read differently than before: what was found for the old number is wrong.
      if (p.season != i.season || p.episode != i.episode) {
        looked = false;
        continue;
      }
      i
        ..name = p.name ?? i.name
        ..overview = p.overview
        ..still = p.still
        ..runtime = p.runtime;
    }
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'series': isSeries,
    'name': name,
    'year': year,
    'items': [for (final i in items) i.toJson()],
    'overview': overview,
    'tagline': tagline,
    'cert': certification,
    'genres': genres,
    'cast': cast,
    'sets': collections,
    'rating': rating,
    'runtime': runtime,
    'tmdb': tmdbId,
    'poster': poster,
    'backdrop': backdrop,
    'logo': logo,
    'backdropRemote': backdropRemote,
    'tint': tint,
    'looked': looked,
    if (redo) 'redo': true,
    if (unsaved) 'unsaved': true,
    if (replaced) 'replaced': true,
  };

  factory Title.fromJson(Map<String, dynamic> j) =>
      Title(
          id: j['id'] as String,
          isSeries: j['series'] as bool,
          name: j['name'] as String,
          year: j['year'] as int?,
          items: [for (final i in j['items'] as List) VideoItem.fromJson(i as Map<String, dynamic>)],
        )
        ..overview = j['overview'] as String?
        ..tagline = j['tagline'] as String?
        ..certification = j['cert'] as String?
        ..genres = (j['genres'] as List).cast<String>()
        ..cast = (j['cast'] as List).cast<String>()
        ..collections = (j['sets'] as List?)?.cast<String>()
        ..rating = (j['rating'] as num?)?.toDouble()
        ..runtime = j['runtime'] as int?
        ..tmdbId = j['tmdb'] as int?
        ..poster = j['poster'] as String?
        ..backdrop = j['backdrop'] as String?
        ..logo = j['logo'] as String?
        ..backdropRemote = j['backdropRemote'] as String?
        ..tint = j['tint'] as int?
        ..looked = j['looked'] as bool
        ..redo = j['redo'] as bool? ?? false
        ..unsaved = j['unsaved'] as bool? ?? false
        ..replaced = j['replaced'] as bool? ?? false;
}

class PhotoAlbum {
  const PhotoAlbum(this.path, this.name, this.photos);
  final String path;
  final String name;
  final List<String> photos;

  Map<String, dynamic> toJson() => {'path': path, 'name': name, 'photos': photos};
  factory PhotoAlbum.fromJson(Map<String, dynamic> j) =>
      PhotoAlbum(j['path'] as String, j['name'] as String, (j['photos'] as List).cast<String>());
}

class WatchState {
  const WatchState(this.position, this.duration, this.updated, {this.done = false});

  /// Seconds.
  final int position, duration;
  final int updated;
  final bool done;

  double get fraction => done ? 1 : (duration <= 0 ? 0 : (position / duration).clamp(0, 1).toDouble());
  bool get resumable => !done && position > 30;

  Map<String, dynamic> toJson() => {'p': position, 'd': duration, 'u': updated, 'x': done};
  factory WatchState.fromJson(Map<String, dynamic> j) =>
      WatchState(j['p'] as int, j['d'] as int, j['u'] as int, done: j['x'] as bool? ?? false);
}
