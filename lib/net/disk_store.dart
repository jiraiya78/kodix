import 'dart:io';
import 'dart:typed_data';

/// Part of a film, kept in a temporary file: far more than fits in memory.
///
/// A full or failing disk only costs the extra buffer, never the film.
class DiskStore {
  DiskStore(this.file, this.blockSize, this.slots);
  final File file;
  final int blockSize, slots;

  RandomAccessFile? _io;
  bool _broken = false;
  final _slotOf = <int, int>{};
  final _length = <int, int>{};
  List<int> _free = [];
  int _used = 0;

  /// Changes when everything is thrown away, so late writes are not believed.
  int _age = 0;

  // One file handle, so one operation after another.
  Future<void> _queue = Future.value();

  /// Blocks fetched ahead; the rest of the room holds what was just played.
  int get ahead => slots * 7 ~/ 8;
  bool get usable => !_broken && slots >= 8;
  bool has(int block) => _slotOf.containsKey(block);

  Future<T?> _run<T>(Future<T> Function() work) {
    final done = _queue.then<T?>((_) async {
      try {
        return await work();
      } on FileSystemException {
        _broken = true;
        _forget();
        await _delete();
        return null;
      }
    });
    _queue = done.then((_) {});
    return done;
  }

  Future<Uint8List?> read(int block) async {
    final slot = _slotOf[block], length = _length[block];
    if (slot == null || length == null) return null;
    final data = await _run(() async {
      final io = _io;
      if (io == null) return Uint8List(0);
      await io.setPosition(slot * blockSize);
      return io.read(length);
    });
    return data?.length == length ? data : null;
  }

  /// Keeps a block. [at] is where the film plays; what lies furthest behind it goes first.
  Future<void> put(int block, Uint8List data, int at) async {
    if (!usable || has(block)) return;
    final slot = _free.isNotEmpty ? _free.removeLast() : (_used < slots ? _used++ : _reuse(at));
    if (slot == null) return;
    final age = _age;
    final ok = await _run(() async {
      final io = _io ??= await _create();
      await io.setPosition(slot * blockSize);
      await io.writeFrom(data);
      return true;
    });
    if (ok != true || age != _age) return;
    _slotOf[block] = slot;
    _length[block] = data.length;
  }

  Future<RandomAccessFile> _create() async {
    await file.parent.create(recursive: true);
    return file.open(mode: FileMode.write);
  }

  int? _reuse(int at) {
    int? first, last;
    for (final b in _slotOf.keys) {
      if (first == null || b < first) first = b;
      if (last == null || b > last) last = b;
    }
    final gone = first != null && first < at ? first : (last != null && last > at + ahead ? last : null);
    if (gone == null) return null;
    _length.remove(gone);
    return _slotOf.remove(gone);
  }

  void _forget() {
    _age++;
    _slotOf.clear();
    _length.clear();
    _free = [];
    _used = 0;
  }

  /// Gives the space back.
  Future<void> clear() async {
    _forget();
    await _run(_delete);
  }

  Future<void> _delete() async {
    final io = _io;
    if (io == null) return;
    _io = null;
    try {
      await io.close();
      await file.delete();
    } on FileSystemException {
      // The next start clears the folder.
    }
  }
}
