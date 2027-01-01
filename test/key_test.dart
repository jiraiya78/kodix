import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/data/library.dart';

void main() {
  test('a built-in key is kept where an empty one was saved', () async {
    final temp = Directory.systemTemp.createTempSync('kodix-key');
    addTearDown(() => temp.deleteSync(recursive: true));
    File('${temp.path}/state.json').writeAsStringSync(jsonEncode({'watched': {}, 'myList': [], 'sources': [], 'tmdbKey': ''}));
    final private = Library(temp, builtInKey: 'abc');
    await private.load();
    await private.flush();
    // The next version is a published one, without a key of its own.
    final published = Library(temp);
    await published.load();
    expect(published.tmdbKey, 'abc');
  });
}
