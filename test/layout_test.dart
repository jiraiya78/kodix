import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/app.dart' as app;
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/main.dart' show capTextSize;
import 'package:kodix/net/stream_server.dart';
import 'package:kodix/ui/detail.dart';
import 'package:kodix/ui/download_button.dart';
import 'package:kodix/ui/shell.dart';
import 'package:kodix/ui/theme.dart';
import 'package:kodix/ui/widgets.dart';
import 'package:material_ui/material_ui.dart' hide Title;

/// Set KODIX_SHOTS to a folder to also save a picture of every page.
final shots = Platform.environment['KODIX_SHOTS'];

const sizes = {
  'phone': Size(360, 760),
  'phone_side': Size(760, 360),
  'small_tablet': Size(600, 960),
  'tablet': Size(820, 1180),
  'tv': Size(960, 540),
};

Title film(int n) => Title(
  id: 'm:film$n',
  isSeries: false,
  name: n == 0 ? 'The Remarkably Long Name of a Film That Never Ends' : 'Film number $n',
  year: 2000 + n,
  items: [VideoItem(path: '/mediabox/all Films 2/${n.isEven ? 'Film number $n (2010) [1080p] [WEBRip] [5.1]/' : ''}$n.mkv', size: 4000000000 + n)..added = 100 - n],
)..overview = 'A quiet story about somebody who waits for a server that takes far too long to answer. ' * 3;

void main() {
  setUpAll(() async {
    app.streams = await StreamServer.start();
    app.library = Library(Directory.systemTemp.createTempSync('kodix_layout'));
    // The default test font is far wider than any real one.
    final fonts = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    Future<ByteData> data(String f) async => ByteData.sublistView(await File('$fonts/$f').readAsBytes());
    for (final name in ['Segoe UI Variable Display', 'Roboto']) {
      await (FontLoader(name)..addFont(data('roboto-regular.ttf'))..addFont(data('roboto-bold.ttf'))).load();
    }
    await (FontLoader('MaterialIcons')..addFont(data('materialicons-regular.otf'))).load();
  });

  for (final MapEntry(key: name, value: size) in sizes.entries) {
    testWidgets('every page fits a $name', (tester) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1
        ..viewPadding = const FakeViewPadding(top: 28, bottom: 20);
      tester.platformDispatcher.textScaleFactorTestValue = shots == null ? 2 : 1;
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      addTearDown(tester.view.reset);
      final series = Title(id: 's:show', isSeries: true, name: 'A Show', year: 2010, items: [
        for (var i = 1; i < 14; i++) VideoItem(path: '/tv/$i.mkv', season: i < 8 ? 1 : 2, episode: i, name: 'The one with number $i'),
      ]);
      app.library
        ..titles = [for (var i = 0; i < 12; i++) film(i), series]
        ..sources = [const MediaSource('/mediabox/all Films 2', SourceKind.movies)]
        ..watched = {'/mediabox/all Films 2/3.mkv': WatchState(600, 6000, 5), '/tv/2.mkv': WatchState(300, 1400, 9)};

      // One film on the device, one episode half way.
      final root = app.library.root.path;
      File('$root/downloads/a/3.mkv')
        ..createSync(recursive: true)
        ..writeAsBytesSync([0]);
      File('$root/downloads.json').writeAsStringSync(jsonEncode([
        for (final (t, i, folder, state) in [(film(3), film(3).items.single, 'a', 'done'), (series, series.items[2], 'b', 'paused')])
          {'title': {...t.toJson(), 'items': [i.toJson()]}, 'folder': folder, 'state': state, 'size': 4200000000, 'added': 1},
      ]));
      await tester.runAsync(app.library.downloads.load);
      Directory('$root/downloads/b').createSync(recursive: true);

      final key = GlobalKey();
      Future<void> shoot(String page) async {
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull, reason: '$page on $name');
        if (shots == null) return;
        await tester.runAsync(() async {
          final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          File('$shots/${name}_$page.png')
            ..createSync(recursive: true)
            ..writeAsBytesSync(png!.buffer.asUint8List());
        });
      }

      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(navigatorKey: nav, debugShowCheckedModeBanner: false, theme: kodixTheme(), builder: capTextSize, home: const Shell()),
        ),
      );
      await shoot('home');
      expect(app.library.downloads.titles(), hasLength(1));
      await tester.tap(find.byWidgetPredicate((w) => w is Pressable && w.label == 'Downloads'));
      await shoot('downloads');
      expect(find.text('3.9 GB'), findsOneWidget);
      await tester.tap(find.byWidgetPredicate((w) => w is Pressable && w.label == 'Home'));
      await tester.pump();
      for (final page in ['Movies', 'Series', 'Photos', 'Folders', 'Search', 'Settings']) {
        await tester.tap(find.byWidgetPredicate((w) => w is Pressable && w.label == page));
        await shoot(page.toLowerCase());
      }
      await tester.enterText(find.byType(TextField).first, r'\\mediabox\films');
      await shoot('settings_login');
      nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const ChoiceDialog(
        title: 'Download The Remarkably Long Name of a Film That Never Ends',
        body: [Text('There is not enough space. Kodix leaves 500 MB free.')],
        actions: [SizedBox(width: 160, height: 48), SizedBox(width: 120, height: 48)],
      )));
      await shoot('download_ask');
      nav.currentState!.pop();
      await tester.pump(const Duration(seconds: 1));
      for (final t in [film(0), series]) {
        nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailPage(t)));
        await shoot(t.isSeries ? 'detail_series' : 'detail_film');
        nav.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  }
}
