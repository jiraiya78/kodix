import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'disk_store.dart';
import 'random_reader.dart';

class _Cursor {
  _Cursor(this.block);
  int block;
}

/// Reads one file through several handles at once and keeps blocks in memory.
///
/// Kodi asks for 128 KB, waits a full round trip, then asks again, so its speed
/// is capped at chunk / latency. Keeping [parallel] large requests in flight
/// removes that cap: only the link's real bandwidth limits us.
class ParallelReader {
  ParallelReader(
    this.path, {
    this.open = FileReader.open,
    this.blockSize = 1 << 19,
    this.parallel = 6,
    this.readAhead = 192,
    this.maxBlocks = 512,
    this.giveUpAfter = const Duration(seconds: 45),
    this.disk,
  });

  final String path;
  final ReaderFactory open;
  final int blockSize;
  final int parallel;

  /// Blocks fetched ahead of the play position.
  final int readAhead;
  final int maxBlocks;
  final Duration giveUpAfter;

  /// Holds much more of the film than memory can, to ride out long WiFi drops.
  final DiskStore? disk;

  static const _pinTail = 4;
  int _pinHead = 8;

  final _cursors = <_Cursor>[];
  final _done = <int, Uint8List>{};
  final _pending = <int, Completer<Uint8List>>{};
  final _idle = <RandomReader>[];
  final _wantedOnce = <int>{};
  final _samples = <(int, int)>[];
  final _clock = Stopwatch()..start();
  int? _length;
  Future<int>? _lengthLoad;
  final _saving = <int>{};
  int _inFlight = 0, _urgent = 0;
  bool _disposed = false;

  bool get active => _cursors.isNotEmpty;
  int get lastUsedMs => _lastUsed;
  int _lastUsed = 0;

  Future<int> length() {
    if (_length != null) return Future.value(_length);
    return _lengthLoad ??= _loadLength().whenComplete(() => _lengthLoad = null);
  }

  Future<int> _loadLength() async {
    final r = await _take();
    try {
      _length = await r.length();
      _idle.add(r);
      return _length!;
    } catch (_) {
      unawaited(r.close());
      rethrow;
    }
  }

  int get _lastBlock => max(0, (_length! - 1) ~/ blockSize);

  /// Loads the start and end of the file so playback can begin at once
  /// (containers keep their index at one of the two).
  ///
  /// With [blocks] it loads that much of the start and keeps it for a few
  /// minutes: for the next episode, which is about to begin.
  Future<void> prefetch({int? blocks}) async {
    if (blocks != null) {
      _pinHead = max(_pinHead, blocks);
      _lastUsed = DateTime.now().millisecondsSinceEpoch + 240000;
    }
    await length();
    if (_length == 0) return;
    for (var i = 0; i < _pinHead; i++) {
      if (i <= _lastBlock) _wantedOnce.add(i);
    }
    for (var i = 0; i < _pinTail; i++) {
      if (_lastBlock - i >= 0) _wantedOnce.add(_lastBlock - i);
    }
    _pump();
  }

  Stream<Uint8List> read(int start, int end) async* {
    final total = await length();
    end = min(end, total);
    if (start >= end) return;
    final cursor = _Cursor(start ~/ blockSize);
    _cursors.add(cursor);
    try {
      var pos = start;
      while (pos < end) {
        cursor.block = pos ~/ blockSize;
        _lastUsed = DateTime.now().millisecondsSinceEpoch;
        final block = await _get(cursor.block);
        final from = pos - cursor.block * blockSize;
        if (from >= block.length) throw StateError('File is shorter than expected: $path');
        final to = min(block.length, from + (end - pos));
        yield Uint8List.sublistView(block, from, to);
        pos += to - from;
      }
    } finally {
      _cursors.remove(cursor);
    }
  }

  Future<Uint8List> _get(int block) {
    final ready = _done[block];
    if (ready != null) {
      _pump();
      return Future.value(ready);
    }
    final waiting = _pending[block];
    if (waiting != null) {
      _pump();
      return waiting.future;
    }
    // Needed right now, after a jump: it gets the whole link to itself, and
    // read-ahead resumes once it has arrived.
    _urgent++;
    return _fetch(block).whenComplete(() {
      _urgent--;
      _pump();
    });
  }

  int? _next() {
    for (final c in _cursors.reversed) {
      final stop = min(c.block + readAhead, _lastBlock);
      for (var b = c.block; b <= stop; b++) {
        if (!_done.containsKey(b) && !_pending.containsKey(b)) return b;
      }
    }
    while (_wantedOnce.isNotEmpty) {
      final b = _wantedOnce.first;
      _wantedOnce.remove(b);
      if (!_done.containsKey(b) && !_pending.containsKey(b)) return b;
    }
    return null;
  }

