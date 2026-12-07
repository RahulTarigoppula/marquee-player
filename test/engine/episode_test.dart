// Which episode a file is, as Home, the player's title and the lock screen say it.
import 'package:marquee/engine/episode.dart';
import 'package:test/test.dart';

void main() {
  group('the episode a file name gives', () {
    test('reads a season and an episode, however they are written', () {
      expect(episodeTag('Severance.S02E03.1080p.WEB.h264-GRP.mkv'), 'S02E03');
      expect(episodeTag('severance.s2e3.mkv'), 'S02E03');
      expect(episodeTag('Severance - S02 E03 - Who Is Alive.mkv'), 'S02E03');
      expect(episodeTag('The Wire 2x03 Hot Shots.avi'), 'S02E03');
      expect(episodeTag('Show Season 2 Episode 3.mp4'), 'S02E03');
      expect(episodeTag('Show.S01E100.mkv'), 'S01E100');
    });

    test('reads an episode alone as E05', () {
      expect(episodeTag('Planet.Earth.E05.1080p.mkv'), 'E05');
      expect(episodeTag('Cosmos Episode 5.mkv'), 'E05');
      expect(episodeTag('Cosmos - Ep 12.mkv'), 'E12');
      expect(episodeTag('cosmos.ep.7.mkv'), 'E07');
    });

    test("reads a fansub's bare number", () {
      expect(episodeTag('[SubsPlease] Sousou no Frieren - 05 (1080p) [ABCD1234].mkv'), 'E05');
    });

    test('names no episode for a film, a clip or a picture size', () {
      expect(episodeTag('The.Third.Man.1949.1080p.BluRay.x264-AMIABLE.mkv'), isNull);
      expect(episodeTag('holiday_2024_beach.mp4'), isNull);
      expect(episodeTag('clip 1920x1080.mp4'), isNull);
      expect(episodeTag('Blade.Runner.2049.x264.mkv'), isNull);
      expect(episodeTag('E.T.1982.mkv'), isNull);
      expect(episodeTag('Severance.S02E03.en.srt'), isNull);
      expect(episodeTag(''), isNull);
    });

    test('answers the same for the same name, asked twice', () {
      const name = 'Severance.S02E04.mkv';
      expect(episodeTag(name), 'S02E04');
      expect(episodeTag(name), 'S02E04');
      expect(episodeTag('plain.mkv'), isNull);
      expect(episodeTag('plain.mkv'), isNull);
    });

    test('still answers after more names than it remembers', () {
      for (var i = 0; i < 8200; i++) {
        episodeTag('Filler.S01E01.$i.mkv');
      }
      expect(episodeTag('Severance.S02E03.mkv'), 'S02E03');
    });
  });

  group('a title with its episode', () {
    test('formats a season and an episode, or an episode alone', () {
      expect(episodeTagOf(season: 2, episode: 3), 'S02E03');
      expect(episodeTagOf(episode: 5), 'E05');
      expect(episodeTagOf(season: 1, episode: 100), 'S01E100');
      expect(episodeTagOf(season: 2), isNull);
      expect(episodeTagOf(), isNull);
    });

    test('adds the episode after the title', () {
      expect(withEpisodeTag('Severance', 'Severance.S02E03.1080p.mkv'), 'Severance S02E03');
      expect(withEpisodeTag('Planet Earth', 'Planet.Earth.E05.mkv'), 'Planet Earth E05');
    });

    test('does not say it twice', () {
      expect(withEpisodeTag('Severance S02E03', 'Severance.S02E03.mkv'), 'Severance S02E03');
      expect(withEpisodeTag('Severance s02e03', 'Severance.S02E03.mkv'), 'Severance s02e03');
    });

    test('leaves a film alone', () {
      expect(withEpisodeTag('The Third Man', 'The.Third.Man.1949.mkv'), 'The Third Man');
    });

    test("uses the folder's episode when the file's own name has none", () {
      expect(withEpisodeTag('Severance', 'video.mkv', season: 2, episode: 3), 'Severance S02E03');
      // The file's own name wins when it has one.
      expect(
        withEpisodeTag('Severance', 'Severance.S02E04.mkv', season: 2, episode: 3),
        'Severance S02E04',
      );
    });
  });
}
