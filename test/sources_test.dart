import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';

void main() {
  test('a folder can be turned off and on again without losing anything', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final temp = await Directory.systemTemp.createTemp('kodix-sources');
    addTearDown(() => temp.delete(recursive: true));
    // The same film twice, as from a share and from a web folder.
    for (final folder in ['one', 'two']) {
      final film = File('${temp.path}/$folder/Blue Harbour (2024)/Blue Harbour (2024).mkv');
      await film.create(recursive: true);
    }
    final root = Directory('${temp.path}/data');
    await root.create();
    final lib = Library(root);
    await lib.load();
    await lib.addSource(MediaSource('${temp.path}${Platform.pathSeparator}one', SourceKind.movies));
    await lib.addSource(MediaSource('${temp.path}${Platform.pathSeparator}two', SourceKind.movies));
    expect(lib.titles.single.items.length, 2);
    lib.titles.single.overview = 'Kept';

    await lib.setSourceEnabled(lib.sources.first, false);
    expect(lib.titles.single.items.single.path, contains('two'));

    await lib.setSourceEnabled(lib.sources.last, false);
    expect(lib.titles, isEmpty);
    await lib.flush();

    // As after a restart.
    final again = Library(root);
    await again.load();
    expect(again.titles, isEmpty);
    expect(again.sources.map((s) => s.enabled), [false, false]);
    await again.setSourceEnabled(again.sources.first, true);
    expect(again.titles.single.items.single.path, contains('one'));
    expect(again.titles.single.overview, 'Kept');

    await again.removeSource(again.sources.last);
    await again.flush();
    expect(again.titles.single.items.length, 1);
  });
}
