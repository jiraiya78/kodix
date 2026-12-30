import 'package:material_ui/material_ui.dart' hide Title;

import '../app.dart';
import '../data/models.dart';
import '../data/name_parser.dart';
import 'cards.dart';
import 'collections.dart';
import 'theme.dart';
import 'widgets.dart';

enum _Sort { recent, name, year, rating }

const _sortNames = {
  _Sort.recent: 'Recently added',
  _Sort.name: 'A to Z',
  _Sort.year: 'Newest release',
  _Sort.rating: 'Highest rated',
};

class BrowsePage extends StatefulWidget {
  const BrowsePage({super.key, required this.series});
  final bool series;

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  _Sort _sort = _Sort.recent;
  String? _genre;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final all = (widget.series ? library.series : library.movies).toList();
      final counts = <String, int>{};
      for (final t in all) {
        for (final g in t.genres) {
          counts[g] = (counts[g] ?? 0) + 1;
        }
      }
      final genres = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
      final list = all.where((t) => _genre == null || t.genres.contains(_genre)).toList()
        ..sort(switch (_sort) {
          _Sort.recent => (a, b) => b.added.compareTo(a.added),
          _Sort.name => (a, b) => sortKey(a.name).compareTo(sortKey(b.name)),
          _Sort.year => (a, b) => (b.year ?? 0).compareTo(a.year ?? 0),
          _Sort.rating => (a, b) => (b.rating ?? 0).compareTo(a.rating ?? 0),
        });
      final noun = widget.series ? 'series' : 'movies';
      final collections = widget.series ? filmCollections(library.movies) : const <String, List<Title>>{};
      return RemoteScroll(builder: (scroll) => CustomScrollView(controller: scroll, 
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(context.gutter, context.navHeight + 24, context.gutter, 24),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.series ? 'Series' : 'Movies', style: Type.page),
                  const SizedBox(height: 18),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final s in _Sort.values)
                        Choice(label: _sortNames[s]!, selected: _sort == s, onPressed: () => setState(() => _sort = s)),
                    ],
                  ),
                  if (genres.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final g in genres.take(14))
                          Choice(
                            label: g,
                            selected: _genre == g,
                            onPressed: () => setState(() => _genre = _genre == g ? null : g),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (collections.isNotEmpty)
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 24),
              sliver: SliverToBoxAdapter(child: CollectionShelf(collections)),
            ),
          if (list.isEmpty && collections.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyNote('No $noun yet', 'Add a folder with $noun in Settings and they show up here.'),
            )
          else
            PosterGrid(list),
        ],
      ));
    },
  );
}

class PosterGrid extends StatelessWidget {
  const PosterGrid(this.titles, {super.key});
  final List<Title> titles;

  @override
  Widget build(BuildContext context) => SliverPadding(
    padding: EdgeInsets.fromLTRB(context.gutter, 0, context.gutter, 48 + context.bottomInset),
    sliver: SliverLayoutBuilder(
      builder: (context, c) {
        final gap = context.compact ? 10.0 : 18.0;
        final columns = ((c.crossAxisExtent + gap) / ((context.compact ? 108 : 172) + gap)).round().clamp(2, 20);
        final width = (c.crossAxisExtent - gap * (columns - 1)) / columns;
        return SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: gap,
            mainAxisSpacing: 18,
            mainAxisExtent: PosterCard.heightFor(width),
          ),
          itemCount: titles.length,
          itemBuilder: (_, i) => PosterCard(titles[i], key: ValueKey(titles[i].id), width: width),
        );
      },
    ),
  );
}
