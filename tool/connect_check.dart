// Times opening a share the way Kodix does. Run: dart run tool/connect_check.dart "\\server\share"
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:kodix/net/smb_login.dart';

Future<void> main(List<String> args) async {
  final w = Stopwatch()..start();
  final code = await SmbLogin.connect(args[0]);
  print('${args[0]}: code $code after ${w.elapsedMilliseconds} ms (${smbProblem(code) ?? 'connected'})');
  if (code != 0) return;
  w.reset();
  final n = await Directory(args[0]).list().length;
  print('  listed $n entries in ${w.elapsedMilliseconds} ms');
}
