import 'dart:async';

import 'package:material_ui/material_ui.dart' hide Title;

import '../app.dart';
import '../data/catalogue.dart';
import '../data/models.dart';
import 'cards.dart';
import 'player.dart';
import 'theme.dart';
import 'widgets.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.onOpenSettings});
  final VoidCallback onOpenSettings;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _featured = 0;
  Timer? _turn;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _turn = Timer.periodic(const Duration(seconds: 12), (_) {
      if (!mounted || !TickerMode.valuesOf(context).enabled || MediaQuery.disableAnimationsOf(context)) return;
      // Holds still while covered by another page or scrolled away.
      if (!(ModalRoute.of(context)?.isCurrent ?? true) || (_scroll.hasClients && _scroll.offset > 200)) return;
      _show(_featured + 1);
    });
  }

  @override
  void dispose() {
    _turn?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _toTop() {
    if (!_scroll.hasClients || _scroll.offset == 0) return;
    _scroll.animateTo(0, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
  }

  void _show(int i) {
    final list = _pick();
    if (list.isEmpty) return;
    setState(() => _featured = i % list.length);
    final t = list[_featured];
    if (t.tint != null) ambient.value = t.tint!;
  }

  /// Newest unwatched titles that have a backdrop.
  List<Title> _pick() {
    final all = library.titles.toList()..sort((a, b) => b.added.compareTo(a.added));
    bool seen(Title t) => !t.isSeries && (library.watched[t.items.first.path]?.done ?? false);
    final good = all.where((t) => t.backdrop != null && !seen(t)).take(6).toList();
    return good.isNotEmpty ? good : all.take(1).toList();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([library, library.downloads]),
    builder: (context, _) {
      if (library.titles.isEmpty && library.downloads.titles().isEmpty) return _empty();
      final list = _pick();
      // Nothing but downloads: the folders were removed in Settings.
      if (list.isEmpty) {
        return ListView(
          padding: EdgeInsets.only(top: context.navHeight + 24),
          children: [_posters('Downloaded', library.downloads.titles())],
        );
      }
      final hero = list[_featured % list.length];
      if (hero.tint != null && _featured == 0 && ambient.value == 0xFF2A3140) {
        WidgetsBinding.instance.addPostFrameCallback((_) => ambient.value = hero.tint!);
      }
      final recent = library.titles.toList()..sort((a, b) => b.added.compareTo(a.added));
      final going = library.continueWatching();
      final mine = recent.where((t) => library.myList.contains(t.id)).toList();
      final genres = <String, List<Title>>{};
      for (final t in recent) {
        for (final g in t.genres.take(2)) {
          (genres[g] ??= []).add(t);
        }
      }
      final top = genres.entries.where((e) => e.value.length >= 5).toList()
        ..sort((a, b) => b.value.length.compareTo(a.value.length));
      final tall = MediaQuery.sizeOf(context).height;
      // A phone on its side has little height; the rest needs room for text and buttons.
      final heroHeight = tall < 500 ? tall * .95 : (tall * .7).clamp(460.0, 1100.0);
      final wide = context.compact ? 250.0 : 320.0;

      return RemoteScroll(controller: _scroll, builder: (scroll) => ListView(controller: scroll, 
        padding: EdgeInsets.only(bottom: 40 + context.bottomInset),
        children: [
          SizedBox(
            height: heroHeight,
            child: _Hero(
              hero,
              count: list.length,
              index: _featured % list.length,
              onPick: _show,
              onFocus: _toTop,
            ),
          ),
          if (going.isNotEmpty)
            Shelf(
              title: 'Continue watching',
              height: ContinueCard.heightFor(wide),
              count: going.length,
              builder: (_, i) => ContinueCard(going[i], width: wide),
            ),
          _posters('Downloaded', library.downloads.titles()),
          _posters('Recently added movies', recent.where((t) => !t.isSeries).take(30).toList()),
          _posters('Recently added series', recent.where((t) => t.isSeries).take(30).toList()),
          _posters('My list', mine),
          for (final g in top.take(8)) _posters(g.key, g.value.take(30).toList()),
        ],
      ));
    },
  );

  Widget _posters(String title, List<Title> list) => list.isEmpty
      ? const SizedBox.shrink()
      : Shelf(
          title: title,
          height: PosterCard.heightFor(context.compact ? 124 : 172),
          count: list.length,
          builder: (context, i) => PosterCard(list[i], width: context.compact ? 124 : 172),
        );

  Widget _empty() {
    if (library.catalogue.stage == Stage.folders && !library.catalogue.paused) {
      return EmptyNote('Looking through your folders', '${library.catalogue.files} files so far. Titles appear here as soon as the list is complete.');
    }
    if (library.sources.isEmpty) {
      return EmptyNote(
        'Your films, without the wait',
        'Tell Kodix where your movies, series and photos are. It remembers everything, so browsing never waits for the server.',
        action: PillButton(label: 'Add a folder', icon: Icons.add, primary: true, autofocus: true, onPressed: widget.onOpenSettings),
      );
    }
    if (library.enabledSources.isEmpty) {
      return EmptyNote(
        'All folders are off',
        'Turn one on in Settings to see its titles again.',
        action: PillButton(label: 'Open Settings', primary: true, autofocus: true, onPressed: widget.onOpenSettings),
      );
    }
    return EmptyNote(
      library.offline.isEmpty ? 'No videos found' : 'Can\'t reach your server',
      library.offline.isEmpty
          ? 'Check in Settings that the folders are the right ones.'
          : 'Make sure the server is on and this device is on the same network, then try again.',
      action: PillButton(label: 'Try again', primary: true, onPressed: library.refresh),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero(this.title, {required this.count, required this.index, required this.onPick, required this.onFocus});
  final Title title;
  final int count, index;
  final ValueChanged<int> onPick;
  final VoidCallback onFocus;

  @override
  Widget build(BuildContext context) {
    final item = library.nextUp(title);
    final w = library.watched[item.path];
    return Stack(
      fit: StackFit.expand,
      children: [
        // The picture melts into the room colour instead of ending in a box.
        ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black, Colors.black, Colors.transparent],
            stops: [0, .5, .98],
          ).createShader(r),
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 900),
                child: SizedBox.expand(key: ValueKey(title.id), child: Backdrop(title)),
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Color(0xC00B0D12), Color(0x500B0D12), Color(0x000B0D12)],
                    stops: [0, .4, .7],
                  ),
                ),
              ),
            ],
          ),
        ),
        Positioned(
          left: context.gutter,
          right: context.gutter,
          bottom: context.compact ? 40 : 56,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 500),
            layoutBuilder: (current, previous) =>
                Stack(alignment: Alignment.bottomLeft, children: [...previous, ?current]),
            child: Column(
              key: ValueKey(title.id),
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                TitleLogo(title),
                const SizedBox(height: 20),
                MetaLine(title),
                if (title.overview != null) ...[
                  const SizedBox(height: 12),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Text(title.overview!, maxLines: MediaQuery.sizeOf(context).height < 500 ? 2 : 3, overflow: TextOverflow.ellipsis, style: Type.body),
                  ),
                ],
                const SizedBox(height: 22),
                Row(
                  children: [
                    PillButton(
                      label: w?.resumable ?? false ? 'Resume' : 'Play',
                      icon: Icons.play_arrow_rounded,
                      primary: true,
                      autofocus: true,
                      onFocus: onFocus,
                      onPressed: () => play(context, title, item),
                    ),
                    const SizedBox(width: 12),
                    PillButton(label: 'Details', icon: Icons.info_outline, onFocus: onFocus, onPressed: () => openTitle(context, title)),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (count > 1)
          Positioned(
            right: context.gutter - 8,
            bottom: context.compact ? 6 : 66,
            child: Row(
              children: [
                for (var i = 0; i < count; i++)
                  Semantics(
                    button: true,
                    label: 'Featured title ${i + 1}',
                    child: GestureDetector(
                      onTap: () => onPick(i),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 14),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 300),
                            width: i == index ? 26 : 8,
                            height: 4,
                            decoration: BoxDecoration(
                              color: ivory.withValues(alpha: i == index ? 1 : .35),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
