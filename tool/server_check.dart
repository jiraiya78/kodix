// Read-only check of a real folder: scan time, then read speed on its largest video.
// Run: dart run tool/server_check.dart "\\server\share"
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:kodix/data/models.dart';
import 'package:kodix/data/scanner.dart';
import 'package:kodix/net/parallel_reader.dart';
import 'package:kodix/net/smb_login.dart';

const mb = 1 << 20;

Future<void> main(List<String> args) async {
  final kind = args.length > 1 ? SourceKind.values.byName(args[1]) : SourceKind.movies;
  await SmbLogin.connectSaved([args[0]]);
  var w = Stopwatch()..start();
  final r = (await scan([MediaSource(args[0], kind)], (_, _) {}))!;
  final items = [for (final t in r.titles) ...t.items];
  print('Scan: ${r.titles.length} titles, ${items.length} videos in ${w.elapsedMilliseconds} ms');
  print('Series: ${r.titles.where((t) => t.isSeries).length}, unreadable folders: ${r.failedDirs.length}');
  print('With year: ${r.titles.where((t) => t.year != null).length}, with subtitles: ${items.where((i) => i.subtitles.isNotEmpty).length}');
  print('With local poster: ${r.titles.where((t) => t.extras.poster != null).length}, with nfo: ${r.titles.where((t) => t.extras.nfo != null).length}');
  for (final t in r.titles.take(40)) {
    print('  ${t.name} (${t.year})${t.isSeries ? ' series ${t.items.length} ep' : ''}');
  }
  if (items.isEmpty) return;

  var path = items.first.path, size = 0;
  for (final i in items.take(40)) {
    final n = await File(i.path).length();
    if (n > size) (path, size) = (i.path, n);
  }
  print('Speed test on a ${size ~/ mb} MB file');
  // Each run reads a part nobody read before, so no cache can flatter it. Order alternates.
  const chunk = 48 * mb;
  Future<double> kodi(int from) async {
    final f = await File(path).open();
    final t = Stopwatch()..start();
    var done = 0;
    await f.setPosition(from);
    while (done < chunk && t.elapsed.inSeconds < 10) {
      final got = (await f.read(128 * 1024)).length;
      if (got == 0) break;
      done += got;
    }
    await f.close();
    return done / t.elapsedMicroseconds;
  }

  Future<double> ours(int from) async {
    final p = ParallelReader(path, readAhead: 24);
    final t = Stopwatch()..start();
    var done = 0;
    await for (final b in p.read(from, from + chunk)) {
      done += b.length;
      if (t.elapsed.inSeconds >= 10) break;
    }
    final speed = done / t.elapsedMicroseconds;
    await p.dispose();
    return speed;
  }

  final step = size ~/ 7;
  if (step < chunk) return print('File too small for a fair comparison');
  for (var i = 0; i < 3; i++) {
    final a = step * (2 * i), b = step * (2 * i + 1);
    final (double k, double o) = i.isEven ? (await kodi(a), await ours(b)) : (await kodi(b), await ours(a));
    print('  Kodi pattern ${k.toStringAsFixed(1)} MB/s, Kodix ${o.toStringAsFixed(1)} MB/s');
  }
  // Jumps to places nobody read yet, while read-ahead keeps running as it does in a film.
  for (final kb in [1024, 512, 256]) {
    final p = ParallelReader(path, blockSize: kb * 1024, readAhead: 24 * 1024 ~/ kb);
    await p.read(0, 1).first;
    final times = <int>[];
    for (var i = 0; i < 9; i++) {
      final at = (size * ((i * 37 + kb ~/ 100) % 97 + 1)) ~/ 99;
      w = Stopwatch()..start();
      await p.read(at, at + 1).first;
      times.add(w.elapsedMilliseconds);
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    times.sort();
    print('Jump with $kb KB blocks: middle value ${times[4]} ms, slowest ${times.last} ms');
    await p.dispose();
  }
}
