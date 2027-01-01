import 'package:material_ui/material_ui.dart' hide Title;
import 'package:path/path.dart' as p;

import '../app.dart';
import '../data/models.dart';
import 'download_button.dart';
import 'player.dart';
import 'theme.dart';
import 'widgets.dart';

class DetailPage extends StatefulWidget {
  const DetailPage(this.title, {super.key});
  final Title title;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  late int _season;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    final next = library.nextUp(widget.title);
    _season = next.season ?? 1;
    // The start of the file is in memory before Play is pressed.
    streams.prefetch(library.downloads.sourceOf(next.path));
    if (widget.title.tint != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => ambient.value = widget.title.tint!);
    }
  }

  @override
  Widget build(BuildContext context) => BackScope(
    child: Scaffold(
      body: AmbientBackground(
        child: ListenableBuilder(
          listenable: library,
          builder: (context, _) {
            // A rescan replaces the object behind this page.
            final t = library.titles.where((x) => x.id == widget.title.id).firstOrNull ?? widget.title;
            final size = MediaQuery.sizeOf(context);
            return Stack(
              children: [
                Positioned(
                  top: 0,
                  right: 0,
                  width: context.compact ? size.width : size.width * .82,
                  height: context.compact ? size.height * .5 : size.height * .88,
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (r) => LinearGradient(
                      colors: [context.compact ? Colors.black : Colors.transparent, Colors.black],
                      stops: const [0, .55],
                    ).createShader(r),
                    child: ShaderMask(
                      blendMode: BlendMode.dstIn,
                      shaderCallback: (r) => const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black, Colors.transparent],
                        stops: [.45, 1],
                      ).createShader(r),
                      child: Backdrop(t),
                    ),
                  ),
                ),
                Positioned.fill(child: _content(t, size)),
                Positioned(
                  left: context.gutter - 12,
                  top: context.topInset + 8,
                  child: RoundButton(icon: Icons.arrow_back, label: 'Back', onPressed: () => Navigator.maybePop(context)),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _content(Title t, Size size) {
    final next = library.nextUp(t);
    final w = library.watched[next.path];
    final label = (w?.resumable ?? false) ? 'Resume' : 'Play';
    final seen = t.items.every((i) => library.watched[i.path]?.done ?? false);
    final listed = library.myList.contains(t.id);
    final episodes = t.items.where((i) => i.season == _season).toList();

    return RemoteScroll(controller: _scroll, builder: (scroll) => ListView(controller: scroll, 
      padding: EdgeInsets.fromLTRB(context.gutter, size.height * (t.isSeries ? .2 : .3), context.gutter, 60 + MediaQuery.viewPaddingOf(context).bottom),
      children: [
        Align(alignment: Alignment.centerLeft, child: TitleLogo(t, maxHeight: 170)),
        const SizedBox(height: 22),
        MetaLine(t),
        const SizedBox(height: 16),
        if (t.overview != null)
          Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Text(t.overview!, style: Type.body),
            ),
          ),
        if (t.cast.isNotEmpty) ...[
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Text('With ${t.cast.take(5).join(', ')}', style: Type.small),
          ),
        ],
        const SizedBox(height: 26),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            PillButton(
              label: next.isEpisode ? '$label ${next.code}' : label,
              icon: Icons.play_arrow_rounded,
              primary: true,
              autofocus: true,
              // Always near the top; the page should open unscrolled.
              onFocus: () => _scroll.hasClients ? _scroll.jumpTo(0) : null,
              onPressed: () => play(context, t, next),
            ),
            if (w?.resumable ?? false)
              PillButton(
                label: 'From the start',
                icon: Icons.replay,
                onPressed: () => play(context, t, next, fromStart: true),
              ),
            if (!t.isSeries) DownloadButton(t, t.items.first),
            PillButton(
              label: listed ? 'In my list' : 'My list',
              icon: listed ? Icons.check : Icons.add,
              onPressed: () => library.toggleMyList(t),
            ),
            if (!t.isSeries)
              PillButton(
                label: seen ? 'Watched' : 'Mark watched',
                icon: seen ? Icons.visibility : Icons.visibility_outlined,
                onPressed: () => library.markWatched(t.items.first, !seen),
              ),
          ],
        ),
        if (w?.resumable ?? false) ...[
          const SizedBox(height: 18),
          Row(
            children: [
              SizedBox(width: context.compact ? 180 : 260, child: ProgressLine(w!.fraction, tint: t.tint)),
              const SizedBox(width: 12),
              Text('${((w.duration - w.position) / 60).ceil()} min left', style: Type.small),
            ],
          ),
        ],
        if (!t.isSeries && t.items.length > 1) ...[
          const SizedBox(height: 40),
          const Text('Versions', style: Type.row),
          const SizedBox(height: 12),
          for (final i in t.items) _VersionRow(t, i),
        ],
        if (t.isSeries) ...[
          const SizedBox(height: 44),
          if (t.seasons.length > 1)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final s in t.seasons)
                  Choice(
                    label: s == 0 ? 'Specials' : 'Season $s',
                    selected: s == _season,
                    onPressed: () => setState(() => _season = s),
                  ),
              ],
            )
          else
            const Text('Episodes', style: Type.row),
          const SizedBox(height: 16),
          for (final e in episodes) _EpisodeRow(t, e, key: ValueKey(e.path)),
        ],
      ],
    ));
  }
}

