import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/data/sound.dart';
import 'package:media_kit/media_kit.dart';

const _rate = 48000;
final _engine = File('build/windows/x64/runner/Release/libmpv-2.dll').absolute;

/// A 16 bit WAV file, so that the engine converts it like any film; [mask] says which speakers the channels are.
Future<String> _wav(Directory dir, String name, int channels, int mask, List<double> Function(double t) at, {int seconds = 3}) async {
  final n = _rate * seconds;
  final data = Int16List(n * channels);
  for (var i = 0; i < n; i++) {
    data.setAll(i * channels, [for (final v in at(i / _rate)) (v * 32767).round()]);
  }
  final head = ByteData(68);
  void text(int o, String s) => head.buffer.asUint8List().setAll(o, s.codeUnits);
  void u32(int o, int v) => head.setUint32(o, v, Endian.little);
  void u16(int o, int v) => head.setUint16(o, v, Endian.little);
  text(0, 'RIFF');
  u32(4, 60 + data.lengthInBytes);
  text(8, 'WAVEfmt ');
  u32(16, 40);
  u16(20, 0xFFFE);
  u16(22, channels);
  u32(24, _rate);
  u32(28, _rate * channels * 2);
  u16(32, channels * 2);
  u16(34, 16);
  u16(36, 22);
  u16(38, 16);
  u32(40, mask);
  head.buffer.asUint8List().setAll(44, [1, 0, 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xaa, 0, 0x38, 0x9b, 0x71]);
  text(60, 'data');
  u32(64, data.lengthInBytes);
  final f = File('${dir.path}/$name.wav');
  await f.writeAsBytes([...head.buffer.asUint8List(), ...data.buffer.asUint8List()]);
  return f.path;
}

double _sin(double f, double t, double a) => a * sin(2 * pi * f * t);

void main() {
  test('quiet and loud films come out alike', () async {
    MediaKit.ensureInitialized(libmpv: _engine.path);
    final dir = await Directory.systemTemp.createTemp('kodix_sound');
    addTearDown(() => dir.delete(recursive: true));
    Future<String> tone(String name, double v) =>
        _wav(dir, name, 2, 3, (t) => [_sin(1000, t, v), _sin(1000, t, v)], seconds: 10);
    final films = [
      await tone('soft', .03),
      await tone('strong', .9),
      // Surround sound with every speaker at full strength: the worst case for peaks.
      await _wav(dir, 'six', 6, 0x3F, (t) => List.filled(6, _sin(1000, t, .9)), seconds: 10),
    ];

    /// Plays into a file and returns the samples of the left speaker.
    /// [then] switches the boost once playback runs, as the player's menu does.
    Future<List<double>> render(String file, SoundBoost boost, {SoundBoost? then, bool stereo = false, bool light = false}) async {
      final out = File('$file.${boost.name}${then?.name ?? ''}$stereo$light.raw');
      final player = Player();
      final native = player.platform! as NativePlayer;
      final settings = {
        'ao': 'pcm',
        'ao-pcm-file': out.path,
        'ao-pcm-waveheader': 'no',
        'audio-channels': 'stereo',
        'audio-format': 'float',
        'audio-samplerate': '$_rate',
        ...boost.engine(stereo: stereo, light: light),
      };
      for (final MapEntry(:key, :value) in settings.entries) {
        await native.setProperty(key, value);
      }
      final end = player.stream.completed.firstWhere((x) => x).timeout(const Duration(seconds: 15));
      await player.open(Media(file), play: then == null);
      if (then != null) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await applySound(native, then, playing: true, stereo: stereo, light: light);
        await player.play();
      }
      await end;
      await player.dispose();
      final all = Float32List.sublistView(await out.readAsBytes());
      return [for (var i = 0; i < all.length; i += 2) all[i]];
    }

    double level(List<double> s, double f, {int from = _rate}) {
      var a = 0.0, b = 0.0;
      for (var i = 0; i < _rate; i++) {
        a += s[i + from] * sin(2 * pi * f * i / _rate);
        b += s[i + from] * cos(2 * pi * f * i / _rate);
      }
      return 2 * sqrt(a * a + b * b) / _rate;
    }

    double db(double x, double y) => 20 * log(x / y) / ln10;

    double loudness(List<double> s) => db(level(s, 1000, from: _rate * 7), 1);
    // The way of Windows and the way of Android, both on this engine.
    for (final (stereo, light) in [(false, false), (true, false), (true, true)]) {
      final heard = <SoundBoost, List<double>>{};
      for (final b in SoundBoost.values) {
        final sounds = await Future.wait([for (final f in films) render(f, b, stereo: stereo, light: light)]);
        heard[b] = [for (final s in sounds) loudness(s)];
        final peaks = [for (final s in sounds) s.reduce(max)];
        // ignore: avoid_print
        print('${stereo ? 'Android' : 'Windows'}${light ? ' light' : ''} ${b.label}: ${heard[b]!.map((x) => x.toStringAsFixed(1)).toList()} dB, peaks ${peaks.map((x) => x.toStringAsFixed(2)).toList()}');
        if (stereo && b != SoundBoost.original) expect(peaks, everyElement(lessThan(1)), reason: 'nothing catches peaks on Android');
      }
      final [plain, even, louder] = [for (final b in SoundBoost.values) heard[b]!];
      expect(plain[1] - plain[0], greaterThan(25), reason: 'original stays as it is');
      expect(even[1] - even[0], closeTo(0, 1.5));
      expect(louder[1] - louder[0], closeTo(0, 1.5));
      expect(louder[0] - even[0], closeTo(4, 1));
      expect(even[1], lessThan(plain[1] - 5), reason: 'loud films come down');
      if (stereo) expect(even[2] - even[0], closeTo(0, 1.5), reason: 'surround films too');
      final turnedOn = await render(films[1], SoundBoost.original, then: SoundBoost.louder, stereo: stereo, light: light);
      expect(loudness(turnedOn), closeTo(even[1], 1.5), reason: 'switched during playback');
    }
  }, skip: !_engine.existsSync(), timeout: const Timeout(Duration(seconds: 90)));
}
