import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import 'browse.dart';
import 'catalogue_panel.dart';
import 'downloads_page.dart';
import 'folders.dart';
import 'home.dart';
import 'photos.dart';
import 'search.dart';
import 'settings.dart';
import 'theme.dart';
import 'widgets.dart';
import 'window_frame.dart';

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  static const _tabs = [
    ('Home', Icons.home_outlined, Icons.home),
    ('Movies', Icons.movie_outlined, Icons.movie),
    ('Series', Icons.live_tv_outlined, Icons.live_tv),
    ('Photos', Icons.photo_outlined, Icons.photo),
    ('Folders', Icons.folder_outlined, Icons.folder),
  ];
  static const _search = 5, _settings = 6, _downloads = 7;
  int _tab = 0;

  // Phones cut connections while the app is in the background.
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(
      onResume: () {
        library.catalogue.wake();
        library.downloads.retryFailed();
      },
    );
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  /// Pages are built on first visit, then stay alive with their scroll position.
  final _seen = {0};

  void _go(int i) => setState(() {
    _tab = i;
    _seen.add(i);
  });

  Widget _page(int i) => switch (i) {
    0 => HomePage(onOpenSettings: () => _go(_settings)),
    1 => const BrowsePage(series: false),
    2 => const BrowsePage(series: true),
    3 => const PhotosPage(),
    4 => const FoldersPage(),
    _search => const SearchPage(),
    _downloads => const DownloadsPage(),
    _ => const SettingsPage(),
  };

  @override
  Widget build(BuildContext context) => PopScope(
    // Back goes to Home first, and only then out of the app.
    canPop: _tab == 0,
    onPopInvokedWithResult: (popped, _) => popped ? null : _go(0),
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () => _go(_search),
        const SingleActivator(LogicalKeyboardKey.f5): library.refresh,
        const SingleActivator(LogicalKeyboardKey.f11): () => setFullscreen(!fullscreen.value),
        const SingleActivator(LogicalKeyboardKey.escape): () => _go(0),
      },
      child: Scaffold(
        body: AmbientBackground(
          child: Stack(
            children: [
              Positioned.fill(
                child: IndexedStack(
                  index: _tab,
                  sizing: StackFit.expand,
                  children: [
                    for (var i = 0; i <= _downloads; i++)
                      if (_seen.contains(i))
                        ExcludeFocus(
                          excluding: i != _tab,
                          child: TickerMode(enabled: i == _tab, child: _page(i)),
                        )
                      else
                        const SizedBox.shrink(),
                  ],
                ),
              ),
              Positioned(top: 0, left: 0, right: 0, height: context.navHeight + 20, child: _nav()),
              if (context.tabs) Positioned(left: 0, right: 0, bottom: 0, child: _tabBar()),
            ],
          ),
        ),
      ),
    ),
  );

  /// Thumb-height navigation for a phone held upright.
  Widget _tabBar() => DecoratedBox(
    decoration: const BoxDecoration(color: Color(0xFF0B0D12)),
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewPaddingOf(context).bottom),
      child: SizedBox(
        height: tabBarHeight,
        child: Row(
          children: [
            for (final (i, (label, icon, filled)) in _tabs.indexed)
              Expanded(
                child: Pressable(
                  label: label,
                  onPressed: () => _go(i),
                  builder: (_, _) => SizedBox.expand(
                    child: ColoredBox(
                      color: Colors.transparent,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(i == _tab ? filled : icon, size: 24, color: i == _tab ? ivory : muted),
                          const SizedBox(height: 4),
                          Text(label, style: Type.small.copyWith(fontSize: 12, height: 1.2, color: i == _tab ? ivory : muted)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _nav() => Stack(
    children: [
      const Positioned.fill(
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xE00B0D12), Color(0x900B0D12), Color(0x000B0D12)],
                stops: [0, .55, 1],
              ),
            ),
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(context.gutter, context.topInset, context.gutter - 10, 0),
        child: SizedBox(
          height: context.navHeight - context.topInset,
          child: Row(
            children: [
              const Text('kodix', style: TextStyle(fontSize: 27, fontWeight: FontWeight.w800, letterSpacing: -1.6, height: 1)),
              if (!context.tabs) ...[
                SizedBox(width: context.gutter * .7),
                for (var i = 0; i < _tabs.length; i++) _NavItem(_tabs[i].$1, i == _tab, () => _go(i)),
              ],
              Expanded(
                child: Align(alignment: Alignment.centerRight, child: _Activity(() => _go(_settings))),
              ),
              const SizedBox(width: 12),
              RoundButton(icon: Icons.download_for_offline_outlined, label: 'Downloads', onPressed: () => _go(_downloads)),
              RoundButton(icon: Icons.search, label: 'Search', onPressed: () => _go(_search)),
              RoundButton(icon: Icons.settings_outlined, label: 'Settings', onPressed: () => _go(_settings)),
            ],
          ),
        ),
      ),
    ],
  );
}

class _NavItem extends StatelessWidget {
  const _NavItem(this.label, this.selected, this.onPressed);
  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Pressable(
    label: label,
    onPressed: onPressed,
    builder: (context, lit) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: AnimatedDefaultTextStyle(
        duration: const Duration(milliseconds: 140),
        style: Type.label.copyWith(fontFamily: 'Segoe UI Variable Display', fontSize: 16, color: selected || lit ? ivory : muted),
        child: Text(label),
      ),
    ),
  );
}

/// Quiet status text; nothing ever blocks browsing. Leads to the controls.
class _Activity extends StatelessWidget {
  const _Activity(this.onPressed);
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([library, updater]),
    builder: (context, _) {
      final work = catalogueText(short: true);
      final text = work.isEmpty && updater.update != null ? 'Update available' : work;
      if (text.isEmpty) return const SizedBox.shrink();
      return Pressable(
        label: text,
        onPressed: onPressed,
        builder: (_, lit) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.small.copyWith(color: lit ? ivory : muted)),
        ),
      );
    },
  );
}