  void _pump() {
    if (_disposed || _length == null || _urgent > 0) return;
    while (_inFlight < parallel) {
      final b = _next();
      if (b == null) break;
      // Read-ahead failures surface when the block is really needed.
      _fetch(b).ignore();
    }
    // Only once memory is full, and with few requests, so jumps stay quick.
    while (_inFlight < parallel && _saving.length < 2) {
      final b = _nextForDisk();
      if (b == null) return;
      _save(b).ignore();
    }
  }

  int? _nextForDisk() {
    final d = disk;
    if (d == null || !d.usable || _cursors.isEmpty) return null;
    final at = _cursors.last.block;
    final stop = min(at + d.ahead, _lastBlock);
    for (var b = at + readAhead + 1; b <= stop; b++) {
      if (!d.has(b) && !_done.containsKey(b) && !_pending.containsKey(b) && !_saving.contains(b)) return b;
    }
    return null;
  }

  Future<void> _save(int block) async {
    _saving.add(block);
    _inFlight++;
    try {
      final data = await _load(block);
      _sample(data);
      if (_cursors.isNotEmpty) await disk!.put(block, data, _cursors.last.block);
    } finally {
      _saving.remove(block);
      _inFlight--;
      _pump();
    }
  }

  void _sample(Uint8List data) {
    _samples.add((_clock.elapsedMilliseconds, data.length));
    if (_samples.length > 64) _samples.removeAt(0);
  }

  Future<Uint8List> _fetch(int block) {
    final c = Completer<Uint8List>();
    _pending[block] = c;
    _inFlight++;
    _loadAny(block).then((data) {
      _done[block] = data;
      _evict();
      c.complete(data);
    }, onError: (Object e, StackTrace s) {
      c.completeError(e, s);
    }).whenComplete(() {
      _pending.remove(block);
      _inFlight--;
      _pump();
    });
    return c.future;
  }

  Future<Uint8List> _loadAny(int block) async {
    final kept = await disk?.read(block);
    if (kept != null) return kept;
    final data = await _load(block);
    _sample(data);
    return data;
  }

  Future<Uint8List> _load(int block) async {
    final offset = block * blockSize;
    final want = min(blockSize, _length! - offset);
    final started = _clock.elapsed;
    var wait = const Duration(milliseconds: 200);
    while (true) {
      RandomReader? r;
      try {
        r = await _take();
        final data = await r.readAt(offset, want);
        if (data.length < want) throw StateError('Short read at $offset');
        if (_disposed) {
          unawaited(r.close());
        } else {
          _idle.add(r);
        }
        return data;
      } catch (_) {
        // A WiFi drop kills handles, so retry on a fresh one instead of stopping the film.
        if (r != null) unawaited(r.close());
        if (_disposed || _clock.elapsed - started > giveUpAfter) rethrow;
        await Future<void>.delayed(wait);
        if (wait < const Duration(seconds: 3)) wait *= 2;
      }
    }
  }

  Future<RandomReader> _take() async => _idle.isNotEmpty ? _idle.removeLast() : await open(path);

  bool _pinned(int b) => b < _pinHead || b > _lastBlock - _pinTail;

  void _evict() {
    while (_done.length > maxBlocks) {
      int? worst;
      var worstScore = -1;
      for (final b in _done.keys) {
        if (_pinned(b)) continue;
        var score = 1 << 40;
        for (final c in _cursors) {
          final d = b - c.block;
          score = min(score, d >= 0 && d <= readAhead ? 0 : d.abs());
        }
        if (score > worstScore) {
          worstScore = score;
          worst = b;
        }
      }
      if (worst == null || worstScore == 0) return;
      _done.remove(worst);
    }
  }

  /// Frees memory and lets go of the file on the server.
  Future<void> rest() async {
    if (active) return;
    _pinHead = 8;
    await disk?.clear();
    if (_length != null) _done.removeWhere((b, _) => !_pinned(b));
    final close = List.of(_idle);
    _idle.clear();
    await Future.wait(close.map((r) => r.close()));
  }

  Future<void> dispose() async {
    _disposed = true;
    _cursors.clear();
    _done.clear();
    await disk?.clear();
    final close = List.of(_idle);
    _idle.clear();
    await Future.wait(close.map((r) => r.close()));
  }

  Map<String, num> stats() {
    var ahead = 0;
    if (_cursors.isNotEmpty) {
      var b = _cursors.last.block;
      while (_done.containsKey(b) || (disk?.has(b) ?? false)) {
        ahead += blockSize;
        b++;
      }
    }
    final now = _clock.elapsedMilliseconds;
    final recent = _samples.where((s) => now - s.$1 < 5000).toList();
    final bytes = recent.fold<int>(0, (a, s) => a + s.$2);
    final span = recent.isEmpty ? 1 : max(250, now - recent.first.$1);
    return {'aheadBytes': ahead, 'bytesPerSecond': bytes * 1000 ~/ span, 'inFlight': _inFlight};
  }
}
