import 'dart:io';
import 'dart:math';

import 'package:media_kit/media_kit.dart';

/// How loud films are played. Except for [original], every film is brought to
/// the same loudness: quiet ones up, loud ones down.
/// The names are what is saved in the settings.
enum SoundBoost {
  original('Original'),
  louder('Even', -16),
  loudest('Even and louder', -12);

  const SoundBoost(this.label, [this.target]);
  final String label;

  /// Loudness aimed for, in LUFS.
  final int? target;

  /// The light filter's aim as a level: it weighs no frequencies and counts no channels
  /// together, which puts it about 3 dB under the loudness in LUFS.
  String get _level => pow(10, (target! - 3) / 20).toStringAsFixed(3);

  /// Engine settings.
  ///
  /// `loudnorm` looks 3 seconds ahead and works at 192 kHz, hence the resampling
  /// after it. On Windows all channels go through, so surround speakers keep
  /// working. On Android sound is always played in [stereo] and nothing catches
  /// peaks, so the channels are mixed before the loudness is set.
  ///
  /// [light] is for boxes that can't keep up with `loudnorm`: `dynaudnorm` works on
  /// short stretches at the film's own rate, at a fraction of the work.
  Map<String, String> engine({bool? stereo, bool light = false}) {
    final mix = stereo ?? Platform.isAndroid ? 'aresample=ochl=stereo:clev=1.0:rematrix_maxval=1.0,' : '';
    return {
      'af': target == null
          ? ''
          : light
          ? 'lavfi=[${mix}dynaudnorm=f=200:g=15:p=0.9:m=20:r=$_level]'
          : 'lavfi=[${mix}loudnorm=I=$target:TP=-1.5:LRA=11,aresample=48000]',
      // Share of the centre channel, where the voices are, on two speakers.
      'audio-swresample-o': 'center_mix_level=${target == null ? .707 : 1.0}',
      // Dolby tracks carry their own instructions for softening loud scenes.
      'ad-lavc-ac3drc': target == null ? '0' : '1',
    };
  }
}

/// [playing] says that a film is running already.
Future<void> applySound(
  NativePlayer engine,
  SoundBoost boost, {
  bool playing = false,
  bool? stereo,
  bool light = false,
}) async {
  for (final MapEntry(:key, :value) in boost.engine(stereo: stereo, light: light).entries) {
    await engine.setProperty(key, value);
  }
  if (!playing) return;
  // The mixer is only read when the sound is set up, so pick the same track anew.
  final track = await engine.getProperty('aid');
  if (int.tryParse(track) == null) return;
  await engine.setProperty('aid', 'no');
  await engine.setProperty('aid', track);
}
