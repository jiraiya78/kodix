import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/app.dart' as app;
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/data/updater.dart';
import 'package:kodix/data/version.dart';
import 'package:kodix/main.dart' show capTextSize;
import 'package:kodix/ui/shell.dart';
import 'package:kodix/ui/theme.dart';
import 'package:kodix/ui/widgets.dart';
import 'package:material_ui/material_ui.dart' hide Title;

void main() {
  setUpAll(() async {
    // The default test font is far wider than any real one.
    final fonts = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    Future<ByteData> data(String f) async => ByteData.sublistView(await File('$fonts/$f').readAsBytes());
    for (final name in ['Segoe UI Variable Display', 'Roboto']) {
      await (FontLoader(name)
            ..addFont(data('roboto-regular.ttf'))
            ..addFont(data('roboto-bold.ttf')))
          .load();
    }
  });

  test('the version shown is the one of the package', () {
    final package = RegExp(r'^version: ([\d.]+)\+', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync())![1];
    expect(appVersion, package);
  });

  test('newer versions are told by number, and only files for the device count', () {
    expect(isNewer('0.10.0', '0.9.9'), isTrue);
    expect(isNewer('0.7.0', '0.7.0'), isFalse);
    expect(isNewer('0.6.9', '0.7.0'), isFalse);
    Map<String, dynamic> file(String name, {bool sum = true}) => {
      'name': name,
      'size': 5,
      'digest': sum ? 'sha256:abc' : null,
      'browser_download_url': 'https://example.test/$name',
    };
    final release = {
      'tag_name': 'v1.0.0',
      'body': '',
      'assets': [file('Kodix-1.0.0-arm64.apk'), file('Kodix-1.0.0.apk'), file('Kodix-1.0.0-windows.zip', sum: false)],
    };
    expect(pickUpdate(release, '0.7.0', ['-arm64.apk', '.apk'])!.file.path, '/Kodix-1.0.0-arm64.apk');
    expect(pickUpdate(release, '0.7.0', ['.apk'])!.file.path, '/Kodix-1.0.0.apk');
    expect(pickUpdate(release, '0.7.0', ['-windows.zip']), isNull, reason: 'without a checksum nothing is installed');
    expect(pickUpdate(release, '1.0.0', ['.apk']), isNull);
  });

  test('an update is downloaded, checked and handed over; a damaged one is not', () async {
    HttpOverrides.global = null;
    final bytes = List.generate(300000, (i) => i % 251);
    var sum = '${sha256.convert(bytes)}';
    final web = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => web.close(force: true));
    final root = 'http://127.0.0.1:${web.port}';
    var status = 200;
    web.listen((r) async {
      if (r.uri.path == '/latest') {
        r.response.statusCode = status;
        r.response.write(
          jsonEncode({
            'tag_name': 'v9.0.0',
            'body': 'Better',
            'assets': [
              {
                'name': 'Kodix-9.0.0-windows.zip',
                'size': bytes.length,
                'digest': 'sha256:$sum',
                'browser_download_url': '$root/moved/Kodix-9.0.0-windows.zip',
              },
            ],
          }),
        );
      } else if (r.uri.path.startsWith('/moved')) {
        await r.response.redirect(Uri.parse('$root/file'));
        return;
      } else {
        r.response.add(bytes);
      }
      await r.response.close();
    });
    final got = <List<int>>[];
    Updater make() => Updater(feed: Uri.parse('$root/latest'), install: (f) async => got.add(await f.readAsBytes()));

    final u = make();
    await u.check();
    expect(u.stage, UpdateStage.available);
    await u.start();
    expect(got.single, bytes);
    expect(u.progress, 1);

    sum = '0' * 64;
    final bad = make();
    await bad.check();
    await bad.start();
    expect(bad.stage, UpdateStage.failed);
    expect(bad.problem, contains('damaged'));
    expect(got, hasLength(1));

    status = 404;
    final none = make();
    await none.check(quiet: true);
    expect(none.stage, UpdateStage.idle);
    await none.check();
    expect(none.stage, UpdateStage.failed);
  }, skip: !Platform.isWindows);

  testWidgets('a remote can read Settings to the end and back to the first line', (tester) async {
    tester.view
      ..physicalSize = const Size(960, 540)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    app.library = Library(Directory.systemTemp.createTempSync('kodix_remote'))
      ..sources = [for (var i = 0; i < 4; i++) MediaSource('/films$i', SourceKind.movies)];
    await tester.pumpWidget(MaterialApp(theme: kodixTheme(), builder: capTextSize, home: const Shell()));
    await tester.pump();
    await tester.tap(find.byWidgetPredicate((w) => w is Pressable && w.label == 'Settings'));
    await tester.pump(const Duration(seconds: 1));
    final list = tester
        .state<ScrollableState>(find.descendant(of: find.byType(RemoteScroll), matching: find.byType(Scrollable)).first)
        .position;
    bool inside() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<RemoteScroll>() != null;
    Future<double> press(LogicalKeyboardKey k) async {
      final before = list.pixels;
      await tester.sendKeyEvent(k);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      return (list.pixels - before).abs();
    }

    for (var i = 0; i < 20 && !inside(); i++) {
      await press(i == 0 ? LogicalKeyboardKey.tab : LogicalKeyboardKey.arrowDown);
    }
    expect(inside(), isTrue);
    var presses = 0;
    while (list.pixels < list.maxScrollExtent && presses++ < 60) {
      expect(await press(LogicalKeyboardKey.arrowDown), lessThan(480), reason: 'nothing is skipped');
      expect(inside(), isTrue);
    }
    expect(list.pixels, list.maxScrollExtent);
    presses = 0;
    while (inside() && presses++ < 60) {
      expect(await press(LogicalKeyboardKey.arrowUp), lessThan(480));
      if (list.pixels > 0) expect(inside(), isTrue, reason: 'focus left while the page was still scrolled to ${list.pixels}');
    }
    expect(inside(), isFalse, reason: 'the menu can be reached');
    expect(list.pixels, 0);
    expect(tester.getTopLeft(find.text('Settings').last).dy, greaterThan(60), reason: 'the first line is below the menu');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
