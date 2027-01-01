import 'package:material_ui/material_ui.dart' hide Title;

import '../app.dart';
import '../data/downloads.dart';
import '../net/device.dart';
import 'cards.dart';
import 'download_button.dart';
import 'player.dart';
import 'theme.dart';
import 'widgets.dart';

/// Downloads as a page of its own, above a title's page.
void openDownloads(BuildContext context) => Navigator.push(
  context,
  fadeRoute<void>(
    BackScope(
      child: Scaffold(
        body: AmbientBackground(
          child: Builder(
            builder: (context) => Stack(
              children: [
                const Positioned.fill(child: DownloadsPage()),
                Positioned(
                  right: context.gutter - 12,
                  top: context.topInset + 8,
                  child: RoundButton(icon: Icons.close, label: 'Back', onPressed: () => Navigator.maybePop(context)),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  ),
);

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  int? _free;
  int _count = -1;

  Future<void> _measure() async {
    try {
      final free = await freeBytes(library.root.path);
      if (mounted && free != _free) setState(() => _free = free);
    } on Exception {
      // Shown without the figure.
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([library.downloads, library.downloads.progress]),
    builder: (context, _) {
      final all = library.downloads.all;
      final done = all.where((d) => d.state == DownloadState.done).length;
      // Measured again whenever something arrives or goes.
      if (all.length * 10000 + done != _count) {
        _count = all.length * 10000 + done;
        _measure();
      }
      final used = all.fold<int>(0, (a, d) => a + d.got);
      return RemoteScroll(
        builder: (scroll) => ListView(
          controller: scroll,
          padding: EdgeInsets.fromLTRB(context.gutter, context.navHeight + 24, context.gutter, 60 + context.bottomInset),
          children: [
            const Text('Downloads', style: Type.page),
            const SizedBox(height: 8),
            Text(
              [if (all.isNotEmpty) '${sizeText(used)} used', if (_free != null) '${sizeText(_free!)} free'].join('  ·  '),
              style: Type.small,
            ),
            const SizedBox(height: 24),
            if (all.isEmpty)
              const Text(
                'Nothing here yet. Open a film or a series and choose Download to watch it away from home.',
                style: Type.body,
              ),
            for (final d in all) _Row(d, key: ValueKey(d.source)),
          ],
        ),
      );
    },
  );
}

class _Row extends StatelessWidget {
  const _Row(this.d, {super.key});
  final Download d;

  Future<void> _delete(BuildContext context) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => ChoiceDialog(
        title: 'Delete the download?',
        body: [Text(d.away
            ? '${d.title.name} is taken off the list. Its file stays on the drive that is not connected.'
            : '${d.title.name} is removed from this device. It stays on the server.', style: Type.body)],
        actions: [
          PillButton(label: 'Keep', primary: true, autofocus: true, onPressed: () => Navigator.pop(context)),
          PillButton(label: 'Delete', icon: Icons.delete_outline, onPressed: () => Navigator.pop(context, true)),
        ],
      ),
    );
    if (yes == true) await library.downloads.remove(d);
  }

  @override
  Widget build(BuildContext context) {
    final t = library.titles.where((x) => x.id == d.title.id).firstOrNull ?? d.title;
    final note = d.away ? 'Drive not connected' : switch (d.state) {
      DownloadState.done => sizeText(d.size),
      DownloadState.waiting => 'Waiting  ·  ${sizeText(d.size)}',
      DownloadState.loading => '${sizeText(d.got)} of ${sizeText(d.size)}',
      DownloadState.paused => 'Paused  ·  ${sizeText(d.got)} of ${sizeText(d.size)}',
      DownloadState.failed => d.problem ?? 'Failed',
    };
    final width = context.compact ? 64.0 : 92.0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Row(
        children: [
          Expanded(
            child: Pressable(
              label: '${d.title.name}, $note',
              onPressed: () => d.state == DownloadState.done && !d.away ? play(context, t, d.item) : openTitle(context, t),
              builder: (context, lit) => Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: Colors.white.withValues(alpha: lit ? .08 : 0),
                ),
                child: Row(
                  children: [
                    Container(
                      width: width,
                      height: width * 1.5,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(6)),
                      child: VideoArt(t.poster, path: t.items.first.path, width: width, fallback: TitlePlate(t, size: 12)),
                    ),
                    SizedBox(width: context.compact ? 12 : 20),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(t.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: Type.label.copyWith(fontSize: 17)),
                          if (d.item.isEpisode) Text([d.item.code, ?d.item.name].join('  ·  '), style: Type.small),
                          const SizedBox(height: 6),
                          Text(note, style: Type.small.copyWith(color: d.state == DownloadState.failed ? warning : muted)),
                          if (d.state != DownloadState.done) ...[
                            const SizedBox(height: 8),
                            SizedBox(width: 260, child: ProgressLine(d.fraction, tint: t.tint)),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (d.away)
            const SizedBox.shrink()
          else if (d.state == DownloadState.done)
            RoundButton(icon: Icons.play_arrow_rounded, label: 'Play', onPressed: () => play(context, t, d.item))
          else if (d.state == DownloadState.loading || d.state == DownloadState.waiting)
            RoundButton(icon: Icons.pause, label: 'Pause', onPressed: () => library.downloads.pause(d))
          else
            RoundButton(icon: Icons.refresh, label: 'Resume', onPressed: () => library.downloads.resume(d)),
          RoundButton(icon: Icons.delete_outline, label: 'Delete', onPressed: () => _delete(context)),
        ],
      ),
    );
  }
}
