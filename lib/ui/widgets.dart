import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Title;

import '../app.dart';
import '../data/thumbnails.dart';
import '../data/models.dart';
import 'theme.dart';

/// Room colour that follows the artwork in view.
class AmbientBackground extends StatelessWidget {
  const AmbientBackground({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: ambient,
    child: child,
    builder: (context, tint, child) => TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: wall(tint)),
      duration: const Duration(milliseconds: 900),
      curve: Curves.easeOut,
      child: child,
      builder: (context, color, child) => DecoratedBox(
        decoration: BoxDecoration(
          color: ink,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [color!, Color.lerp(color, ink, .72)!, ink],
            stops: const [0, .55, 1],
          ),
        ),
        child: child,
      ),
    ),
  );
}

/// Anything that can be clicked, tapped or picked with arrow keys / a remote.
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.onPressed,
    required this.builder,
    required this.label,
    this.autofocus = false,
    this.onHighlight,
    this.onFocus,
    this.focusNode,
    this.radius = 8,
  });
  final VoidCallback onPressed;
  final Widget Function(BuildContext context, bool lit) builder;
  final String label;
  final bool autofocus;

  /// Called after the pointer or focus has rested here briefly.
  final VoidCallback? onHighlight;

  /// Replaces the default of scrolling this into the middle of the view.
  final VoidCallback? onFocus;
  final FocusNode? focusNode;
  final double radius;

  /// Whether the button around [context] has the remote's or keyboard's focus.
  static bool focused(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_Focused>()?.focused ?? false;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _hover = false, _focus = false;
  Timer? _rest;

  void _changed() {
    _rest?.cancel();
    if ((_hover || _focus) && widget.onHighlight != null) {
      _rest = Timer(const Duration(milliseconds: 260), widget.onHighlight!);
    }
  }

  @override
  void dispose() {
    _rest?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.label,
    child: FocusableActionDetector(
      autofocus: widget.autofocus,
      focusNode: widget.focusNode,
      mouseCursor: SystemMouseCursors.click,
      actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onPressed())},
      onShowHoverHighlight: (v) => setState(() {
        _hover = v;
        _changed();
      }),
      onShowFocusHighlight: (v) {
        setState(() {
          _focus = v;
          _changed();
        });
        if (v && widget.onFocus != null) {
          widget.onFocus!();
        } else if (v) {
          Scrollable.ensureVisible(
            context,
            alignment: .5,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
          );
        }
      },
      child: GestureDetector(
        onTap: widget.onPressed,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.radius),
            border: _focus ? Border.all(color: focusColor, width: 3.5, strokeAlign: BorderSide.strokeAlignOutside) : null,
          ),
          child: _Focused(
            focused: _focus,
            child: Builder(builder: (context) => widget.builder(context, _hover || _focus)),
          ),
        ),
      ),
    ),
  );
}

class _Focused extends InheritedWidget {
  const _Focused({required this.focused, required super.child});
  final bool focused;

  @override
  bool updateShouldNotify(_Focused old) => old.focused != focused;
}

class PillButton extends StatelessWidget {
  const PillButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = false,
    this.autofocus = false,
    this.onFocus,
  });
  final String label;
  final IconData? icon;
  final VoidCallback onPressed;
  final bool primary, autofocus;
  final VoidCallback? onFocus;

  @override
  Widget build(BuildContext context) => Pressable(
    label: label,
    autofocus: autofocus,
    onFocus: onFocus,
    onPressed: onPressed,
    builder: (context, lit) {
      final focus = Pressable.focused(context);
      final fg = primary || focus ? ink : ivory;
      return AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        height: 48,
        padding: EdgeInsets.only(left: icon == null ? 22 : 16, right: 22),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: focus
              ? focusColor
              : primary
              ? (lit ? Colors.white : ivory)
              : Colors.white.withValues(alpha: lit ? .22 : .12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[Icon(icon, color: fg, size: 24), const SizedBox(width: 8)],
            Text(label, style: Type.label.copyWith(color: fg, fontSize: 15)),
          ],
        ),
      );
    },
  );
}

class RoundButton extends StatelessWidget {
  const RoundButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.size = 44,
    this.focusNode,
    this.autofocus = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final double size;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    excludeFromSemantics: true,
    child: Pressable(
      label: label,
      focusNode: focusNode,
      autofocus: autofocus,
      radius: size / 2,
      onPressed: onPressed,
      builder: (context, lit) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Pressable.focused(context) ? focusColor : Colors.white.withValues(alpha: lit ? .2 : 0),
        ),
        child: Icon(icon, color: Pressable.focused(context) ? ink : ivory, size: size * .55),
      ),
    ),
  );
}

