import 'package:material_ui/material_ui.dart' hide Title;

import '../app.dart';
import '../data/catalogue.dart';
import '../data/models.dart';
import '../data/shared_store.dart';
import 'theme.dart';
import 'widgets.dart';

/// One line on what the catalogue is doing. Empty when there is nothing to tell.
String catalogueText({bool short = false}) {
  final c = library.catalogue;
  if (c.paused) return 'Paused';
  final count = c.total == 0 ? '' : ' ${c.done} of ${c.total}';
  return switch (c.stage) {
    Stage.folders => short ? 'Checking folders' : 'Checking your folders',
    Stage.details => short ? 'Artwork$count' : 'Getting artwork and details,$count',
    Stage.sharing => short ? 'Saving$count' : 'Saving to your server,$count',
    Stage.pictures => short ? 'Pictures$count' : 'Taking pictures from videos,$count',
    Stage.idle when library.offline.isNotEmpty => 'Server unreachable',
    Stage.idle => '',
  };
}

String sharingText(Sharing s) => switch (s) {
  Sharing.on => 'Artwork is shared with your other devices',
  Sharing.readOnly => 'Kodix may not write here, so artwork stays on this device',
  Sharing.unreachable => 'Artwork could not be shared',
  Sharing.unknown => '',
};

/// Progress and controls of the catalogue.
class CataloguePanel extends StatefulWidget {
  const CataloguePanel({super.key});

  @override
  State<CataloguePanel> createState() => _CataloguePanelState();
}

class _CataloguePanelState extends State<CataloguePanel> {
  bool _asking = false;

  // Listens by itself: a const widget is not rebuilt along with its page.
  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: library, builder: (context, _) => _panel(context));

  Widget _panel(BuildContext context) {
    final c = library.catalogue;
    final waiting = c.waiting, unmatched = c.unmatched;
    final noKey = library.tmdbKey.isEmpty;

    final (String head, String note) = switch (c.stage) {
      _ when c.running && c.stopped => ('Stopping', ''),
      _ when c.paused => (
        'Paused',
        c.stage == Stage.folders ? '' : '${c.done} of ${c.total} ${c.stage == Stage.pictures ? 'pictures' : 'titles'} done',
      ),
      Stage.pictures => ('Taking pictures from videos', '${c.done} of ${c.total} done'),
      Stage.folders => ('Checking your folders', '${c.files} files in ${c.folders} folders so far'),
      Stage.details => ('Getting artwork and details', '${c.done} of ${c.total} titles done'),
      Stage.sharing => ('Saving to your server', '${c.done} of ${c.total} titles done'),
      Stage.idle when c.stopped => ('Stopped', waiting == 0 ? '' : '$waiting titles still need artwork and details'),
      Stage.idle when library.offline.isNotEmpty => (
        'Server unreachable',
        'What Kodix already knows stays in your library.',
      ),
      Stage.idle when waiting > 0 && noKey => ('Up to date', '$waiting titles have no details. Add a TMDB key below to get them.'),
      Stage.idle when waiting > 0 => ('Not finished', '$waiting titles still need artwork and details'),
      Stage.idle => ('Up to date', 'All ${library.titles.length} titles have been looked up.'),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Catalogue', style: Type.row),
        const SizedBox(height: 14),
        Text(head, style: Type.label.copyWith(fontSize: 17)),
        if (note.isNotEmpty) ...[const SizedBox(height: 2), Text(note, style: Type.small.copyWith(fontSize: 14))],
        if (c.running && c.stage != Stage.idle) ...[
          const SizedBox(height: 14),
          if (c.stage == Stage.folders)
            // How many folders there are is only known at the end.
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: c.paused ? 0 : null,
                minHeight: 4,
                color: ivory,
                backgroundColor: Colors.white.withValues(alpha: .28),
              ),
            )
          else
            Semantics(
              label: '${c.done} of ${c.total}',
              child: ProgressLine(c.total == 0 ? 0 : c.done / c.total),
            ),
          const SizedBox(height: 8),
          // Keeps its height, so the buttons below do not jump.
          SizedBox(
            height: 20,
            child: Text(
              c.working.isEmpty ? '' : c.working.first,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.small,
            ),
          ),
        ],
        if (c.problem != null) ...[
          const SizedBox(height: 10),
          Text(c.problem!, style: Type.body.copyWith(color: warning, fontSize: 14)),
        ],
        if (library.sources.any((s) => c.sharingOf(s) == Sharing.readOnly)) ...[
          const SizedBox(height: 10),
          const Text(
            'Artwork is saved on this device only: your account may read the server but not write to it. '
            'Once it may write, Kodix saves everything in a folder named .kodix there, and your other devices use it.',
            style: Type.small,
          ),
        ],
        const SizedBox(height: 14),
        if (_asking) ..._question() else Wrap(spacing: 10, runSpacing: 10, children: _buttons(c)),
        if (c.failed.isNotEmpty) ...[
          const SizedBox(height: 22),
          Text('Did not work this time', style: Type.label),
          const SizedBox(height: 4),
          for (final MapEntry(key: t, value: why) in c.failed.entries.take(8))
            Text('${t.name}: $why', style: Type.small),
          if (c.failed.length > 8) Text('and ${c.failed.length - 8} more', style: Type.small),
          if (!c.running) ...[const SizedBox(height: 4), const Text('Kodix tries these again by itself.', style: Type.small)],
        ],
        if (unmatched.isNotEmpty) ...[
          const SizedBox(height: 22),
          Text('Not found on TMDB', style: Type.label),
          const SizedBox(height: 4),
          for (final t in unmatched.take(12)) Text(t.year == null ? t.name : '${t.name} (${t.year})', style: Type.small),
          if (unmatched.length > 12) Text('and ${unmatched.length - 12} more', style: Type.small),
          const SizedBox(height: 4),
          const Text(
            'They play as usual. A picture named poster.jpg next to the video gives a title its own artwork.',
            style: Type.small,
          ),
        ],
      ],
    );
  }

  List<Widget> _buttons(Catalogue c) => [
    if (c.running && !c.stopped) ...[
      if (c.paused)
        PillButton(label: 'Resume', icon: Icons.play_arrow_rounded, primary: true, onPressed: c.resume)
      else
        PillButton(label: 'Pause', icon: Icons.pause_rounded, onPressed: c.pause),
      PillButton(label: 'Stop', icon: Icons.stop_rounded, onPressed: c.stop),
    ],
    if (!c.running)
      PillButton(
        label: c.stopped || c.waiting > 0 && library.tmdbKey.isNotEmpty ? 'Continue' : 'Check for new files',
        icon: Icons.refresh,
        onPressed: c.refresh,
      ),
    if (!c.stopped || !c.running)
      PillButton(label: 'Start over', icon: Icons.restart_alt, onPressed: () => setState(() => _asking = true)),
  ];

  List<Widget> _question() => [
    const Text(
      'Look up every title again? What you have watched and your list stay as they are, '
      'and current artwork stays until the new artwork arrives.',
      style: Type.body,
    ),
    const SizedBox(height: 12),
    Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        PillButton(
          label: 'Start over',
          primary: true,
          onPressed: () {
            setState(() => _asking = false);
            library.catalogue.restart();
          },
        ),
        PillButton(label: 'Cancel', autofocus: true, onPressed: () => setState(() => _asking = false)),
      ],
    ),
  ];
}

