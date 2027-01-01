import 'dart:async';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../app.dart';
import '../net/smb_login.dart';
import 'decoding.dart';
import 'models.dart';
import 'picture.dart';
import 'thumbnails.dart';

const _clipLength = Duration(seconds: 5);

/// Where the short scenes of a preview start: spread over the first two thirds,
/// past the opening titles and well short of the ending.
List<Duration> previewClips(Duration film) {
  if (film < const Duration(minutes: 2)) return const [];
  return [for (var i = 0; i < 6; i++) film * (.1 + .11 * i)];
}

/// Whether a preview may start without being asked: not over a web folder, where
/// it costs data, and on Android not for very large pictures, which have frozen
/// a TV before.
bool previewByItself(String path, int? size, {required bool android}) {
  if (path.startsWith('http://') || path.startsWith('https://')) return false;
  if (!android) return true;
  final huge = RegExp(r'(?<![a-z0-9])(2160p|4k|uhd)(?![a-z0-9])', caseSensitive: false);
  return !huge.hasMatch(path) && (size ?? 0) < 20 * (1 << 30);
}

/// Plays a handful of scenes from a video behind its page, as a trailer of sorts.
///
/// One engine serves the whole run and is never thrown away: making and dropping
/// engines crashed the app on a TV box.
class Previews extends ChangeNotifier {
  Player? _player;
  VideoController? _video;
  VideoController? get video => _video;

  /// A picture is on screen.
  bool showing = false;
  bool muted = true;
  int clip = 0, clips = 0;

  /// Which video is wanted; null when none.
  String? path;

  var _session = 0;
  Future<void> _last = Future.value();

  /// Starts on [item]; whatever played before is let go first.
  void start(VideoItem item, {required Size screen}) {
    final session = ++_session;
    path = item.path;
    notifyListeners();
    _last = _last.then((_) => _run(session, item, screen));
  }

  void stop() {
    if (path == null) return;
    _session++;
    path = null;
    showing = false;
    notifyListeners();
  }

  Future<void> setMuted(bool value) async {
    muted = value;
    notifyListeners();
    final native = _player?.platform as NativePlayer?;
    await native?.setProperty('aid', value ? 'no' : 'auto');
    await _player?.setVolume(value ? 0 : 100);
  }

  Future<void> _run(int session, VideoItem item, Size screen) async {
    if (session != _session) return;
    bool gone() => session != _session;
    final source = library.downloads.sourceOf(item.path);
    thumbnails?.hold();
    try {
      final player = _player ??= Player(configuration: const PlayerConfiguration(bufferSize: 12 << 20));
      final video = _video ??= VideoController(
        player,
        configuration: VideoControllerConfiguration(hwdec: Platform.isAndroid ? 'mediacodec-copy' : null),
      );
      final output = await video.platform.future;
      output.fit = (size) => fitInside(size, screen);
      final native = player.platform! as NativePlayer;
      await native.setProperty('sid', 'no');
      await native.setProperty('network-timeout', '60');
      if (Platform.isWindows) await native.setProperty('ytdl', 'no');
      if (Platform.isAndroid) {
        // The copy back is the one that has not frozen a TV.
        await native.setProperty('hwdec', processorDecodes(item.path, android: true, asked: false) ? 'no' : 'mediacodec-copy');
      }
      muted = true;
      await setMuted(true);
      await SmbLogin.connectSaved([source]);
      if (gone()) return;
      await player.open(Media(streams.url(source)), play: false);
      final opening = Stopwatch()..start();
      while (player.state.duration == Duration.zero && opening.elapsed < const Duration(seconds: 20) && !gone()) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final starts = previewClips(player.state.duration);
      if (gone() || starts.isEmpty) return;
      clips = starts.length;
      for (clip = 0; clip < starts.length && !gone(); clip++) {
        // To a whole picture near the spot: much quicker than the exact one.
        await native.command(['seek', '${starts[clip].inSeconds}', 'absolute+keyframes']);
        await player.play();
        final from = await _moving(player, gone);
        if (from == null) break;
        showing = true;
        notifyListeners();
        final watch = Stopwatch()..start();
        while (!gone() && player.state.position - from < _clipLength && watch.elapsed < _clipLength * 2) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    } on Object catch (e) {
      debugPrint('Preview of ${item.path}: $e');
    } finally {
      if (!gone()) {
        path = null;
        showing = false;
        notifyListeners();
      }
      await _player?.stop();
      if (path != source) unawaited(streams.release(source));
      thumbnails?.release();
    }
  }

  /// The position once pictures are coming; null when they never do.
  Future<Duration?> _moving(Player player, bool Function() gone) async {
    final first = player.state.position;
    final watch = Stopwatch()..start();
    while (!gone() && watch.elapsed < const Duration(seconds: 12)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final now = player.state.position;
      if (now != first && (player.state.width ?? 0) > 0 && !player.state.buffering) return now;
    }
    return null;
  }
}

/// Null in tests, which have no video engine.
Previews? previews;