class Choice extends StatelessWidget {
  const Choice({super.key, required this.label, required this.selected, required this.onPressed});
  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Pressable(
    label: label,
    onPressed: onPressed,
    builder: (context, lit) => AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: Pressable.focused(context)
            ? focusColor
            : selected
            ? ivory
            : Colors.white.withValues(alpha: lit ? .16 : .07),
      ),
      child: Text(label, style: Type.label.copyWith(color: selected || Pressable.focused(context) ? ink : ivory)),
    ),
  );
}

/// Cached artwork, decoded at the size it is shown.
class Art extends StatelessWidget {
  const Art(
    this.name, {
    super.key,
    required this.width,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.fallback,
  });
  final String? name;
  final double width;
  final BoxFit fit;
  final Alignment alignment;
  final Widget? fallback;

  @override
  Widget build(BuildContext context) {
    if (name == null) return fallback ?? const SizedBox.shrink();
    return FileArt(library.art(name!), width: width, fit: fit, alignment: alignment, fallback: fallback);
  }
}

/// [name] from the artwork cache, or else a frame of the video at [path].
class VideoArt extends StatefulWidget {
  const VideoArt(
    this.name, {
    super.key,
    required this.path,
    required this.width,
    this.alignment = Alignment.center,
    this.fallback,
  });
  final String? name;
  final String path;
  final double width;
  final Alignment alignment;
  final Widget? fallback;

  @override
  State<VideoArt> createState() => _VideoArtState();
}

class _VideoArtState extends State<VideoArt> {
  @override
  Widget build(BuildContext context) {
    final name = widget.name;
    // A name whose picture is gone counts as no artwork.
    if (thumbnails == null || name != null && library.art(name).existsSync()) {
      return Art(name, width: widget.width, alignment: widget.alignment, fallback: widget.fallback);
    }
    return FutureBuilder<File?>(
      key: ValueKey(widget.path),
      // Asked again on every build: one that failed is retried by the next file check.
      future: thumbnails!.of(widget.path),
      builder: (context, made) => made.data == null
          ? widget.fallback ?? const SizedBox.shrink()
          : FileArt(made.data!, width: widget.width, alignment: widget.alignment, fallback: widget.fallback),
    );
  }
}

class FileArt extends StatelessWidget {
  const FileArt(
    this.file, {
    super.key,
    required this.width,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.fallback,
  });
  final File file;
  final double width;
  final BoxFit fit;
  final Alignment alignment;
  final Widget? fallback;

  @override
  Widget build(BuildContext context) => Image(
    image: ResizeImage(
      FileImage(file),
      width: (width * MediaQuery.devicePixelRatioOf(context)).round(),
      policy: ResizeImagePolicy.fit,
    ),
    fit: fit,
    alignment: alignment,
    gaplessPlayback: true,
    excludeFromSemantics: true,
    filterQuality: FilterQuality.medium,
    errorBuilder: (_, _, _) => fallback ?? const SizedBox.shrink(),
    frameBuilder: (_, child, frame, sync) =>
        sync ? child : AnimatedOpacity(opacity: frame == null ? 0 : 1, duration: const Duration(milliseconds: 220), child: child),
  );
}

/// Stand-in poster: the title itself, set on a colour of its own.
class TitlePlate extends StatelessWidget {
  const TitlePlate(this.title, {super.key, this.size = 20});
  final Title title;
  final double size;

  @override
  Widget build(BuildContext context) {
    final hue = (title.id.hashCode % 360).abs().toDouble();
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [HSLColor.fromAHSL(1, hue, .34, .34).toColor(), HSLColor.fromAHSL(1, (hue + 40) % 360, .4, .12).toColor()],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Flexible(
              child: Text(
                title.name,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: size, height: 1.1, fontWeight: FontWeight.w700, letterSpacing: -.4),
              ),
            ),
            if (title.year != null) Text('${title.year}', style: Type.small.copyWith(color: ivory.withValues(alpha: .7))),
          ],
        ),
      ),
    );
  }
}

class ProgressLine extends StatelessWidget {
  const ProgressLine(this.value, {super.key, this.tint});
  final double value;
  final int? tint;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(2),
    child: SizedBox(
      height: 4,
      child: ColoredBox(
        color: Colors.white.withValues(alpha: .28),
        child: FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: value.clamp(0, 1),
          child: ColoredBox(color: glow(tint)),
        ),
      ),
    ),
  );
}