class _VersionRow extends StatelessWidget {
  const _VersionRow(this.title, this.item);
  final Title title;
  final VideoItem item;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: _name(context)),
      const SizedBox(width: 8),
      DownloadButton(title, item, round: true),
    ],
  );

  Widget _name(BuildContext context) => Pressable(
    label: p.basename(item.path),
    onPressed: () => play(context, title, item),
    builder: (context, lit) => Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: Colors.white.withValues(alpha: lit ? .08 : 0),
      ),
      child: Text(p.basename(item.path), style: Type.body),
    ),
  );
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow(this.title, this.item, {super.key});
  final Title title;
  final VideoItem item;

  @override
  Widget build(BuildContext context) {
    final w = library.watched[item.path];
    final done = w?.done ?? false;
    final thumb = context.compact ? 104.0 : 208.0;
    return Row(
      children: [
        Expanded(
          child: Pressable(
            label: 'Episode ${item.episode}, ${item.name ?? ''}',
            onPressed: () => play(context, title, item),
            onHighlight: () => streams.prefetch(library.downloads.sourceOf(item.path)),
            builder: (context, lit) => AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: context.compact ? const EdgeInsets.symmetric(vertical: 8) : const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: Colors.white.withValues(alpha: lit ? .08 : 0),
              ),
              child: Row(
                children: [
                  Container(
                    width: thumb,
                    height: thumb * 9 / 16,
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(6)),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        VideoArt(
                          item.still,
                          path: item.path,
                          width: thumb,
                          fallback: Art(
                            title.backdrop,
                            width: thumb,
                            fallback: Center(child: Text('${item.episode}', style: Type.page.copyWith(color: muted))),
                          ),
                        ),
                        if (w?.resumable ?? false)
                          Positioned(left: 8, right: 8, bottom: 8, child: ProgressLine(w!.fraction, tint: title.tint)),
                      ],
                    ),
                  ),
                  SizedBox(width: context.compact ? 12 : 22),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${item.episode}.  ${item.name ?? 'Episode ${item.episode}'}',
                          style: Type.label.copyWith(fontSize: 17, color: done ? muted : ivory),
                        ),
                        if (item.overview?.isNotEmpty ?? false) ...[
                          const SizedBox(height: 6),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 720),
                            child: Text(item.overview!, maxLines: 2, overflow: TextOverflow.ellipsis, style: Type.small.copyWith(fontSize: 14)),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (item.runtime != null && !context.compact) ...[
                    const SizedBox(width: 20),
                    Text(runtimeText(item.runtime!), style: Type.small),
                  ],
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        DownloadButton(title, item, round: true),
        RoundButton(
          icon: done ? Icons.check_circle : Icons.circle_outlined,
          label: done ? 'Mark as not watched' : 'Mark as watched',
          onPressed: () => library.markWatched(item, !done),
        ),
      ],
    );
  }
}