class LibraryNumbers extends StatelessWidget {
  const LibraryNumbers({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: library, builder: (context, _) => _numbers(context));

  Widget _numbers(BuildContext context) {
    final videos = [for (final t in library.titles) ...t.items];
    final episodes = videos.where((i) => i.isEpisode).length;
    final photos = library.albums.fold(0, (n, a) => n + a.photos.length);
    final seen = videos.where((i) => library.watched[i.path]?.done ?? false).length;
    var minutes = 0;
    for (final t in library.titles) {
      if (!t.isSeries) minutes += t.runtime ?? 0;
      // Several files of one episode are one thing to watch.
      final counted = <(int?, int?)>{};
      for (final i in t.items) {
        if (i.isEpisode && counted.add((i.season, i.episode))) minutes += i.runtime ?? t.runtime ?? 0;
      }
    }
    final genres = <String, int>{};
    for (final g in library.titles.expand((t) => t.genres)) {
      genres[g] = (genres[g] ?? 0) + 1;
    }
    final top = genres.keys.toList()..sort((a, b) => genres[b]!.compareTo(genres[a]!));
    final numbers = [
      (thousands(library.movies.length), 'Movies'),
      (thousands(library.series.length), 'Series'),
      (thousands(episodes), 'Episodes'),
      if (photos > 0) (thousands(photos), 'Photos'),
      (sizeText(videos.fold(0, (n, i) => n + (i.size ?? 0))), 'Size of all videos'),
      if (minutes > 0) ('${thousands((minutes / 60).round())} h', 'Running time'),
      (thousands(seen), 'Videos watched'),
      (thousands(library.titles.where((t) => t.poster != null).length), 'Titles with artwork'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Your library', style: Type.row),
        const SizedBox(height: 16),
        Wrap(
          spacing: 28,
          runSpacing: 20,
          children: [
            for (final (value, label) in numbers)
              MergeSemantics(
                child: SizedBox(
                  width: context.compact ? 134 : 150,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(value, style: Type.page.copyWith(fontSize: 28)),
                      const SizedBox(height: 2),
                      Text(label, style: Type.small),
                    ],
                  ),
                ),
              ),
          ],
        ),
        if (top.isNotEmpty) ...[
          const SizedBox(height: 22),
          Text('Most common: ${[for (final g in top.take(5)) '$g (${genres[g]})'].join(', ')}', style: Type.small.copyWith(fontSize: 14)),
        ],
      ],
    );
  }
}

/// "12 videos, 34 GB" for one source.
String sourceNumbers(MediaSource s) {
  if (s.kind == SourceKind.photos) {
    final n = library.albums.where((a) => insideOf(s.path, a.path) != null || a.path == s.path).fold(0, (n, a) => n + a.photos.length);
    return counted(n, 'photo');
  }
  var n = 0, bytes = 0;
  for (final i in library.titles.expand((t) => t.items)) {
    if (insideOf(s.path, i.path) == null) continue;
    n++;
    bytes += i.size ?? 0;
  }
  return bytes == 0 ? counted(n, 'video') : '${counted(n, 'video')}, ${sizeText(bytes)}';
}

/// The part of [path] below [folder], or null when it is somewhere else.
String? insideOf(String folder, String path) {
  if (path.length <= folder.length + 1 || !path.startsWith(folder)) return null;
  final c = path[folder.length];
  if (c == '/' || c == r'\') return path.substring(folder.length + 1);
  // A drive such as D:\ ends in its separator already.
  final last = folder[folder.length - 1];
  return last == '/' || last == r'\' ? path.substring(folder.length) : null;
}

String counted(int n, String noun) => '${thousands(n)} $noun${n == 1 ? '' : 's'}';

String thousands(int n) => '$n'.replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');

String sizeText(int bytes) {
  const units = ['MB', 'GB', 'TB'];
  var v = bytes / (1 << 20), u = 0;
  while (v >= 1000 && u < 2) {
    v /= 1024;
    u++;
  }
  return '${v.toStringAsFixed(u == 0 || v >= 100 ? 0 : 1)} ${units[u]}';
}
