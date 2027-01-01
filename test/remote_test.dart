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

/// The label of the button the remote is on.
String? _on() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Pressable>()?.label;

void main() {
  testWidgets('a page neither wraps round nor jumps rows, and scrolls on past the last button', (tester) async {
    tester.view
      ..physicalSize = const Size(960, 540)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final scroll = ScrollController();
    await tester.pumpWidget(
      MaterialApp(
        theme: kodixTheme(),
        home: Scaffold(
          body: RemoteScroll(
            controller: scroll,
            builder: (controller) => ListView(
              controller: controller,
              children: [
                const SizedBox(height: 500, child: Text('read me first')),
                Row(
                  children: [
                    PillButton(label: 'One', autofocus: true, onPressed: () {}),
                    PillButton(label: 'Two', onPressed: () {}),
                  ],
                ),
                const SizedBox(height: 20),
                Align(alignment: Alignment.centerLeft, child: PillButton(label: 'Last', onPressed: () {})),
                const SizedBox(height: 500, child: Text('and more to read')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> press(LogicalKeyboardKey key, [int times = 1]) async {
      for (var i = 0; i < times; i++) {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }
    }

    scroll.jumpTo(300);
    await tester.pumpAndSettle();
    expect(_on(), 'One');
    await press(LogicalKeyboardKey.arrowRight);
    expect(_on(), 'Two');
    await press(LogicalKeyboardKey.arrowRight, 3);
    expect(_on(), 'Two', reason: 'the end of a row is the end');
    await press(LogicalKeyboardKey.arrowDown);
    expect(_on(), 'Last');
    await press(LogicalKeyboardKey.arrowDown, 8);
    expect(_on(), 'Last');
    expect(scroll.offset, scroll.position.maxScrollExtent, reason: 'the rest of the page can still be read');
    await press(LogicalKeyboardKey.arrowUp, 12);
    expect(_on(), 'One');
    expect(scroll.offset, 0);
  });

  testWidgets('a remote reaches the audio and subtitle button while a film plays', (tester) async {
    tester.view
      ..physicalSize = const Size(960, 540)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('com.alexmercerind/media_kit_video'),
      (_) async => null,
    );
    MediaKit.ensureInitialized(libmpv: _engine.path);
    await tester.runAsync(() async => app.streams = await StreamServer.start());
    app.library = Library(Directory.systemTemp.createTempSync('kodix_remote'));
    final item = VideoItem(path: r'C:\no-such-film.mkv');
    final film = Title(id: 'm:x', isSeries: false, name: 'A Film', items: [item]);
    await tester.pumpWidget(MaterialApp(theme: kodixTheme(), home: PlayerPage(title: film, item: item, remote: true)));

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    bool open() => tester.getTopLeft(find.byWidgetPredicate((w) => w is Pressable && w.label == 'Close')).dx < 960;

    await tester.pump(const Duration(milliseconds: 400));
    await press(LogicalKeyboardKey.select);
    expect(_on(), anyOf('Play', 'Pause'), reason: 'OK on the film leads to the buttons');
    final walked = <String?>[];
    for (var i = 0; i < 6 && _on() != 'Audio and subtitles'; i++) {
      await press(LogicalKeyboardKey.arrowRight);
      walked.add(_on());
    }
    expect(_on(), 'Audio and subtitles', reason: '$walked');
    await press(LogicalKeyboardKey.select);
    expect(open(), isTrue);
    expect(find.text('Subtitles'), findsOneWidget);
    expect(find.text('Loudness'), findsNothing);
    await press(LogicalKeyboardKey.escape);
    await press(LogicalKeyboardKey.select);
    await press(LogicalKeyboardKey.select);
    for (var i = 0; i < 6 && _on() != 'Playback settings'; i++) {
      await press(LogicalKeyboardKey.arrowRight);
    }
    expect(_on(), 'Playback settings', reason: 'it sits beside the subtitle button');
    await press(LogicalKeyboardKey.select);
    expect(open(), isTrue);
    expect(find.text('Loudness'), findsOneWidget);
    expect(find.text('Subtitles'), findsNothing);
    await press(LogicalKeyboardKey.escape);
    expect(open(), isFalse);
    await press(LogicalKeyboardKey.contextMenu);
    expect(open(), isTrue, reason: 'the menu key opens it at once');
    await press(LogicalKeyboardKey.escape);

    // OK with the controls gone brings them back and goes to them.
    (tester.state(find.byType(PlayerPage)) as dynamic).hideControlsForTest();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await press(LogicalKeyboardKey.select);
    expect(_on(), anyOf('Play', 'Pause'), reason: 'one OK is enough when they were hidden');

    // Back takes the controls off the film first; the film goes on.
    (tester.state(find.byType(PlayerPage)) as dynamic).startedForTest();
    await press(LogicalKeyboardKey.escape);
    expect((tester.state(find.byType(PlayerPage)) as dynamic).controlsShownForTest, isFalse);
    expect(find.byType(PlayerPage), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pump(const Duration(minutes: 2));
  }, skip: !_engine.existsSync());
}
