// Takes a frame from each video in a folder, through the same reader the app uses.
//   flutter build windows --release -t tool/thumbnail_check.dart
//   then: KODIX_CHECK=<folder or web folder, with KODIX_USER and KODIX_PASSWORD> KODIX_OUT=<folder> build\windows\x64\runner\Release\kodix.exe
// It replaces kodix.exe in the build folder, so build the app again afterwards.
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:kodix/data/thumbnails.dart';
import 'package:kodix/net/files.dart';
import 'package:kodix/net/smb_login.dart';
import 'package:kodix/net/stream_server.dart';
import 'package:media_kit/media_kit.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final from = Platform.environment['KODIX_CHECK'] ?? '';
  final user = Platform.environment['KODIX_USER'];
  if (user != null) await SmbLogin.save(from, user, Platform.environment['KODIX_PASSWORD']!);
  Stream<String> under(String folder) async* {
    final listed = await listFolder(folder);
    yield* Stream.fromIterable(listed.files);
    for (final d in listed.folders) {
      yield* under(d);
    }
  }

  final out = Directory(Platform.environment['KODIX_OUT']!)..createSync(recursive: true);
  final streams = await StreamServer.start();
  Thumbnails.filter = Platform.environment['KODIX_FILTER'] ?? Thumbnails.filter;
  final made = Thumbnails(out, open: streams.peekUrl, done: streams.release);
  final log = File('${out.path}/log.txt')..writeAsStringSync('');
  // KODIX_FILES: only these, separated by |.
  final only = Platform.environment['KODIX_FILES'];
  await for (final path in only == null ? under(from) : Stream.fromIterable(only.split('|'))) {
    if (!RegExp(r'\.(mkv|mp4|avi|wmv|rmvb|mpg|ts|m4v)$', caseSensitive: false).hasMatch(path)) continue;
    final clock = Stopwatch()..start();
    final got = await made.of(path);
    log.writeAsStringSync('${clock.elapsedMilliseconds} ms  ${got?.lengthSync()}  $path\n', mode: FileMode.append);
  }
  if (user != null) SmbLogin.forget(SmbLogin.serverOf(from)!);
  exit(0);
}
