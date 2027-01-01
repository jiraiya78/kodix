/// Runs the film page's preview on real files and writes down what it does.
///
/// flutter build windows --release -t tool/preview_check.dart, then run with
/// KODIX_FILES (paths, separated by |) and KODIX_OUT (a folder). Build the app
/// again afterwards: this replaces it.
library;

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:kodix/app.dart';
import 'package:kodix/data/frame_grab.dart';
import 'package:kodix/data/library.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/data/preview.dart';
import 'package:kodix/net/stream_server.dart';
import 'package:media_kit/media_kit.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final out = Directory(Platform.environment['KODIX_OUT']!)..createSync(recursive: true);
  final log = File('${out.path}/log.txt')..writeAsStringSync('');
  void say(String s) => log.writeAsStringSync('$s\n', mode: FileMode.append);
  debugPrint = (String? m, {int? wrapWidth}) => say('    $m');
  runApp(const SizedBox());
  library = Library(out);
  streams = await StreamServer.start();
  final preview = previews = Previews();
  var n = 0;
  for (final path in Platform.environment['KODIX_FILES']!.split('|')) {
    n++;
    say(path.split(r'\').last);
    final clock = Stopwatch()..start();
    preview.start(VideoItem(path: path), screen: const Size(1920, 1080));
    var seen = -1;
    while (preview.path != null && clock.elapsed < const Duration(seconds: 90)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!preview.showing || preview.clip == seen) continue;
      seen = preview.clip;
      await Future<void>.delayed(const Duration(seconds: 2));
      final player = preview.video!.player;
      final bytes = await frameOf(player);
      if (bytes != null) File('${out.path}/$n-$seen.jpg').writeAsBytesSync(bytes);
      say('  scene ${seen + 1} after ${clock.elapsedMilliseconds} ms, at ${player.state.position.inSeconds} s of ${player.state.duration.inSeconds} s');
    }
    say('  ended after ${clock.elapsed.inSeconds} s, scenes ${seen + 1}');
  }
  exit(0);
}
