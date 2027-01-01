import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

const _device = MethodChannel('kodix/device');

/// Where films are buffered, and how much of the free space that may take.
Future<({String folder, int bytes})> filmBuffer() async {
  final all = Directory(p.join(Directory.systemTemp.path, 'kodix-buffer'));
  try {
    // Left behind by a crash. Folders of another running Kodix are in use and stay.
    if (await all.exists()) {
      await for (final old in all.list()) {
        await old.delete(recursive: true).catchError((_) => old);
      }
    }
    await all.create(recursive: true);
    final free = await freeBytes(all.path);
    return (folder: p.join(all.path, '$pid'), bytes: min(free ~/ 5, Platform.isAndroid ? 512 << 20 : 2 << 30));
  } on Exception {
    return (folder: all.path, bytes: 0);
  }
}

/// Bytes that may still be written where [folder] is.
Future<int> freeBytes(String folder) async {
  if (Platform.isAndroid) return await _device.invokeMethod<int>('freeBytes', folder) ?? 0;
  if (!Platform.isWindows) return 0;
  final ask = DynamicLibrary.open('kernel32.dll').lookupFunction<
    Int32 Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>),
    int Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>)
  >('GetDiskFreeSpaceExW');
  final name = folder.toNativeUtf16(), free = calloc<Uint64>();
  try {
    return ask(name, free, nullptr, nullptr) == 0 ? 0 : free.value;
  } finally {
    calloc.free(name);
    calloc.free(free);
  }
}

/// Android: switches the screen to a rate that suits [rate] frames per second.
/// True when the viewer's TV is switching and shows nothing for a moment.
Future<bool> matchScreen(double rate) async {
  try {
    return await _device.invokeMethod<bool>('matchScreen', rate) ?? false;
  } on PlatformException {
    return false;
  }
}

Future<void> releaseScreen() async {
  try {
    await _device.invokeMethod<void>('releaseScreen');
  } on PlatformException {
    return;
  }
}

/// Android: whether the smaller package for 64-bit devices fits.
Future<bool> is64Bit() async => await _device.invokeMethod<bool>('is64Bit') ?? false;

/// Android: shows the system's question whether to install the package.
Future<void> installApk(String path) => _device.invokeMethod<void>('install', path);

/// Android: keeps Kodix running with the screen off while it downloads.
Future<void> keepDownloading(String name) => _tellDevice('keepDownloading', name);
Future<void> doneDownloading() => _tellDevice('doneDownloading');

Future<void> _tellDevice(String method, [Object? argument]) async {
  if (!Platform.isAndroid) return;
  try {
    await _device.invokeMethod<void>(method, argument);
  } on PlatformException {
    // The download goes on while the app is in view.
  }
}

/// A place downloads can go. [path] is Kodix's own folder there, which needs no
/// permission. [fat32] is null when the drive's format could not be told.
typedef Storage = ({String path, String name, bool removable, bool? fat32});

/// The largest file FAT32 can hold.
const fat32Limit = 0xFFFFFFFF;

/// Android: internal storage first, then SD cards and USB drives that are in.
/// Elsewhere there is no choice. Tests put their own in.
Future<List<Storage>> Function() storages = () async {
  if (!Platform.isAndroid) return const [];
  try {
    final all = await _device.invokeListMethod<Map<Object?, Object?>>('storages') ?? const [];
    return [
      for (final s in all)
        (path: s['path']! as String, name: s['name']! as String, removable: s['removable']! as bool, fat32: s['fat32'] as bool?),
    ];
  } on PlatformException {
    return const [];
  }
};

/// Opens a web address in the app made for it: YouTube on a phone or TV, the
/// browser on Windows. False when nothing would take it.
Future<bool> openWeb(String url) async {
  try {
    if (Platform.isAndroid) return await _device.invokeMethod<bool>('openWeb', url) ?? false;
    if (!Platform.isWindows) return false;
    await Process.start('rundll32', ['url.dll,FileProtocolHandler', url], mode: ProcessStartMode.detached);
    return true;
  } on Exception {
    return false;
  }
}
