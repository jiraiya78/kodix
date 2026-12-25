import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:window_manager/legacy.dart';

import '../app.dart';
import 'theme.dart';

Future<void> setFullscreen(bool on) async {
  fullscreen.value = on;
  if (Platform.isWindows) await windowManager.setFullScreen(on);
}

/// Replaces the Windows title bar with a see-through strip.
class WindowFrame extends StatelessWidget {
  const WindowFrame({super.key, required this.child});
  static const height = 32.0;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!Platform.isWindows) return child;
    return Stack(
      children: [
        Positioned.fill(child: child),
        ListenableBuilder(
          listenable: Listenable.merge([fullscreen, chromeVisible]),
          builder: (context, _) => fullscreen.value || !chromeVisible.value
              ? const SizedBox.shrink()
              : const Positioned(top: 0, left: 0, right: 0, height: height, child: _Caption()),
        ),
      ],
    );
  }
}

class _Caption extends StatelessWidget {
  const _Caption();

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: Row(
      children: [
        // Not const: the compiler sometimes rejects this package's constructor as one.
        // ignore: prefer_const_constructors
        Expanded(child: DragToMoveArea(child: SizedBox.expand())),
        _CaptionButton(Icons.remove, 'Minimize', windowManager.minimize),
        _CaptionButton(Icons.crop_square, 'Maximize', () async {
          await windowManager.isMaximized() ? await windowManager.unmaximize() : await windowManager.maximize();
        }),
        _CaptionButton(Icons.close, 'Close', windowManager.close, hover: const Color(0xFFC42B1C)),
      ],
    ),
  );
}

class _CaptionButton extends StatelessWidget {
  const _CaptionButton(this.icon, this.label, this.onTap, {this.hover});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? hover;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: InkWell(
      canRequestFocus: false,
      onTap: onTap,
      hoverColor: hover ?? Colors.white.withValues(alpha: .1),
      child: SizedBox(width: 46, height: WindowFrame.height, child: Icon(icon, size: 15, color: ivory)),
    ),
  );
}
