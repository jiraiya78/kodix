import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import 'frame_grab.dart';

/// A picture taken from the video itself, for videos that have no artwork.
///
/// Made when the files are checked, or sooner when such a video comes on screen,
/// one at a time, and kept on the device. Real artwork always wins: this is only ever the stand-in.
class Thumbnails {
  Thumbnails(this.folder, {required this.open, this.done});

  final Directory folder;

  /// Makes [path] ready and returns the address the engine should read.
  final Future<String> Function(String path) open;

  /// Lets go of it again.
  final Future<void> Function(String path)? done;

  final _wanted = <String, Completer<File?>>{};
  final _queue = <String>[];
  final _failed = <String>{};
  bool _busy = false;
  int _holds = 0;

  // The number goes up when frames are made differently, so that they are made again.
  File fileFor(String path) => File('${folder.path}/frame2-${sha1.convert(utf8.encode(path))}.jpg');

  /// Gives the videos that failed another chance.
  void retry() => _failed.clear();

  /// A film that plays has the processor and the network to itself.
  void hold() => _holds++;
  void release() {
    _holds--;
    _next();
  }

  Future<File?> of(String path) {
    final file = fileFor(path);
    if (file.existsSync()) return SynchronousFuture(file);
    if (_failed.contains(path)) return SynchronousFuture(null);
    final waiting = _wanted[path];
    if (waiting != null) return waiting.future;
    final c = _wanted[path] = Completer<File?>();
    _queue.add(path);
    _next();
    return c.future;
  }

  Future<void> _next() async {
    if (_busy || _holds > 0 || _queue.isEmpty) return;
    _busy = true;
    // The latest asked for is what is on screen now.
    final path = _queue.removeLast();
    File? made;
    try {
      final bytes = await grab(await open(path));
      if (bytes != null) {
        final file = fileFor(path);
        final part = File('${file.path}.tmp');
        await part.writeAsBytes(bytes);
        made = await part.rename(file.path);
        // The smaller one made before.
        final old = File('${folder.path}/frame-${sha1.convert(utf8.encode(path))}.jpg');
        if (await old.exists()) await old.delete();
      }
    } on Object catch (e, st) {
      debugPrint('Thumbnail of $path: $e${e is Error ? '\n$st' : ''}');
    } finally {
      await done?.call(path);
      // Not tried again until Kodix starts anew.
      if (made == null) _failed.add(path);
      _wanted.remove(path)?.complete(made);
      _busy = false;
      unawaited(_next());
    }
  }

  /// Low-resolution video is cleaned of noise, enlarged and sharpened, so that it
  /// holds up as a background on a large screen.
  static String filter = 'lavfi=[hqdn3d=2:1.5:3:3,scale=1280:-2:flags=lanczos,unsharp=5:5:0.7:5:5:0]';

  /// The one engine that takes all the pictures. It is never thrown away: doing
  /// that for every picture ended in a crash after some minutes on a TV box
  /// ("Callback invoked after it has been deleted").
  static Future<Player>? _engine;

  static Future<Player> _start() async {
    final player = Player(configuration: const PlayerConfiguration(bufferSize: 4 << 20));
    final native = player.platform as NativePlayer;
    for (final (name, value) in [
      ('vid', 'auto'),
      ('aid', 'no'),
      ('sid', 'no'),
      ('ao', 'null'),
      // The video chip is left alone: some freeze, and one frame is cheap.
      ('hwdec', 'no'),
      ('hr-seek', 'no'),
      ('cache', 'no'),
      ('demuxer-readahead-secs', '0'),
      ('vf', filter),
    ]) {
      await native.setProperty(name, value);
    }
    return player;
  }

  /// One frame as JPEG, from a fifth into the video, past titles and black.
  static Future<Uint8List?> grab(String address) async {
    final player = await (_engine ??= _start());
    try {
      // Set again for every file: media_kit clears it when one is let go.
      await (player.platform as NativePlayer).setProperty('start', '20%');
      await player.open(Media(address), play: false);
      final clock = Stopwatch()..start();
      while (clock.elapsed < const Duration(seconds: 30)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if ((player.state.width ?? 0) == 0) continue;
        final bytes = await frameOf(player);
        if (bytes != null) return bytes;
      }
      return null;
    } finally {
      // Lets go of the file, and of its picture before the next one is asked for.
      await player.stop();
    }
  }
}

/// Null in tests, which have no video engine.
Thumbnails? thumbnails;
