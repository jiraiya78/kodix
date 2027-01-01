import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/legacy.dart';

import 'app.dart';
import 'data/library.dart';
import 'data/preview.dart';
import 'data/thumbnails.dart';
import 'data/updater.dart';
import 'data/version.dart';
import 'net/device.dart';
import 'net/smb_channel.dart';
import 'net/smb_login.dart';
import 'net/stream_server.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/window_frame.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSizeBytes = (Platform.isAndroid ? 120 : 400) << 20;

  // KODIX_DATA points tests and demos at their own library.
  final custom = Platform.environment['KODIX_DATA'];
  final root = Directory(custom ?? p.join((await getApplicationSupportDirectory()).path, 'library'));
  await root.create(recursive: true);
  SmbChannel.attachMain();
  await SmbLogin.load();
  library = Library(root, prepareIsolate: SmbChannel.forIsolate(), builtInKey: builtInTmdbKey);
  final buffer = await filmBuffer();
  streams = await StreamServer.start(prepare: SmbChannel.forIsolate(), disk: buffer.folder, diskBytes: buffer.bytes);
  library.onArtReplaced = () => PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();
  await library.load();
  previews = Previews();
  thumbnails = Thumbnails(
    Directory(p.join(root.path, 'art')),
    open: (path) => streams.peekUrl(library.downloads.sourceOf(path)),
  );
  beforeExit = library.flush;

  if (Platform.isWindows) {
    await windowManager.ensureInitialized();
    const options = WindowOptions(
      size: Size(1440, 860),
      minimumSize: Size(960, 600),
      center: true,
      title: 'Kodix',
      titleBarStyle: TitleBarStyle.hidden,
      backgroundColor: Color(0xFF0B0D12),
    );
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
    });
  }
  if (Platform.isAndroid) showRemoteFocus();
  runApp(const KodixApp());
  // The saved library is already on screen; changes on the server slot in later.
  library.refresh();
  // Carries on where the last run stopped.
  library.downloads.start();
  if (library.autoUpdate) updater.check(quiet: true);
}

/// Follows the device's text size, up to what the layout can hold.
Widget capTextSize(BuildContext context, Widget? child) =>
    MediaQuery.withClampedTextScaling(maxScaleFactor: 1.2, child: child!);

class KodixApp extends StatelessWidget {
  const KodixApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Kodix',
    debugShowCheckedModeBanner: false,
    theme: kodixTheme(),
    scrollBehavior: const KodixScroll(),
    builder: (context, child) => WindowFrame(child: capTextSize(context, child)),
    home: const Shell(),
  );
}
