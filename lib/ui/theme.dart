import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

const ink = Color(0xFF0B0D12);
const surface = Color(0xFF171A21);
const ivory = Color(0xFFF4F1EA);
const muted = Color(0xFFA6A8B0);
const warning = Color(0xFFFFB4A2);

/// Marks what a remote or the keyboard is on. Used for nothing else, so it can't be missed.
const focusColor = Color(0xFFFFB81C);

/// Measurements that follow the window: phone, tablet, TV or PC.
extension Room on BuildContext {
  double get _width => MediaQuery.sizeOf(this).width;

  /// A phone held upright.
  bool get compact => _width < 600;

  /// Navigation at the bottom; five names no longer fit beside the logo.
  bool get tabs => _width < 740;

  /// A phone on its side, or a TV: little height to spend.
  bool get low => MediaQuery.sizeOf(this).height < 600;
  double get gutter => _width < 600 ? 20 : _width < 900 ? 36 : 56;

  /// Below the Windows caption strip or the Android status bar.
  double get topInset => max(Platform.isWindows ? 32.0 : 0.0, MediaQuery.viewPaddingOf(this).top);

  /// Height of the top navigation, including [topInset].
  double get navHeight => topInset + (compact ? 56 : 64);

  /// Room to leave under scrolling pages, for the tab bar and system bar.
  double get bottomInset => MediaQuery.viewPaddingOf(this).bottom + (tabs ? tabBarHeight : 0);
}

const tabBarHeight = 64.0;

ThemeData kodixTheme() {
  const font = 'Segoe UI Variable Display';
  final base = ThemeData(
    brightness: Brightness.dark,
    fontFamily: font,
    fontFamilyFallback: const ['Segoe UI', 'Roboto'],
    scaffoldBackgroundColor: ink,
    colorScheme: const ColorScheme.dark(primary: ivory, onPrimary: ink, surface: surface, onSurface: ivory),
    splashFactory: NoSplash.splashFactory,
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: ivory, displayColor: ivory),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white.withValues(alpha: .06),
      hintStyle: const TextStyle(color: muted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: focusColor, width: 3),
      ),
    ),
  );
}

class Type {
  static const hero = TextStyle(fontSize: 60, height: 1.02, fontWeight: FontWeight.w700, letterSpacing: -1.8);
  static const page = TextStyle(fontSize: 34, height: 1.1, fontWeight: FontWeight.w600, letterSpacing: -.7);
  static const row = TextStyle(fontSize: 20, fontWeight: FontWeight.w600, letterSpacing: -.2);
  static const body = TextStyle(fontSize: 16, height: 1.5, color: Color(0xFFD9D8D4));
  static const label = TextStyle(fontSize: 14, fontWeight: FontWeight.w600);
  static const small = TextStyle(fontSize: 13, height: 1.4, color: muted);
}

/// Artwork colour as a dark wall behind the interface.
Color wall(int tint) {
  final h = HSLColor.fromColor(Color(tint));
  return h.withSaturation((h.saturation * .75).clamp(0, .5)).withLightness(.15).toColor();
}

/// The same colour bright enough for progress bars.
Color glow(int? tint) {
  if (tint == null) return ivory;
  final h = HSLColor.fromColor(Color(tint));
  if (h.saturation < .12) return ivory;
  return h.withSaturation(h.saturation.clamp(.55, .85)).withLightness(.68).toColor();
}

class KodixScroll extends MaterialScrollBehavior {
  const KodixScroll();
  @override
  Set<PointerDeviceKind> get dragDevices => {...PointerDeviceKind.values};
  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) =>
      details.direction == AxisDirection.down ? super.buildScrollbar(context, child, details) : child;
}

String runtimeText(int minutes) => minutes < 60 ? '$minutes min' : '${minutes ~/ 60} h ${minutes % 60} min';

String clock(Duration d) {
  final m = (d.inMinutes % 60).toString(), s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return d.inHours > 0 ? '${d.inHours}:${m.padLeft(2, '0')}:$s' : '$m:$s';
}
