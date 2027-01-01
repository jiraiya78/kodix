import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/data/preview.dart';
import 'package:kodix/data/trailers.dart';

void main() {
  test('scenes come from the first two thirds, never the ending', () {
    final clips = previewClips(const Duration(minutes: 100));
    expect(clips.map((c) => c.inMinutes), [10, 21, 32, 43, 54, 65]);
    expect(previewClips(const Duration(seconds: 90)), isEmpty);
  });

  test('a preview does not start by itself over the web or for 4K on Android', () {
    expect(previewByItself('smb://s/f/Film (2020) 1080p.mkv', 4 << 30, android: true), isTrue);
    expect(previewByItself('smb://s/f/Film 2160p.mkv', 4 << 30, android: true), isFalse);
    expect(previewByItself('smb://s/f/Film.mkv', 40 << 30, android: true), isFalse);
    expect(previewByItself(r'\\s\f\Film 2160p.mkv', 40 << 30, android: false), isTrue);
    expect(previewByItself('https://host/dav/Film.mkv', 1, android: false), isFalse);
  });

  test('the official trailer wins over teasers and other sites', () {
    Map<String, dynamic> v(String type, String key, {bool official = true, String site = 'YouTube'}) =>
        {'type': type, 'key': key, 'official': official, 'site': site, 'iso_639_1': 'en'};
    expect(pickTrailer([v('Teaser', 'teaser1'), v('Trailer', 'fanmade', official: false), v('Trailer', 'official1')]), 'official1');
    expect(pickTrailer([v('Clip', 'clip111'), v('Trailer', 'vimeo11', site: 'Vimeo'), v('Trailer', 'bad key&x=1')]), isNull);
  });
}
