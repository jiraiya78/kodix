import 'package:flutter_test/flutter_test.dart';
import 'package:kodix/data/models.dart';
import 'package:kodix/data/name_parser.dart';
import 'package:kodix/data/tmdb.dart';

void main() {
  test('a season said in the name or folder is kept', () {
    final e = parseEpisode('[Subs] Night Garden S2 - 01 [1080p]', many: true)!;
    expect((e.showFromFile, e.season, e.episode), ('Night Garden', 2, 1));
    expect(parseEpisode('Show - 03', many: true, saidSeason: seasonSaid('Show Season 2'))!.season, 2);
    expect(parseEpisode('Show - 03', many: true, folderSeason: 3, saidSeason: 2)!.season, 3);
    expect(parseEpisode('Show - 01', many: true, saidSeason: seasonSaid('[X] Night Garden'))!.season, 1);
    expect(seasonSaid('Show S1-S3'), isNull);
    expect(seasonSaid('Night Garden S2 [1080p]'), 2);
    final two = parseEpisode('[Subs] Night Garden S2 - (11+12) [1080p]', many: true)!;
    expect((two.season, two.episode, two.name), (2, 11, 'Episodes 11+12'));
    expect(parseShowFolder('Night Garden S2').title, 'Night Garden');
  });

  test('numbers after a double episode are brought back to TMDB\'s', () {
    VideoItem item(int n, [String? name]) => VideoItem(path: '$n', season: 2, episode: n, name: name);
    final files = [for (var n = 1; n <= 10; n++) item(n), item(11, 'Episodes 11+12'), for (var n = 13; n <= 22; n++) item(n)];
    final number = seasonNumbers(files, [for (var n = 1; n <= 20; n++) n])!;
    expect([number(1), number(10), number(12), number(13), number(22)], [1, 10, null, 11, 20]);
    // Missing files are not a reason to shift anything.
    expect(seasonNumbers([item(1), item(2), item(5)], [1, 2, 3, 4, 5]), isNull);
  });

  test('an episode read differently loses what was found for its old number', () {
    final old = Title(id: 's:x', isSeries: true, name: 'X', items: [VideoItem(path: 'a', season: 1, episode: 1, name: 'Old')..still = 'old.img'])..looked = true;
    final fresh = Title(id: 's:x', isSeries: true, name: 'X', items: [VideoItem(path: 'a', season: 2, episode: 1)])..copyDetailsFrom(old);
    expect((fresh.items.single.name, fresh.items.single.still, fresh.looked), (null, null, false));
  });
}
