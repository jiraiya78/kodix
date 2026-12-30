import 'package:material_ui/material_ui.dart' hide Title;

import '../app.dart';
import '../data/models.dart';
import '../data/name_parser.dart';
import 'browse.dart';
import 'cards.dart';
import 'theme.dart';
import 'widgets.dart';

/// Film series that have two films or more here, by name; each in order of release.
Map<String, List<Title>> filmCollections(Iterable<Title> movies) {
  final all = <String, List<Title>>{};
  for (final t in movies) {
    for (final name in t.collections ?? const <String>[]) {
      (all[name] ??= []).add(t);
    }
  }
  final names = all.keys.where((n) => all[n]!.length > 1).toList()..sort((a, b) => sortKey(a).compareTo(sortKey(b)));
  return {for (final n in names) n: all[n]!..sort((a, b) => (a.year ?? 9999).compareTo(b.year ?? 9999))};
}

class CollectionShelf extends StatelessWidget {
  const CollectionShelf(this.collections, {super.key});
  final Map<String, List<Title>> collections;

  @override
  Widget build(BuildContext context) {
    final width = context.compact ? 108.0 : 172.0;
    final names = collections.keys.toList();
    return Shelf(
      title: 'Film collections',
      height: PosterCard.heightFor(width) + 20,
      count: names.length,
      builder: (context, i) => _CollectionCard(names[i], collections[names[i]]!, width),
    );
  }
}

class _CollectionCard extends StatelessWidget {
  const _CollectionCard(this.name, this.films, this.width);
  final String name;
  final List<Title> films;
  final double width;

  @override
  Widget build(BuildContext context) {
    final face = films.firstWhere((t) => t.poster != null, orElse: () => films.first);
    return Pressable(
      label: '$name, ${films.length} movies',
      onPressed: () => Navigator.push(context, fadeRoute<void>(CollectionPage(name))),
      onHighlight: () {
        if (face.tint != null) ambient.value = face.tint!;
      },
      builder: (context, lit) => SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: width,
              height: width * 1.5,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(8)),
              child: Art(face.poster, width: width, fallback: TitlePlate(face, size: width < 130 ? 15 : 20)),
            ),
            const SizedBox(height: 12),
            Text(
              '$name  ·  ${films.length}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.small.copyWith(color: lit ? ivory : muted, height: 1.2),
            ),
          ],
        ),
      ),
    );
  }
}

class CollectionPage extends StatelessWidget {
  const CollectionPage(this.name, {super.key});
  final String name;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: ListenableBuilder(
      listenable: library,
      builder: (context, _) => RemoteScroll(
        builder: (scroll) => CustomScrollView(
          controller: scroll,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(context.gutter, context.navHeight, context.gutter, 24),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: [
                    RoundButton(icon: Icons.arrow_back, label: 'Back', autofocus: true, onPressed: () => Navigator.pop(context)),
                    const SizedBox(width: 12),
                    Expanded(child: Text(name, style: Type.page)),
                  ],
                ),
              ),
            ),
            PosterGrid(filmCollections(library.movies)[name] ?? const []),
          ],
        ),
      ),
    ),
  );
}
