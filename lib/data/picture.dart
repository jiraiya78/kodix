import 'dart:math';
import 'dart:ui';

/// How much work goes into the picture.
enum PictureQuality {
  automatic('Automatic'),
  high('High'),
  fast('Fast');

  const PictureQuality(this.label);
  final String label;

  static String about({required bool android}) => android
      ? 'High sharpens films smaller than the screen and smooths stripes in skies and dark scenes. '
            'It needs a quick phone or TV box and more battery. Automatic is the same as Fast here; try High.'
      : 'Automatic sharpens films smaller than the screen and smooths stripes in skies and dark scenes, '
            'and steps down by itself if this PC is too slow for it.';

  /// What automatic stands for: never fast or high by surprise.
  PictureQuality on({required bool android, bool tooHeavy = false}) =>
      this != automatic ? this : (android || tooHeavy ? fast : high);

  /// Engine settings. They only show at screen size: at the film's own size
  /// there is nothing to scale (see [fitInside]).
  Map<String, String> get engine {
    final good = this != fast;
    return {
      'scale': good ? 'ewa_lanczossharp' : 'bilinear',
      'cscale': good ? 'spline36' : 'bilinear',
      'dscale': good ? 'mitchell' : 'bilinear',
      'sigmoid-upscaling': good ? 'yes' : 'no',
      'correct-downscaling': good ? 'yes' : 'no',
      'linear-downscaling': good ? 'yes' : 'no',
      'deband': good ? 'yes' : 'no',
      'deband-iterations': '2',
      'deband-threshold': '35',
      'deband-range': '16',
      'deband-grain': '5',
      // The picture leaves the engine with 8 bits per colour, which it can't find out by itself.
      'dither-depth': '8',
    };
  }
}

/// The largest size with the film's shape that fits the screen.
Size? fitInside(Size film, Size screen) {
  if (film.isEmpty || screen.isEmpty) return null;
  final by = min(screen.width / film.width, screen.height / film.height);
  return Size(max(1, (film.width * by).roundToDouble()), max(1, (film.height * by).roundToDouble()));
}
