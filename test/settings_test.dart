import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/app.dart' as app;
import 'package:kodix/data/catalogue.dart';
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/data/tmdb.dart';
import 'package:kodix/net/smb_login.dart';
import 'package:kodix/ui/settings.dart';
import 'package:kodix/ui/theme.dart';
import 'package:kodix/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('network folders ask for a user name and a hidden password', (tester) async {
    tester.view
      ..physicalSize = const Size(960, 600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    app.library = Library(Directory.systemTemp);
    await tester.pumpWidget(MaterialApp(theme: kodixTheme(), home: const Scaffold(body: SettingsPage())));
    final password = find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'Password');

    expect(password, findsNothing);
    await tester.enterText(find.byType(TextField).first, r'D:\Films');
    await tester.pump();
    expect(password, findsNothing);
    await tester.enterText(find.byType(TextField).first, r'\\mediabox\all Films 2\');
    await tester.pump();
    expect(password, findsOneWidget);
    expect(tester.widget<TextField>(password).obscureText, isTrue);
    expect(find.text('User name on the server'), findsOneWidget);
  });

  testWidgets('the catalogue panel follows the work and its buttons steer it', (tester) async {
    tester.view
      ..physicalSize = const Size(960, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final films = Directory.systemTemp.createTempSync('kodix_panel');
    addTearDown(() => films.deleteSync(recursive: true));
    for (var i = 0; i < 12; i++) {
      File('${films.path}/Films/Film $i (2001)/f.mkv').createSync(recursive: true);
    }
    app.library = Library(Directory('${films.path}/data')..createSync());
    final c = app.library.catalogue;
    app.library
      ..tmdbKey = 'k'
      ..sources = [MediaSource('${films.path.replaceAll('/', r'\\')}\\Films', SourceKind.movies)];

    // Every answer waits until the test lets it through.
    final hold = Completer<void>();
    late HttpServer web;
    await tester.runAsync(() async {
      HttpOverrides.global = null;
      web = await HttpServer.bind('127.0.0.1', 0);
      web.listen((r) async {
        await hold.future;
        r.response.write('{"results": []}');
        await r.response.close();
      });
      await app.library.load();
    });
    Tmdb.route = (u) => Uri.http('127.0.0.1:${web.port}', u.path);
    await tester.pumpWidget(MaterialApp(theme: kodixTheme(), home: const Scaffold(body: SettingsPage())));

    Future<void> until(bool Function() ok) async {
      for (var i = 0; i < 300 && !ok(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(ok(), isTrue);
      await tester.pump(const Duration(seconds: 1));
    }

    Finder button(String label) => find.byWidgetPredicate((w) => w is Pressable && w.label == label);
    await tester.tap(button('Check for new files'));
    await until(() => c.stage == Stage.details && c.working.length == 5);
    expect(find.text('Getting artwork and details'), findsOneWidget);
    expect(find.text('0 of 12 titles done'), findsOneWidget);
    await tester.tap(button('Pause'));
    await tester.pump();
    expect(find.text('Paused'), findsOneWidget);
    await tester.tap(button('Resume'));
    await tester.pump();
    expect(find.text('Paused'), findsNothing);
    await tester.tap(button('Stop'));
    await until(() => !c.running);
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('12 titles still need artwork and details'), findsOneWidget);
    hold.complete();
    await tester.tap(button('Continue'));
    await until(() => !c.running && c.waiting == 0);
    expect(find.text('Up to date'), findsOneWidget);
    expect(find.text('Not found on TMDB'), findsOneWidget);
    await tester.tap(button('Start over'));
    await tester.pump();
    await tester.tap(button('Cancel'));
    await tester.pump();
    expect(button('Pause'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await app.library.flush();
      await web.close(force: true);
    });
  });

  test('a wrong login is reported as such', () async {
    // Made-up account, asked of this PC only.
    final code = await SmbLogin.connect(r'\\127.0.0.1\C$', 'kodix-no-such-user', 'wrong');
    expect(smbProblem(code), 'The user name or password is wrong.', reason: 'code $code');
  }, skip: !Platform.isWindows);

  test('an unknown server is reported as such', () async {
    final code = await SmbLogin.connect(r'\\127.0.0.254\nothing', 'nobody', 'x');
    expect(smbProblem(code), isNotNull, reason: 'code $code');
  }, skip: !Platform.isWindows);
}
