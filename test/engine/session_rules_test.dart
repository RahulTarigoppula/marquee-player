// Small rules the open film follows: the order of several files handed over at once, which
// closing frame is worth keeping for Home, what the film says as it starts, and two lines of
// the video details overlay.
import 'package:marquee/engine/playback.dart';
import 'package:marquee/engine/sentences.dart';
import 'package:test/test.dart';

void main() {
  group('several files handed over at once', () {
    const queue = [r'D:\a\E03.mkv', r'D:\a\E01.mkv', r'E:\other\clip.mp4'];

    test('play in the order they were given, not the order of their names', () {
      expect(queueOrder(queue, queue[0]), (previous: null, next: queue[1], first: null));
      expect(queueOrder(queue, queue[1]), (previous: queue[0], next: queue[2], first: queue[0]));
      expect(queueOrder(queue, queue[2]), (previous: queue[1], next: null, first: queue[0]));
    });

    test('have no neighbours for a file that is not one of them', () {
      expect(queueOrder(queue, r'D:\a\E02.mkv'), (previous: null, next: null, first: null));
      expect(queueOrder(const [], queue[0]), (previous: null, next: null, first: null));
    });

    test('have nothing to go to from a list of one', () {
      expect(queueOrder(const ['only.mkv'], 'only.mkv'), (previous: null, next: null, first: null));
    });

    test("a folder's videos come in natural order", () {
      final names = ['Episode 10.mkv', 'episode 2.mkv', 'Episode 1.mkv'];
      expect(naturalOrder(names), ['Episode 1.mkv', 'episode 2.mkv', 'Episode 10.mkv']);
      expect(names.first, 'Episode 10.mkv'); // a new list: the one given is left as it was
      expect(naturalOrder(const <String>[]), isEmpty);
    });
  });

  group('the closing frame', () {
    const hour = Duration(hours: 1);

    test('is kept when a film is closed part-way', () {
      expect(
        closingFrameWanted(replaced: false, position: const Duration(minutes: 30), duration: hour),
        isTrue,
      );
    });

    test('is not taken from a film another one is replacing', () {
      expect(
        closingFrameWanted(replaced: true, position: const Duration(minutes: 30), duration: hour),
        isFalse,
      );
    });

    test('is not taken in the credits', () {
      expect(kCreditsFrom, 0.95);
      expect(
        closingFrameWanted(replaced: false, position: const Duration(minutes: 57), duration: hour),
        isFalse,
      );
      expect(closingFrameWanted(replaced: false, position: hour, duration: hour), isFalse);
      expect(
        closingFrameWanted(
          replaced: false,
          position: const Duration(minutes: 56, seconds: 59),
          duration: hour,
        ),
        isTrue,
      );
    });

    test('is not taken in the first seconds', () {
      expect(
        closingFrameWanted(replaced: false, position: const Duration(seconds: 4), duration: hour),
        isFalse,
      );
      expect(
        closingFrameWanted(replaced: false, position: const Duration(seconds: 5), duration: hour),
        isTrue,
      );
    });

    test('is kept for a video of unknown length once it has moved', () {
      expect(
        closingFrameWanted(
          replaced: false,
          position: const Duration(minutes: 3),
          duration: Duration.zero,
        ),
        isTrue,
      );
    });
  });

  group('what the film says as it starts', () {
    const at = Duration(minutes: 12, seconds: 3);

    test('says nothing when there is nothing to say', () {
      expect(openingSentence(), '');
      expect(openingSentence(stall: ''), '');
    });

    test('says where it resumed, as it always has', () {
      expect(openingSentence(resumedAt: at), 'Resumed at 12:03');
    });

    test('says a speed carried over from the last video', () {
      expect(carriedSpeedSentence(1.5), 'Playing at 1.5×.');
      expect(carriedSpeedSentence(0.75), 'Playing at 0.75×.');
      expect(openingSentence(carriedRate: 1.5), 'Playing at 1.5×.');
      expect(openingSentence(carriedRate: 2), 'Playing at 2×.');
    });

    test('puts everything into one notice', () {
      expect(
        openingSentence(resumedAt: at, carriedRate: 1.25),
        'Resumed at 12:03. Playing at 1.25×.',
      );
      expect(
        openingSentence(resumedAt: at, stall: 'No subtitles found for this video.'),
        'Resumed at 12:03. No subtitles found for this video.',
      );
      expect(
        openingSentence(resumedAt: at, carriedRate: 1.5, stall: kPickASubtitle),
        'Resumed at 12:03. Playing at 1.5×. $kPickASubtitle',
      );
      expect(openingSentence(stall: kPickASubtitle), kPickASubtitle);
    });

    test('names the language of subtitles that arrive late', () {
      expect(subtitlesAddedSentence('en'), 'English subtitles added.');
      expect(subtitlesAddedSentence('hin'), 'Hindi subtitles added.');
      expect(subtitlesAddedSentence('pt-BR'), 'Portuguese subtitles added.');
    });

    test('does not invent a language it was not told', () {
      expect(subtitlesAddedSentence(null), 'Subtitles added.');
      expect(subtitlesAddedSentence(''), 'Subtitles added.');
      expect(subtitlesAddedSentence('und'), 'Subtitles added.');
    });

    test('speaks plainly about the picture', () {
      expect(kQualityLowered, 'Picture quality lowered to keep playback smooth.');
      expect(kPlayingInSoftware, 'Playing without hardware decoding.');
    });
  });

  group('video details: size on screen and HDR', () {
    test('reads the size mpv draws at', () {
      expect(kDetailProperties, containsAll(['osd-width', 'osd-height']));
      final rows = videoDetailLines(const {
        'video-format': 'h264',
        'video-params/w': '1920',
        'video-params/h': '1080',
        'osd-width': '2560',
        'osd-height': '1440',
      });
      expect(rows, contains((label: 'Shown at', value: '2560×1440')));
      expect(rows.indexWhere((r) => r.label == 'Shown at'), 1); // right under the video's own size
    });

    test('leaves the size out until mpv knows both sides of it', () {
      bool shown(Map<String, String> raw) =>
          videoDetailLines(raw).any((r) => r.label == 'Shown at');
      expect(shown(const {'osd-width': '2560'}), isFalse);
      expect(shown(const {'osd-width': '0', 'osd-height': '0'}), isFalse);
      expect(shown(const {'osd-width': '1280', 'osd-height': '720'}), isTrue);
    });

    test('says an HDR film is shown as SDR', () {
      for (final gamma in ['pq', 'hlg']) {
        expect(
          videoDetailLines({'video-params/primaries': 'bt.2020', 'video-params/gamma': gamma}),
          [(label: 'Colour', value: 'bt.2020 · $gamma (HDR, shown as SDR)')],
        );
      }
      expect(videoDetailLines(const {'video-params/gamma': 'bt.1886'}), [
        (label: 'Colour', value: 'bt.1886'),
      ]);
    });
  });

  group('what "Screenshot" says', () {
    test('where the picture went', () {
      expect(
        screenshotSentence(saved: true, inGallery: true, folder: '/data/x'),
        'Screenshot saved to Pictures/Marquee in your Gallery.',
      );
      expect(
        screenshotSentence(saved: true, inGallery: false, folder: r'C:\Users\a\Pictures\Marquee'),
        r'Screenshot saved to C:\Users\a\Pictures\Marquee',
      );
    });

    test('that a subtitle line on screen is not in it', () {
      expect(
        screenshotSentence(saved: true, inGallery: true, folder: '/data/x', subtitleLeftOut: true),
        'Screenshot saved to Pictures/Marquee in your Gallery, without the subtitles.',
      );
      expect(
        screenshotSentence(saved: true, inGallery: false, folder: '/p', subtitleLeftOut: true),
        'Screenshot saved to /p, without the subtitles.',
      );
    });

    test('that it could not be saved, whatever else is true', () {
      for (final leftOut in [false, true]) {
        expect(
          screenshotSentence(
            saved: false,
            inGallery: false,
            folder: '/p',
            subtitleLeftOut: leftOut,
          ),
          "Couldn't save the screenshot.",
        );
      }
    });
  });
}
