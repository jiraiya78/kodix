// Times opening a share the way Kodix does, with the saved password.
// Run: dart run tool/connect_check.dart "\\server\share"
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:kodix/net/smb_login.dart';

Future<void> main(List<String> args) async {
  final w = Stopwatch()..start();
  await SmbLogin.connectSaved([args[0]]);
  print('${args[0]}: signed in after ${w.elapsedMilliseconds} ms');
  w.reset();
  final n = await Directory(args[0]).list().length;
  print('  listed $n entries in ${w.elapsedMilliseconds} ms');
}