/// Title artwork when we have it, type when we don't.
class TitleLogo extends StatelessWidget {
  const TitleLogo(this.title, {super.key, this.maxWidth = 460, this.maxHeight = 150, this.style = Type.hero});
  final Title title;
  final double maxWidth, maxHeight;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final small = context.compact || context.low;
    final text = Text(
      title.name,
      maxLines: context.compact
          ? 3
          : MediaQuery.sizeOf(context).height < 500
          ? 1
          : 2,
      overflow: TextOverflow.ellipsis,
      style: small ? style.copyWith(fontSize: style.fontSize! * .62, letterSpacing: -.8) : style,
    );
    if (title.logo == null) return ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth * 1.5), child: text);
    return Semantics(
      label: title.name,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: small ? 260 : maxWidth, maxHeight: small ? 96 : maxHeight),
        child: Art(title.logo, width: maxWidth, fit: BoxFit.contain, alignment: Alignment.bottomLeft, fallback: text),
      ),
    );
  }
}

class MetaLine extends StatelessWidget {
  const MetaLine(this.title, {super.key});
  final Title title;

  @override
  Widget build(BuildContext context) {
    final t = title;
    final seasons = t.seasons.where((s) => s != 0).length;
    final facts = [
      if (t.year != null) '${t.year}',
      if (t.isSeries) seasons == 1 ? '${t.items.length} episodes' : '$seasons seasons',
      if (!t.isSeries && t.runtime != null) runtimeText(t.runtime!),
      if (t.certification?.isNotEmpty ?? false) t.certification!,
      ...t.genres.take(3),
    ];
    return Wrap(
      spacing: 14,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if ((t.rating ?? 0) > 0)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.star_rounded, size: 18, color: glow(t.tint)),
              const SizedBox(width: 4),
              Text(t.rating!.toStringAsFixed(1), style: Type.label),
            ],
          ),
        for (final f in facts)
          Text(
            f,
            style: Type.label.copyWith(fontWeight: FontWeight.w500, color: const Color(0xFFD9D8D4)),
          ),
      ],
    );
  }
}

/// Backdrop that sharpens to full resolution once it is on screen.
class Backdrop extends StatelessWidget {
  const Backdrop(this.title, {super.key});
  final Title title;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (title.backdrop == null && (thumbnails == null || title.items.isEmpty)) return const SizedBox.expand();
    return Stack(
      fit: StackFit.expand,
      children: [
        VideoArt(title.backdrop, path: title.items.first.path, width: width, alignment: Alignment.topCenter),
        FutureBuilder(
          future: library.sharpBackdrop(title),
          builder: (_, s) =>
              s.data == null ? const SizedBox.shrink() : FileArt(s.data!, width: width, alignment: Alignment.topCenter),
        ),
      ],
    );
  }
}

/// Escape and the mouse back button leave the page. Android's Back does so by itself.
class BackScope extends StatelessWidget {
  const BackScope({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.maybePop(context),
      const SingleActivator(LogicalKeyboardKey.browserBack): () => Navigator.maybePop(context),
    },
    child: Listener(
      onPointerDown: (e) {
        if (e.buttons == 8) Navigator.maybePop(context);
      },
      child: FocusScope(autofocus: true, child: child),
    ),
  );
}

