import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../net/device.dart';
import 'version.dart';

enum UpdateStage { idle, checking, current, available, downloading, installing, failed }

/// One file of a release that suits this device.
class Update {
  const Update(this.version, this.notes, this.file, this.size, this.sha256);
  final String version, notes, sha256;
  final Uri file;
  final int size;
}

/// Finds, downloads and installs new versions from the releases on GitHub.
class Updater extends ChangeNotifier {
  Updater({Uri? feed, this.version = appVersion, this.install = _install})
    : feed = feed ?? Uri.https('api.github.com', '/repos/$updateRepository/releases/latest');
  final Uri feed;
  final String version;

  /// Hands the checked download over to the system.
  final Future<void> Function(File download) install;

  UpdateStage stage = UpdateStage.idle;
  Update? update;
  String problem = '';

  /// Share of the download that has arrived.
  double progress = 0;

  bool get busy => const [UpdateStage.checking, UpdateStage.downloading, UpdateStage.installing].contains(stage);

  void _set(UpdateStage s, [String why = '']) {
    stage = s;
    problem = why;
    notifyListeners();
  }

  /// [quiet]: a check nobody asked for, so failing is not worth a message.
  Future<void> check({bool quiet = false}) async {
    if (busy) return;
    _set(UpdateStage.checking);
    final web = _client();
    try {
      final reply = await _get(web, feed).timeout(const Duration(seconds: 20));
      if (reply.statusCode != 200) throw HttpException('status ${reply.statusCode}');
      final text = await utf8.decodeStream(reply).timeout(const Duration(seconds: 20));
      update = pickUpdate(jsonDecode(text) as Map<String, dynamic>, version, await _wanted());
      _set(update == null ? UpdateStage.current : UpdateStage.available);
    } on Exception catch (e) {
      debugPrint('Update check: $e');
      _set(
        quiet ? UpdateStage.idle : UpdateStage.failed,
        'Can\'t reach GitHub to look for updates. Check the internet connection and try again.',
      );
    } finally {
      web.close(force: true);
    }
  }

  Future<void> start() async {
    final u = update;
    if (u == null || busy) return;
    progress = 0;
    _set(UpdateStage.downloading);
    final web = _client();
    final folder = Directory(p.join(Directory.systemTemp.path, 'kodix-update'));
    try {
      if (await folder.exists()) await folder.delete(recursive: true);
      await folder.create(recursive: true);
      final file = File(p.join(folder.path, p.basename(u.file.path)));
      final reply = await _get(web, u.file).timeout(const Duration(seconds: 30));
      if (reply.statusCode != 200) throw HttpException('status ${reply.statusCode}');
      var have = 0, shown = 0;
      final out = file.openWrite();
      try {
        await for (final part in reply.timeout(const Duration(seconds: 30))) {
          out.add(part);
          have += part.length;
          final percent = u.size == 0 ? 0 : have * 100 ~/ u.size;
          if (percent == shown) continue;
          shown = percent;
          progress = (have / u.size).clamp(0, 1);
          notifyListeners();
          await out.flush();
        }
      } finally {
        await out.close();
      }
      if ('${await sha256.bind(file.openRead()).first}' != u.sha256) throw const FormatException('The download is damaged');
      _set(UpdateStage.installing);
      await install(file);
      // Android asks the viewer now. If they decline, the button is still there.
      _set(UpdateStage.available);
    } on Exception catch (e) {
      debugPrint('Update: $e');
      _set(UpdateStage.failed, switch (e) {
        FormatException() => 'The download arrived damaged, so it was not installed. Try again.',
        FileSystemException() =>
          'Kodix may not write to its own folder. Move it to another folder, or download the new version from github.com/$updateRepository.',
        _ => 'The update could not be installed. Check the internet connection and try again.',
      });
    } finally {
      web.close(force: true);
    }
  }

  static HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = 'Kodix';

  static Future<HttpClientResponse> _get(HttpClient web, Uri u) async => (await web.getUrl(u)).close();

  /// Endings of the files that suit this device, best first.
  static Future<List<String>> _wanted() async =>
      Platform.isWindows ? const ['-windows.zip'] : [if (await is64Bit()) '-arm64.apk', '.apk'];
}

/// The release in [release] when it is newer than [version] and has a file for this device.
Update? pickUpdate(Map<String, dynamic> release, String version, List<String> wanted) {
  final found = (release['tag_name'] as String).replaceFirst('v', '');
  if (!isNewer(found, version)) return null;
  final assets = (release['assets'] as List).cast<Map<String, dynamic>>();
  for (final end in wanted) {
    // "Kodix-1.0.0.apk" suits every device, "-arm64.apk" only some.
    final name = 'Kodix-$found$end';
    for (final a in assets) {
      final digest = a['digest'] as String? ?? '';
      if (a['name'] != name || !digest.startsWith('sha256:')) continue;
      return Update(
        found,
        (release['body'] as String? ?? '').trim(),
        Uri.parse(a['browser_download_url'] as String),
        a['size'] as int,
        digest.substring(7),
      );
    }
  }
  return null;
}

bool isNewer(String a, String b) {
  List<int> parts(String v) => [for (final x in v.split('+').first.split('.')) int.tryParse(x) ?? 0];
  final x = parts(a), y = parts(b);
  for (var i = 0; i < 3; i++) {
    final m = i < x.length ? x[i] : 0, n = i < y.length ? y[i] : 0;
    if (m != n) return m > n;
  }
  return false;
}

Future<void> _install(File download) async {
  if (Platform.isAndroid) return installApk(download.path);
  final app = File(Platform.resolvedExecutable).parent, fresh = Directory(p.join(download.parent.path, 'new'));
  // Fails here, before anything is changed, when the folder is protected.
  final probe = File(p.join(app.path, '.kodix-update'));
  await probe.writeAsString('');
  await probe.delete();
  await fresh.create();
  final system = p.join(Platform.environment['SystemRoot'] ?? r'C:\Windows', 'System32');
  final unpacked = await Process.run(p.join(system, 'tar.exe'), ['-xf', download.path, '-C', fresh.path]);
  if (unpacked.exitCode != 0 || !await File(p.join(fresh.path, 'kodix.exe')).exists()) {
    throw FormatException('Unpacking failed: ${unpacked.stderr}');
  }
  // A running program can't be replaced, so a small script waits for the end of this one.
  // Folders are handed over as variables, as script files can't hold every letter.
  final script = File(p.join(download.parent.path, 'update.cmd'));
  await script.writeAsString(
    [
      '@echo off',
      ':wait',
      'tasklist /nh /fi "PID eq %KODIX_PID%" | find "%KODIX_PID%" >nul && (ping -n 2 127.0.0.1 >nul & goto wait)',
      'robocopy "%KODIX_NEW%" "%KODIX_APP%" /E /R:10 /W:1 >nul',
      'start "" "%KODIX_APP%\\kodix.exe"',
      'rd /s /q "%KODIX_NEW%"',
    ].join('\r\n'),
  );
  await Process.start(
    p.join(system, 'cmd.exe'),
    ['/c', script.path],
    environment: {'KODIX_PID': '$pid', 'KODIX_NEW': fresh.path, 'KODIX_APP': app.path},
    mode: ProcessStartMode.detached,
  );
  await beforeExit();
  exit(0);
}

/// Saves what is still in memory; set in main().
Future<void> Function() beforeExit = () async {};
