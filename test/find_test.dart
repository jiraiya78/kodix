import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/net/discover.dart';
import 'package:kodix/ui/find_folders.dart';
import 'package:kodix/ui/theme.dart';
import 'package:kodix/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('a computer tells its name', () async {
    Uint8List answer(List<(String, int, int)> names) {
      final a = Uint8List(57 + names.length * 18)..[56] = names.length;
      for (final (i, (name, kind, flags)) in names.indexed) {
        final at = 57 + i * 18;
        a.setAll(at, name.padRight(15).codeUnits);
        a[at + 15] = kind;
        a[at + 16] = flags;
      }
      return a;
    }

    // The workgroup comes with the same kind, but as a group.
    final data = answer([('WORKGROUP', 0, 0x80), ('MEDIABOX', 0x20, 4), ('MEDIABOX', 0, 4)]);
    expect(netbiosName(data), 'mediabox');
    expect(netbiosName(Uint8List(20)), isNull);

    final server = await RawDatagramSocket.bind('127.0.0.1', 0);
    addTearDown(server.close);
    server.listen((e) {
      final d = e == RawSocketEvent.read ? server.receive() : null;
      if (d == null) return;
      expect(d.data, netbiosStatusQuery());
      server.send(data, d.address, d.port);
    });
    expect(await hostName('127.0.0.1', port: server.port), 'mediabox');
  });

  testWidgets('a folder is picked by computer, sign-in and name, without typing the address', (tester) async {
    tester.view
      ..physicalSize = const Size(960, 540)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final asked = <(String, String?, String?)>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: kodixTheme(),
        home: FindFolders(
          find: () => Stream.value(const Host('mediabox', '192.168.1.5')),
          names: (server, [user, password]) async {
            asked.add((server, user, password));
            if (password == null) return (<String>[], 5);
            return password == 'right' ? (['Films', 'Series'], 0) : (<String>[], 1326);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> press(String label) async {
      await tester.tap(find.byWidgetPredicate((w) => w is Pressable && w.label == label));
      await tester.pumpAndSettle();
    }

    await press('mediabox');
    expect(find.text('Sign in to mediabox'), findsOneWidget);
    expect(find.textContaining('wrong'), findsNothing, reason: 'nothing was typed yet');
    await tester.enterText(find.byType(TextField).first, 'someone');
    await tester.enterText(find.byType(TextField).last, 'guess');
    await press('Show folders');
    expect(find.textContaining('wrong'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'right');
    await press('Show folders');
    expect(find.text('Films'), findsOneWidget);
    expect(find.text('Series'), findsOneWidget);
    expect(asked.last, ('mediabox', 'someone', 'right'));
  }, skip: !Platform.isWindows);
}
