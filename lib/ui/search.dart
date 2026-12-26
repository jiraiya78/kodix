import 'package:material_ui/material_ui.dart' hide Title;

import '../app.dart';
import '../data/models.dart';
import '../data/name_parser.dart';
import 'browse.dart';
import 'theme.dart';
import 'widgets.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  String _query = '';

  List<Title> _find() {
    final q = normalizeTitle(_query);
    if (q.isEmpty) return const [];
    int? rank(Title t) {
      final n = normalizeTitle(t.name);
      if (n.startsWith(q) || sortKey(t.name).startsWith(q)) return 0;
      if (n.contains(' $q')) return 1;
      if (n.contains(q)) return 2;
      if (t.cast.any((c) => normalizeTitle(c).contains(q))) return 3;
      if (t.genres.any((g) => normalizeTitle(g).startsWith(q))) return 4;
      return null;
    }

    final hits = [
      for (final t in library.titles)
        if (rank(t) case final r?) (r, t),
    ]..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : sortKey(a.$2.name).compareTo(sortKey(b.$2.name)));
    return [for (final h in hits) h.$2];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final hits = _find();
      return RemoteScroll(builder: (scroll) => CustomScrollView(controller: scroll, 
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(context.gutter, context.navHeight + 24, context.gutter, 28),
            sliver: SliverToBoxAdapter(
              child: FieldKeys(
                child: TextField(
                  autofocus: true,
                  onChanged: (v) => setState(() => _query = v),
                  style: Type.page,
                  decoration: const InputDecoration(
                    hintText: 'Title, actor or genre',
                    filled: false,
                    border: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ),
            ),
          ),
          if (hits.isNotEmpty)
            PosterGrid(hits)
          else if (_query.trim().isNotEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyNote('Nothing matches "$_query"', 'Try part of the title, or an actor\'s name.'),
            ),
        ],
      ));
    },
  );
}
