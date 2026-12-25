import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/app.dart' as app;
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/net/stream_server.dart';
import 'package:kodix/ui/player.dart';
import 'package:kodix/ui/theme.dart';
import 'package:kodix/ui/widgets.dart';
import 'package:material_ui/material_ui.dart' hide Title;
import 'package:media_kit/media_kit.dart';

final _engine = File('build/windows/x64/runner/Release/libmpv-2.dll').absolute;

/// The real player page with real pointer events. Needs a Windows build for its engine file.
void main() {
  testWidgets('the subtitle menu closes with its button, a click beside it, and Escape', (tester) async {
    tester.view
      ..physicalSize = const Size(1440, 860)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.alexmercerind/media_kit_video'),
      (_) async => null,
    );
    MediaKit.ensureInitialized(libmpv: _engine.path);
    await tester.runAsync(() async => app.streams = await StreamServer.start());
    app.library = Library(Directory.systemTemp.createTempSync('kodix_player'));
    final item = VideoItem(path: r'C:\no-such-film.mkv');
    final film = Title(id: 'm:x', isSeries: false, name: 'A Film', items: [item]);
    await tester.pumpWidget(MaterialApp(theme: kodixTheme(), home: PlayerPage(title: film, item: item)));

    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Finder button(String label) => find.byWidgetPredicate((w) => w is Pressable && w.label == label);
    bool open() => tester.getTopLeft(button('Close')).dx < 1440;

    await settle();
    expect(open(), isFalse);
    for (final close in <Future<void> Function()>[
      () => tester.tap(button('Close')),
      () => tester.tapAt(const Offset(500, 300)),
      () => tester.sendKeyEvent(LogicalKeyboardKey.escape),
    ]) {
      await tester.tap(button('Audio and subtitles'));
      await settle();
      expect(open(), isTrue);
      await close();
      await settle();
      expect(open(), isFalse);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pump(const Duration(minutes: 2));
  }, skip: !_engine.existsSync());
}
