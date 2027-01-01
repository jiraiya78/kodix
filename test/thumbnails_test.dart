import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/app.dart' as app;
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/data/thumbnails.dart';
import 'package:kodix/ui/cards.dart';
import 'package:kodix/ui/theme.dart';
import 'package:kodix/ui/widgets.dart';
import 'package:material_ui/material_ui.dart' hide Title;

// A one-pixel picture stands in for a frame.
final _pixel = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('kodix-frames'));
  tearDown(() {
    thumbnails = null;
    temp.deleteSync(recursive: true);
  });

  testWidgets('a title without a poster shows a frame of its video', (tester) async {
    app.library = Library(temp);
    final made = thumbnails = Thumbnails(temp, open: (path) async => throw StateError('not needed'));
    made.fileFor('film.mkv').writeAsBytesSync(_pixel);
    final film = Title(id: 'm:x', isSeries: false, name: 'A Film', items: [VideoItem(path: 'film.mkv')]);
    await tester.pumpWidget(MaterialApp(theme: kodixTheme(), home: Scaffold(body: PosterCard(film))));
    await tester.pump();
    expect(find.byType(FileArt), findsOneWidget);
  });

  test('nothing is made while a film plays, and a failure is not tried again', () async {
    var tries = 0;
    final made = Thumbnails(temp, open: (path) async {
      tries++;
      throw const FileSystemException('unreachable');
    });
    made.hold();
    final wanted = made.of('film.mkv');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(tries, 0);
    made.release();
    expect(await wanted, isNull);
    expect(await made.of('film.mkv'), isNull);
    expect(tries, 1);
  });

  test('checking the files tries every video without artwork, and again next time', () async {
    final show = Directory('${temp.path}/media/Show')..createSync(recursive: true);
    for (final n in [1, 2]) {
      File('${show.path}/Show S01E0$n.mkv').writeAsBytesSync([0]);
    }
    final asked = <String>[];
    thumbnails = Thumbnails(temp, open: (path) async {
      asked.add(path);
      throw const FileSystemException('no video engine in a test');
    });
    final library = app.library = Library(Directory('${temp.path}/lib')..createSync());
    await library.addSource(MediaSource('${temp.path}${Platform.pathSeparator}media', SourceKind.movies));
    await library.refresh();
    expect(library.titles.single.isSeries, isTrue);
    expect(asked.toSet(), hasLength(2));
    final first = asked.length;
    await library.refresh();
    expect(asked.length, first + 2);
  });
}
