import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Subtitle fonts for Android, where the engine cannot see the system's own.
///
/// It only uses the one family it is told to, so the family follows the
/// viewer's subtitle language.
Future<({String folder, String family})> subtitleFonts(Directory root, String language) async {
  final dir = Directory(p.join(root.path, 'fonts'));
  await dir.create(recursive: true);
  final roboto = File(p.join(dir.path, 'Roboto-Bold.ttf'));
  if (!await roboto.exists()) {
    final data = await rootBundle.load('assets/fonts/Roboto-Bold.ttf');
    await roboto.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
  }
  final (start, family) = switch (language) {
    'Arabic' => ('NotoNaskhArabic-', 'Noto Naskh Arabic'),
    'Tamil' => ('NotoSansTamil-', 'Noto Sans Tamil'),
    'Hindi' => ('NotoSansDevanagari-', 'Noto Sans Devanagari'),
    'Chinese' => ('NotoSansCJK-', 'Noto Sans CJK SC'),
    'Japanese' => ('NotoSansCJK-', 'Noto Sans CJK JP'),
    'Korean' => ('NotoSansCJK-', 'Noto Sans CJK KR'),
    _ => ('', 'Roboto'),
  };
  if (start.isEmpty) return (folder: dir.path, family: family);
  try {
    final found = await Directory('/system/fonts').list().where((f) => p.basename(f.path).startsWith(start)).toList();
    for (final f in found) {
      final link = Link(p.join(dir.path, p.basename(f.path)));
      if (!await link.exists()) await link.create(f.path);
    }
    if (found.isNotEmpty) return (folder: dir.path, family: family);
  } on FileSystemException {
    // Some boxes hide or lack that font; Latin text still works.
  }
  return (folder: dir.path, family: 'Roboto');
}
