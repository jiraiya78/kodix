import 'package:material_ui/material_ui.dart' hide Title;

import '../app.dart';
import '../data/models.dart';
import 'detail.dart';
import 'player.dart';
import 'theme.dart';
import 'widgets.dart';

void openTitle(BuildContext context, Title t) => Navigator.push(context, fadeRoute<void>(DetailPage(t)));

class PosterCard extends StatelessWidget {
  const PosterCard(this.title, {super.key, this.width = 172});
  final Title title;
  final double width;
  static double heightFor(double width) => width * 1.5 + 34;

  @override
  Widget build(BuildContext context) => Pressable(
    label: title.name,
    onPressed: () => openTitle(context, title),
    onHighlight: () {
      if (title.tint != null) ambient.value = title.tint!;
    },
    builder: (context, lit) => SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AnimatedScale(
            scale: lit ? 1.045 : 1,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: width,
              height: width * 1.5,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(8),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: lit ? .55 : .25),
                    blurRadius: lit ? 28 : 10,
                    offset: Offset(0, lit ? 14 : 4),
                  ),
                ],
              ),
              child: VideoArt(
                title.poster,
                path: title.items.first.path,
                width: width,
                fallback: TitlePlate(title, size: width < 130 ? 15 : 20),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            title.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Type.small.copyWith(color: lit ? ivory : muted, height: 1.2),
          ),
        ],
      ),
    ),
  );
}

/// Wide card that goes straight back to where you stopped.
class ContinueCard extends StatelessWidget {
  const ContinueCard(this.title, {super.key, this.width = 320});
  final Title title;
  final double width;
  static double heightFor(double width) => width * 9 / 16 + 34;

  @override
  Widget build(BuildContext context) {
    final item = library.nextUp(title);
    final w = library.watched[item.path];
    final left = w == null || w.done ? null : ((w.duration - w.position) / 60).ceil();
    final note = [if (item.isEpisode) item.code, if (left != null) '$left min left' else 'Next episode'].join('  ·  ');
    return Pressable(
      label: 'Continue ${title.name}, $note',
      onPressed: () => play(context, title, item),
      onHighlight: () {
        if (title.tint != null) ambient.value = title.tint!;
        streams.prefetch(library.downloads.sourceOf(item.path));
      },
      builder: (context, lit) => SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AnimatedScale(
              scale: lit ? 1.03 : 1,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              child: Container(
                width: width,
                height: width * 9 / 16,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(8)),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // An episode's own frame says more than the show's backdrop.
                    VideoArt(
                      item.still ?? (item.isEpisode ? null : title.backdrop),
                      path: item.path,
                      width: width,
                      fallback: Art(title.backdrop, width: width, fallback: TitlePlate(title, size: 24)),
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xC0000000)],
                          stops: [.45, 1],
                        ),
                      ),
                    ),
                    AnimatedOpacity(
                      opacity: lit ? 1 : 0,
                      duration: const Duration(milliseconds: 160),
                      child: const Center(
                        child: CircleAvatar(
                          radius: 26,
                          backgroundColor: ivory,
                          child: Icon(Icons.play_arrow_rounded, color: ink, size: 34),
                        ),
                      ),
                    ),
                    if (w != null && !w.done)
                      Positioned(left: 14, right: 14, bottom: 12, child: ProgressLine(w.fraction, tint: title.tint)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Flexible(
                  child: Text(
                    title.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.small.copyWith(color: ivory, height: 1.2),
                  ),
                ),
                const SizedBox(width: 10),
                Text(note, style: Type.small.copyWith(height: 1.2)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Horizontal shelf with paging arrows for the mouse.
class Shelf extends StatefulWidget {
  const Shelf({super.key, required this.title, required this.height, required this.count, required this.builder});
  final String title;
  final double height;
  final int count;
  final Widget Function(BuildContext, int) builder;

  @override
  State<Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<Shelf> {
  final _scroll = ScrollController();
  bool _hover = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _page(int dir) => _scroll.animateTo(
    (_scroll.offset + dir * _scroll.position.viewportDimension * .8).clamp(0, _scroll.position.maxScrollExtent),
    duration: const Duration(milliseconds: 420),
    curve: Curves.easeOutCubic,
  );

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hover = true),
    onExit: (_) => setState(() => _hover = false),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(context.gutter, 0, context.gutter - 12, 0),
          child: SizedBox(
            height: 40,
            child: Row(
              children: [
                Text(widget.title, style: Type.row),
                const Spacer(),
                ExcludeFocus(
                  child: AnimatedOpacity(
                    opacity: _hover ? 1 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: Row(
                      children: [
                        RoundButton(icon: Icons.chevron_left, label: 'Back', size: 38, onPressed: () => _page(-1)),
                        RoundButton(icon: Icons.chevron_right, label: 'More', size: 38, onPressed: () => _page(1)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: widget.height,
          child: ListView.separated(
            controller: _scroll,
            clipBehavior: Clip.none,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: context.gutter),
            itemCount: widget.count,
            separatorBuilder: (_, _) => SizedBox(width: context.compact ? 10 : 16),
            itemBuilder: widget.builder,
          ),
        ),
        const SizedBox(height: 26),
      ],
    ),
  );
}
