import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/app.dart' as app;
import 'package:kodix/data/downloads.dart';
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/net/device.dart';
import 'package:kodix/ui/storage_choice.dart';
import 'package:kodix/ui/theme.dart';
import 'package:material_ui/material_ui.dart' hide Title;

void main() {
  late Directory temp;
  final real = storages;
  setUp(() => temp = Directory.systemTemp.createTempSync('kodix-drives'));
  tearDown(() {
    storages = real;
    temp.deleteSync(recursive: true);
  });

  testWidgets('the place for downloads is chosen in Settings and kept', (tester) async {
    final usb = Directory('${temp.path}/usb')..createSync();
    storages = () async => [
      (path: temp.path, name: 'Internal storage', removable: false, fat32: false),
      (path: usb.path, name: 'USB drive', removable: true, fat32: true),
    ];
    app.library = Library(temp);
    await tester.pumpWidget(MaterialApp(theme: kodixTheme(), home: const Scaffold(body: StorageChoice())));
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await settle();
    await tester.tap(find.textContaining('USB drive'));
    await settle();
    expect(app.library.downloadPlace, usb.path);
    await tester.runAsync(app.library.flush);
    await tester.runAsync(() async {
      final again = Library(temp);
      await again.load();
      expect(again.downloadPlace, usb.path);
      expect(again.downloadPlaceName, 'USB drive');
    });
  });

  test('a download on a drive that is out is kept, not forgotten', () async {
    final gone = '${temp.path}/unplugged/kodix/downloads';
    final item = VideoItem(path: 'smb://server/share/Film.mkv');
    final film = Title(id: 'm:film', isSeries: false, name: 'Film', items: [item]);
    final entry = Download(film, 'abc', state: DownloadState.done, size: 10, base: gone);
    final list = File('${temp.path}/downloads.json');
    list.writeAsStringSync('[${_json(entry)}]');
    final library = Library(temp);
    await library.downloads.load();
    final d = library.downloads.all.single;
    expect(d.away, isTrue);
    expect(d.state, DownloadState.done);
    expect(library.downloads.local(item.path), isNull);

    // Plugged in again, with the file on it.
    File('$gone/abc/Film.mkv').createSync(recursive: true);
    expect(library.downloads.local(item.path), isNotNull);
  });
}

String _json(Download d) => jsonEncode(d.toJson());
