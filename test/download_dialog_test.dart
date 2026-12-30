import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/app.dart' as app;
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/ui/download_button.dart';
import 'package:material_ui/material_ui.dart' hide Title;

void main() {
  testWidgets('the button shows the room there is before anything is fetched', (tester) async {
    final root = Directory.systemTemp.createTempSync('kodix_dialog');
    addTearDown(() => root.deleteSync(recursive: true));
    final film = File('${root.path}/Film.mkv')..writeAsBytesSync(List.filled(5 << 20, 0));
    final item = VideoItem(path: film.path);
    app.library = Library(root);

    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: DownloadButton(Title(id: 'm:film', isSeries: false, name: 'Film', items: [item]), item))),
    );
    // Real files are read behind the test's clock.
    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.tap(find.text('Download'));
    await settle();
    expect(find.text('Size of the file'), findsOneWidget);
    expect(find.text('5 MB'), findsOneWidget);
    expect(find.textContaining('Free on'), findsOneWidget);
    expect(find.text('Left after download'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await settle();
    expect(app.library.downloads.all, isEmpty);
  });
}
