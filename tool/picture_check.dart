// ignore_for_file: avoid_print
// Plays files with each picture quality and reports dropped frames, drawn size and engine settings.
//   flutter build windows --release -t tool/picture_check.dart
//   KODIX_CHECK=<file>|<file>  KODIX_OUT=<folder>  [KODIX_HDR=1] [KODIX_START=1]  kodix.exe
import 'dart:io';
import 'dart:ui' as ui;

import 'package:kodix/data/picture.dart';
import 'package:kodix/net/device.dart';
import 'package:kodix/net/smb_login.dart';
import 'package:kodix/net/stream_server.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

final _key = GlobalKey();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final out = Directory(Platform.environment['KODIX_OUT']!)..createSync(recursive: true);
  final log = File('${out.path}/report.txt').openWrite();
  final buffer = await filmBuffer();
  log.writeln('Buffer ${buffer.folder}, ${buffer.bytes >> 20} MB');
  final streams = await StreamServer.start(disk: buffer.folder, diskBytes: buffer.bytes);
  final files = Platform.environment['KODIX_CHECK']!.split('|');
  final now = ValueNotifier<Widget>(const SizedBox());
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: RepaintBoundary(key: _key, child: ValueListenableBuilder(valueListenable: now, builder: (_, w, _) => w)),
    ),
  );
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  // KODIX_HDR=1 pretends that the film is HDR.
  final hdr = Platform.environment['KODIX_HDR'] == '1';
  // KODIX_LOOP=<n>: opens and closes the films over and over, to find crashes.
  final loops = int.tryParse(Platform.environment['KODIX_LOOP'] ?? '') ?? 0;
  for (var n = 0; n < loops; n++) {
    final player = Player();
    final video = VideoController(player);
    final native = player.platform! as NativePlayer;
    now.value = Video(key: UniqueKey(), controller: video, controls: NoVideoControls);
    final output = await video.platform.future;
    final q = n.isEven ? PictureQuality.fast : PictureQuality.high;
    for (final MapEntry(:key, :value) in q.engine.entries) {
      await native.setProperty(key, value);
    }
    output.fit = (v) => q == PictureQuality.fast ? null : fitInside(v, view.physicalSize);
    final f = files[n % files.length];
    await SmbLogin.connectSaved([f]);
    await player.open(Media(streams.url(f), start: Duration(seconds: int.parse(Platform.environment['KODIX_AT'] ?? '60'))));
    await video.waitUntilFirstFrameRendered.timeout(const Duration(seconds: 15), onTimeout: () => print('no picture'));
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await player.seek(const Duration(seconds: 75));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    print('LOOP $n seen');
    now.value = const SizedBox();
    await player.dispose();
    await streams.release(f);
    print('LOOP $n closed');
  }
  if (loops > 0) exit(0);
  for (final (i, f) in files.indexed) {
    for (final q in [PictureQuality.fast, PictureQuality.high]) {
      final player = Player();
      final video = VideoController(player);
      final native = player.platform! as NativePlayer;
      now.value = Video(key: UniqueKey(), controller: video, controls: NoVideoControls);
      player.stream.error.listen((e) => print('ERROR $e'));
      final output = await video.platform.future;
      print('output ready');
      for (final MapEntry(:key, :value) in q.engine.entries) {
        await native.setProperty(key, value);
      }
      if (hdr) await native.setProperty('vf', 'format=primaries=bt.2020:gamma=pq');
      print('settings done');
      final screen = view.physicalSize;
      output.fit = (v) => q == PictureQuality.fast ? null : fitInside(v, screen);
      await SmbLogin.connectSaved([f]);
      print('signed in');
      final clock = Stopwatch()..start();
      await player.open(Media(streams.url(f), start: Duration(seconds: int.parse(Platform.environment['KODIX_AT'] ?? '60'))));
      print('opened');
      await video.waitUntilFirstFrameRendered.timeout(const Duration(seconds: 15), onTimeout: () => print('no picture'));
      final first = clock.elapsedMilliseconds;
      // Only the start, to repeat it many times.
      if (Platform.environment['KODIX_START'] == '1') {
        print('START $first ms');
        exit(0);
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      Future<int> count(String name) async => int.tryParse(await native.getProperty(name)) ?? 0;
      final late = await count('frame-drop-count'), at = player.state.position;
      await Future<void>.delayed(const Duration(seconds: 7));
      final dropped = await count('frame-drop-count') - late, moved = player.state.position - at;
      final ready = await streams.stats(f);
      await player.pause();
      await player.seek(const Duration(seconds: 75));
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final image = await (_key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: view.devicePixelRatio);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${out.path}/$i-${q.name}.png').writeAsBytesSync(png!.buffer.asUint8List());
      // KODIX_SEEK=1: more pictures after jumps, to compare engines.
      if (Platform.environment['KODIX_SEEK'] == '1') {
        Future<void> shoot(String name) async {
          final image = await (_key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: .5);
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          File('${out.path}/$i-${q.name}-$name.png').writeAsBytesSync(png!.buffer.asUint8List());
          log.writeln('   $name at ${await native.getProperty('time-pos')}');
        }

        await shoot('75-later');
        for (final to in [66, 75, 80, 300]) {
          await player.seek(Duration(seconds: to));
          await Future<void>.delayed(const Duration(seconds: 2));
          await shoot('$to');
        }
      }
      final facts = [
        for (final k in ['video-codec', 'width', 'height', 'container-fps', 'hwdec-current', 'video-params/gamma', 'video-out-params/gamma', 'video-params/pixelformat', 'scale', 'cscale', 'dscale', 'deband', 'dither-depth', 'tone-mapping', 'hdr-compute-peak'])
          '$k=${await native.getProperty(k)}',
      ];
      log.writeln('$i ${q.name}: first picture $first ms, $dropped dropped in ${moved.inMilliseconds} ms, drawn ${output.rect.value?.width} x ${output.rect.value?.height}, $ready\n   ${facts.join(', ')}');
      await log.flush();
      now.value = const SizedBox();
      await player.dispose();
      await streams.release(f);
    }
  }
  await log.close();
  exit(0);
}
