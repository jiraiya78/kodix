import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:media_kit/generated/libmpv/bindings.dart' as gen;
import 'package:media_kit/media_kit.dart';
// ignore: implementation_imports
import 'package:media_kit/src/player/native/core/native_library.dart';

/// The picture [player] shows, as JPEG; null when there is none yet.
///
/// Not media_kit's own screenshot: on 32-bit Android it reads the size of the
/// picture from the wrong place, and every picture fails.
Future<Uint8List?> frameOf(Player player) async {
  final handle = await player.handle;
  final library = NativeLibrary.path;
  return Isolate.run(() => _grab(library, handle));
}

Uint8List? _grab(String library, int handle) {
  final mpv = gen.MPV(DynamicLibrary.open(library));
  return using((arena) {
    // The list of arguments ends with a null.
    final args = arena<Pointer<Utf8>>(3);
    args[0] = 'screenshot-raw'.toNativeUtf8(allocator: arena);
    args[1] = 'video'.toNativeUtf8(allocator: arena);
    args[2] = nullptr;
    final result = arena<gen.mpv_node>();
    if (mpv.mpv_command_ret(Pointer.fromAddress(handle), args.cast(), result) < 0) return null;
    try {
      if (result.ref.format != gen.mpv_format.MPV_FORMAT_NODE_MAP) return null;
      int? width, height, stride;
      Pointer<Uint8>? data;
      final map = result.ref.u.list.ref;
      for (var i = 0; i < map.num; i++) {
        final key = map.keys[i].cast<Utf8>().toDartString();
        final value = map.values[i];
        if (value.format == gen.mpv_format.MPV_FORMAT_INT64) {
          if (key == 'w') width = value.u.int64;
          if (key == 'h') height = value.u.int64;
          if (key == 'stride') stride = value.u.int64;
        } else if (value.format == gen.mpv_format.MPV_FORMAT_BYTE_ARRAY && key == 'data') {
          // Only the address is taken; how much there is follows from the rows.
          data = value.u.ba.ref.data.cast();
        }
      }
      if (width == null || height == null || stride == null || data == null) return null;
      // Four bytes a pixel: blue, green, red and one unused.
      final bytes = data.asTypedList(stride * height);
      final picture = img.Image(width: width, height: height, numChannels: 3);
      for (final pixel in picture) {
        final i = pixel.y * stride + pixel.x * 4;
        pixel
          ..b = bytes[i]
          ..g = bytes[i + 1]
          ..r = bytes[i + 2];
      }
      return img.encodeJpg(picture, quality: 85);
    } finally {
      mpv.mpv_free_node_contents(result);
    }
  });
}
