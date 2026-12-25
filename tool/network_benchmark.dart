// ignore_for_file: avoid_print
// Compares Kodi's read pattern with ours on a simulated WiFi link.
// Run: dart run tool/network_benchmark.dart
import 'dart:math';
import 'dart:typed_data';

import 'package:kodix/net/parallel_reader.dart';
import 'package:kodix/net/random_reader.dart';

/// Every request waits [latencyMs], then shares one link of [mbPerSecond].
class Link {
  Link(this.latencyMs, this.mbPerSecond);
  final int latencyMs;
  final double mbPerSecond;
  final _clock = Stopwatch()..start();
  double _freeAt = 0;

  Future<void> request(int bytes) async {
    await _until(_clock.elapsedMicroseconds + latencyMs * 1000.0);
    final from = max(_freeAt, _clock.elapsedMicroseconds.toDouble());
    _freeAt = from + bytes / mbPerSecond;
    await _until(_freeAt);
  }

  Future<void> _until(double us) async {
    // Yields instead of sleeping: Windows rounds short timers up to about 15 ms.
    while (_clock.elapsedMicroseconds < us) {
      await Future<void>(() {});
    }
  }
}

class LinkReader implements RandomReader {
  LinkReader(this.link, this.size);
  final Link link;
  final int size;
  @override
  Future<int> length() async => size;
  @override
  Future<Uint8List> readAt(int o, int n) async {
    await link.request(n);
    return Uint8List(n);
  }

  @override
  Future<void> close() async {}
}

Future<void> main() async {
  const size = 48 << 20;
  print('Link capped at 35 MB/s, 48 MB read');
  print('delay | Kodi: 128 KB, one at a time | Kodix: 512 KB x 6');
  for (final ms in [5, 20, 50]) {
    final kodi = LinkReader(Link(ms, 35), size);
    var w = Stopwatch()..start();
    for (var o = 0; o < size; o += 128 * 1024) {
      await kodi.readAt(o, 128 * 1024);
    }
    final a = size / w.elapsedMicroseconds;
    final link = Link(ms, 35);
    final ours = ParallelReader('x', open: (_) async => LinkReader(link, size));
    w = Stopwatch()..start();
    await ours.read(0, size).drain<void>();
    final b = size / w.elapsedMicroseconds;
    print('${'$ms'.padLeft(3)} ms | ${a.toStringAsFixed(1).padLeft(5)} MB/s | ${b.toStringAsFixed(1).padLeft(5)} MB/s');
  }
}
