import 'package:flutter/foundation.dart';

import 'data/library.dart';
import 'data/updater.dart';
import 'net/stream_server.dart';

/// Services created once in main().
late Library library;
late final StreamServer streams;
final updater = Updater();

/// Colour of whatever the viewer is looking at; the whole room follows it.
final ambient = ValueNotifier<int>(0xFF2A3140);

/// False while the player hides its controls.
final chromeVisible = ValueNotifier<bool>(true);
final fullscreen = ValueNotifier<bool>(false);