Route<T> fadeRoute<T>(Widget page) => PageRouteBuilder(
  transitionDuration: const Duration(milliseconds: 260),
  reverseTransitionDuration: const Duration(milliseconds: 180),
  pageBuilder: (_, _, _) => page,
  transitionsBuilder: (_, a, _, child) => FadeTransition(
    opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
    child: ScaleTransition(
      scale: Tween(begin: 1.02, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
      child: child,
    ),
  ),
);

/// The arrows on a scrolling page.
///
/// Focus alone only stops at buttons, and leaves for the menu while the page is
/// still scrolled. Here the page scrolls when the next button is out of sight or
/// there is none, so everything can be read, right up to the first line. At the
/// bottom and at the ends of a row the focus stays where it is.
class RemoteScroll extends StatefulWidget {
  const RemoteScroll({super.key, required this.builder, this.controller});

  /// Given by pages that move the view themselves.
  final ScrollController? controller;

  /// Builds the page around the controller of its scrolling view.
  final Widget Function(ScrollController scroll) builder;

  @override
  State<RemoteScroll> createState() => _RemoteScrollState();
}

class _RemoteScrollState extends State<RemoteScroll> {
  final _node = FocusNode(canRequestFocus: false, skipTraversal: true, debugLabel: 'RemoteScroll');
  late final ScrollController _scroll = widget.controller ?? ScrollController();

  @override
  void dispose() {
    _node.dispose();
    if (widget.controller == null) _scroll.dispose();
    super.dispose();
  }

  /// True when the press has been dealt with.
  bool move(TraversalDirection way) {
    final now = FocusManager.instance.primaryFocus;
    if (now == null || !_scroll.hasClients) return false;
    if (way == TraversalDirection.left || way == TraversalDirection.right) {
      // A text field needs these for its cursor.
      if (now.context?.findAncestorStateOfType<EditableTextState>() != null) return false;
      final left = way == TraversalDirection.left;
      // Something beside it in the same row: the usual rules find it.
      return !_node.traversalDescendants.any(
        (n) =>
            n != now &&
            n.rect.top < now.rect.bottom &&
            n.rect.bottom > now.rect.top &&
            (left ? n.rect.center.dx < now.rect.left : n.rect.center.dx > now.rect.right),
      );
    }
    final up = way == TraversalDirection.up, view = _scroll.position;
    final box = context.findRenderObject()! as RenderBox;
    final top = box.localToGlobal(Offset.zero).dy, seen = (top + context.navHeight, top + box.size.height - context.bottomInset);
    double gap(FocusNode n) => up ? now.rect.top - n.rect.bottom : n.rect.top - now.rect.bottom;
    final ahead = [
      for (final n in _node.traversalDescendants)
        if (n != now && gap(n) >= -4) n,
    ];
    if (ahead.isNotEmpty) {
      final nearest = ahead.map(gap).reduce(min);
      final row = ahead.where((n) => gap(n) < nearest + 12);
      final next = row.reduce(
        (a, b) => (a.rect.center.dx - now.rect.center.dx).abs() <= (b.rect.center.dx - now.rect.center.dx).abs() ? a : b,
      );
      final hidden = up ? seen.$1 - next.rect.top : next.rect.bottom - seen.$2;
      if (hidden < (seen.$2 - seen.$1) * .4) {
        next.requestFocus();
        Scrollable.ensureVisible(
          next.context!,
          alignment: .5,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
        return true;
      }
    }
    final end = up ? view.minScrollExtent : view.maxScrollExtent;
    // Nothing further: stay. Only at the very top does up go on to the menu.
    if ((view.pixels - end).abs() < 1) return !up || ahead.isNotEmpty;
    final step = (seen.$2 - seen.$1) * .6;
    view.animateTo(
      (view.pixels + (up ? -step : step)).clamp(view.minScrollExtent, view.maxScrollExtent),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
    return true;
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _node,
    onKeyEvent: (_, e) {
      if (e is KeyUpEvent) return KeyEventResult.ignored;
      final way = switch (e.logicalKey) {
        LogicalKeyboardKey.arrowUp => TraversalDirection.up,
        LogicalKeyboardKey.arrowDown => TraversalDirection.down,
        LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
        LogicalKeyboardKey.arrowRight => TraversalDirection.right,
        _ => null,
      };
      return way != null && move(way) ? KeyEventResult.handled : KeyEventResult.ignored;
    },
    child: widget.builder(_scroll),
  );
}

/// Lets a TV remote or the arrow keys leave a text field, which otherwise keeps them.
class FieldKeys extends StatelessWidget {
  const FieldKeys({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      for (final (key, way) in [
        (LogicalKeyboardKey.arrowUp, TraversalDirection.up),
        (LogicalKeyboardKey.arrowDown, TraversalDirection.down),
      ])
        SingleActivator(key): () {
          if (context.findAncestorStateOfType<_RemoteScrollState>()?.move(way) ?? false) return;
          FocusManager.instance.primaryFocus?.focusInDirection(way);
        },
    },
    child: child,
  );
}

class EmptyNote extends StatelessWidget {
  const EmptyNote(this.title, this.body, {super.key, this.action});
  final String title, body;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: Type.row, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(body, style: Type.small, textAlign: TextAlign.center),
          if (action != null) ...[const SizedBox(height: 20), action!],
        ],
      ),
    ),
  );
}

/// Shows where the remote is. Flutter takes keys that some boxes send as coming
/// from an on-screen keyboard, and then draws no focus at all.
void showRemoteFocus() {
  final keys = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.select,
  };
  HardwareKeyboard.instance.addHandler((event) {
    if (keys.contains(event.logicalKey)) {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    }
    return false;
  });
  // A finger takes over again.
  GestureBinding.instance.pointerRouter.addGlobalRoute((event) {
    if (event is PointerDownEvent && event.kind == PointerDeviceKind.touch) {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
    }
  });
}
