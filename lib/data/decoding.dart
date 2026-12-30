import 'package:path/path.dart' as p;

const _old = {'.avi', '.divx', '.wmv', '.flv', '.vob', '.mpg', '.mpeg', '.rmvb', '.ogm', '.3gp'};

/// Whether the processor should decode this file instead of the video chip.
///
/// Files in old containers often lack what the chips in phones and TV boxes
/// insist on: a codec header, time stamps, a truthful level. They fail there
/// without an error. Their pictures are small, so the processor manages easily.
bool processorDecodes(String path, {required bool android, required bool asked}) =>
    asked || (android && _old.contains(p.extension(path).toLowerCase()));

/// Devices too slow to decode their way to an exact spot after a jump.
/// The Xiaomi Mi Box S calls itself MIBOX4.
bool jumpsToWholePictures(String model) => model.trim().startsWith('MIBOX');
