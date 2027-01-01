import 'package:material_ui/material_ui.dart' hide Title;

import '../app.dart';
import '../data/models.dart';
import '../data/scanner.dart' show naturalOrder;
import 'cards.dart';
import 'catalogue_panel.dart';
import 'player.dart';
import 'theme.dart';
import 'widgets.dart';

/// The videos as they lie on the server. Built from the library, so it opens at once.
class FoldersPage extends StatelessWidget {
  const FoldersPage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final sources = library.enabledSources.where((s) => s.kind != SourceKind.photos).toList();
      // With a single source there is nothing to choose.
      if (sources.length == 1) return _FolderList(path: sources.single.path, heading: 'Folders', note: sources.single.path);
      return _FolderList(heading: 'Folders', sources: sources);
    },
  );
}

/// One folder, opened on top of the page it came from. Back goes up a level.
class FolderPage extends StatelessWidget {
  const FolderPage(this.path, this.name, {super.key});
  final String path, name;

  @override
  Widget build(BuildContext context) => BackScope(
    child: Scaffold(
      body: AmbientBackground(
        child: Stack(
          children: [
            Positioned.fill(
              child: ListenableBuilder(
                listenable: library,
                builder: (context, _) => _FolderList(path: path, heading: name, opened: true),
              ),
            ),
            Positioned(
              left: context.gutter - 12,
              top: context.topInset + 8,
              child: RoundButton(icon: Icons.arrow_back, label: 'Back', onPressed: () => Navigator.maybePop(context)),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Folder {
  _Folder(this.path, this.name);
  final String path, name;
  int videos = 0, bytes = 0;
  final titles = <Title>{};
}

class _FolderList extends StatelessWidget {
  const _FolderList({this.path, required this.heading, this.note, this.sources = const [], this.opened = false});

  /// Null lists [sources] instead.
  final String? path;
  final String heading;
  final String? note;
  final List<MediaSource> sources;
  final bool opened;

  @override
  Widget build(BuildContext context) {
    final folders = <String, _Folder>{for (final s in sources) s.path: _Folder(s.path, s.path)};
    final files = <(Title, VideoItem, String)>[];

    void count(_Folder f, Title t, VideoItem i) {
      f
        ..videos += 1
        ..bytes += i.size ?? 0
        ..titles.add(t);
    }

    for (final t in library.titles) {
      for (final i in t.items) {
        if (path == null) {
          for (final f in folders.values) {
            if (insideOf(f.path, i.path) != null) count(f, t, i);
          }
          continue;
        }
        final rest = insideOf(path!, i.path);
        if (rest == null) continue;
        final cut = rest.indexOf(RegExp(r'[/\\]'));
        if (cut < 0) {
          files.add((t, i, rest));
        } else {
          final name = rest.substring(0, cut);
          final full = i.path.substring(0, i.path.length - rest.length + cut);
          count(folders[name] ??= _Folder(full, name), t, i);
        }
      }
    }
    final list = folders.values.toList();
    if (path != null) list.sort((a, b) => naturalOrder(a.name, b.name));
    files.sort((a, b) => naturalOrder(a.$3, b.$3));

    return RemoteScroll(builder: (scroll) => CustomScrollView(controller: scroll, 
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(context.gutter, context.navHeight + (opened ? 4 : 24), context.gutter, 18),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(heading, style: opened ? Type.page.copyWith(fontSize: 26, letterSpacing: -.4) : Type.page),
                if (note != null) ...[const SizedBox(height: 6), Text(note!, style: Type.small)],
              ],
            ),
          ),
        ),
        if (list.isEmpty && files.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyNote('No folders yet', 'Add a folder in Settings and its videos show up here.'),
          )
        else
          SliverPadding(
            // Rows carry their own inner margin; their text lines up with the heading.
            padding: EdgeInsets.fromLTRB(context.gutter - 10, 0, context.gutter - 10, 48 + context.bottomInset),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: context.compact ? 2000 : 620,
                crossAxisSpacing: 12,
                mainAxisExtent: 94,
              ),
              itemCount: list.length + files.length,
              itemBuilder: (context, n) => n < list.length
                  ? _FolderRow(list[n], first: opened && n == 0)
                  : _FileRow(files[n - list.length], first: opened && n == 0),
            ),
          ),
      ],
    ));
  }
}

class _FolderRow extends StatelessWidget {
  const _FolderRow(this.folder, {required this.first});
  final _Folder folder;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final lead = folder.titles.where((t) => t.poster != null).firstOrNull;
    return _Row(
      label: 'Folder ${folder.name}',
      autofocus: first,
      tint: lead?.tint,
      onPressed: () => Navigator.push(context, fadeRoute<void>(FolderPage(folder.path, folder.name))),
      picture: Art(lead?.poster, width: 48, fallback: const Icon(Icons.folder_rounded, color: muted, size: 26)),
      name: folder.name,
      icon: Icons.folder_rounded,
      note: [counted(folder.videos, 'video'), if (folder.bytes > 0) sizeText(folder.bytes)].join('  ·  '),
      end: const Padding(
        padding: EdgeInsets.only(left: 8),
        child: Icon(Icons.chevron_right, color: muted, size: 24),
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow(this.file, {required this.first});
  final (Title, VideoItem, String) file;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final (title, item, name) = file;
    final w = library.watched[item.path];
    return Row(
      children: [
        Expanded(
          child: _Row(
            label: 'Play $name',
            autofocus: first,
            tint: title.tint,
            onPressed: () => play(context, title, item),
            picture: VideoArt(
                title.poster,
                path: title.items.first.path,
                width: 48,
                fallback: const Icon(Icons.movie_outlined, color: muted, size: 24),
              ),
            name: name,
            icon: Icons.play_arrow_rounded,
            note: [
              if (item.size != null) sizeText(item.size!),
              if (w?.done ?? false) 'Watched',
              if (w?.resumable ?? false) '${((w!.duration - w.position) / 60).ceil()} min left',
            ].join('  ·  '),
            progress: (w?.resumable ?? false) ? w!.fraction : null,
          ),
        ),
        RoundButton(icon: Icons.info_outline, label: 'About ${title.name}', onPressed: () => openTitle(context, title)),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.label,
    required this.onPressed,
    required this.picture,
    required this.name,
    required this.icon,
    required this.note,
    required this.autofocus,
    this.tint,
    this.progress,
    this.end,
  });
  final String label, name, note;
  final VoidCallback onPressed;
  final Widget picture;
  final IconData icon;
  final bool autofocus;
  final int? tint;
  final double? progress;
  final Widget? end;

  @override
  Widget build(BuildContext context) => Pressable(
    label: label,
    autofocus: autofocus,
    onPressed: onPressed,
    onHighlight: () {
      if (tint != null) ambient.value = tint!;
    },
    builder: (context, lit) => AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: Colors.white.withValues(alpha: lit ? .08 : 0),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 72,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: surface, borderRadius: BorderRadius.circular(5)),
            child: picture,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: Type.label.copyWith(height: 1.25)),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(icon, size: 16, color: muted),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(note, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.small.copyWith(height: 1.2)),
                    ),
                  ],
                ),
                if (progress != null) ...[const SizedBox(height: 6), SizedBox(width: 160, child: ProgressLine(progress!, tint: tint))],
              ],
            ),
          ),
          ?end,
        ],
      ),
    ),
  );
}
