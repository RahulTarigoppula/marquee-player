import 'package:marquee/engine/models/settings.dart';
import 'package:marquee/engine/picture_quality.dart';
import 'package:test/test.dart';

Map<String, String> _windows(PictureQuality q) => pictureQualityOptions(q, PicturePlatform.windows);
Map<String, String> _android(PictureQuality q) => pictureQualityOptions(q, PicturePlatform.android);

void main() {
  group('picture quality on Windows', () {
    test('Fast is what media_kit sets: bilinear, no dithering, nothing extra', () {
      expect(_windows(PictureQuality.fast), {
        'dither': 'no',
        'scale': 'bilinear',
        'cscale': 'bilinear',
        'dscale': 'bilinear',
        'correct-downscaling': 'no',
        'linear-downscaling': 'no',
        'sigmoid-upscaling': 'no',
        'tone-mapping': 'auto',
        'hdr-compute-peak': 'no',
        'deband': 'no',
      });
    });

    test('Balanced dithers to 8 bits and scales with spline36 / mitchell', () {
      expect(_windows(PictureQuality.balanced), {
        'dither': 'fruit',
        'dither-depth': '8',
        'scale': 'spline36',
        'cscale': 'spline36',
        'dscale': 'mitchell',
        'correct-downscaling': 'yes',
        'linear-downscaling': 'yes',
        'sigmoid-upscaling': 'yes',
        'tone-mapping': 'bt.2390',
        'hdr-compute-peak': 'yes',
        'deband': 'no',
      });
    });

    test('Best adds debanding and the sharpest scaler, the rest as Balanced', () {
      final best = _windows(PictureQuality.best);
      expect(best, {
        ..._windows(PictureQuality.balanced),
        'scale': 'ewa_lanczossharp',
        'cscale': 'ewa_lanczossharp',
        'deband': 'yes',
        'deband-iterations': '2',
        'deband-threshold': '35',
        'deband-range': '20',
        'deband-grain': '5',
      });
    });
  });

  group('picture quality on Android', () {
    test('Fast leaves everything off', () {
      expect(_android(PictureQuality.fast), {
        'dither': 'no',
        'hdr-compute-peak': 'no',
        'deband': 'no',
      });
    });

    test('Balanced is dithering only: the surface is the film\'s size, scalers do nothing', () {
      expect(_android(PictureQuality.balanced), {
        'dither': 'fruit',
        'dither-depth': '8',
        'hdr-compute-peak': 'no',
        'deband': 'no',
      });
    });

    test('Best adds one pass of debanding and the measured HDR peak', () {
      expect(_android(PictureQuality.best), {
        'dither': 'fruit',
        'dither-depth': '8',
        'hdr-compute-peak': 'yes',
        'deband': 'yes',
        'deband-iterations': '1',
        'deband-threshold': '35',
        'deband-range': '20',
        'deband-grain': '5',
      });
    });

    test('never touches a scaler', () {
      for (final q in PictureQuality.values) {
        expect(_android(q).keys.where((k) => k.contains('scal')), isEmpty, reason: q.name);
      }
    });
  });

  group('picture quality, both platforms', () {
    test('a lower step switches off everything a higher one switched on', () {
      // The numbers of a filter mean nothing once the filter is off; every other option a
      // step sets must be named by every other step too, or stepping down would leave it on.
      const numbers = {
        'dither-depth',
        'deband-iterations',
        'deband-threshold',
        'deband-range',
        'deband-grain',
      };
      for (final platform in PicturePlatform.values) {
        for (final from in PictureQuality.values) {
          for (final to in PictureQuality.values) {
            final switches = pictureQualityOptions(from, platform).keys.toSet()..removeAll(numbers);
            expect(
              pictureQualityOptions(to, platform).keys,
              containsAll(switches),
              reason: '${platform.name}: ${from.name} → ${to.name}',
            );
          }
        }
        expect(pictureQualityOptions(PictureQuality.fast, platform)['dither'], 'no');
        expect(pictureQualityOptions(PictureQuality.balanced, platform)['deband'], 'no');
      }
    });

    test('asks for no interpolation and no display resampling', () {
      for (final platform in PicturePlatform.values) {
        for (final q in PictureQuality.values) {
          final options = pictureQualityOptions(q, platform);
          expect(options.keys, isNot(contains('interpolation')));
          expect(options.keys, isNot(contains('video-sync')));
          expect(options.keys, isNot(contains('tscale')));
        }
      }
    });
  });

  group('the dropped-frame watch', () {
    test('steps down after more than 12 frames dropped in ten seconds', () {
      final watch = FrameDropWatch();
      expect(watch.add(100), isFalse); // 0 s
      expect(watch.add(106), isFalse); // 5 s
      expect(watch.add(113), isTrue); // 10 s: 13 dropped
    });

    test('lets exactly 12 pass', () {
      final watch = FrameDropWatch();
      expect(watch.add(0), isFalse);
      expect(watch.add(6), isFalse);
      expect(watch.add(12), isFalse);
      // The window slides: 6 → 19 is 13.
      expect(watch.add(19), isTrue);
    });

    test('needs the full ten seconds, however bad the first five were', () {
      final watch = FrameDropWatch();
      expect(watch.add(0), isFalse);
      expect(watch.add(500), isFalse);
    });

    test('starts again after stepping down, so the lower level gets its own ten seconds', () {
      final watch = FrameDropWatch();
      watch
        ..add(0)
        ..add(10);
      expect(watch.add(20), isTrue);
      expect(watch.add(40), isFalse);
      expect(watch.add(60), isFalse);
      expect(watch.add(80), isTrue);
    });

    test('forgets what it saw when the film is paused, sped up or has just jumped', () {
      final watch = FrameDropWatch();
      watch
        ..add(0)
        ..add(10);
      expect(watch.add(null), isFalse);
      expect(watch.add(30), isFalse);
      expect(watch.add(36), isFalse);
      expect(watch.add(42), isFalse, reason: '12 since the reading after the pause');
    });

    test('starts again when the counter itself starts again', () {
      final watch = FrameDropWatch();
      watch
        ..add(900)
        ..add(905);
      expect(watch.add(3), isFalse);
      expect(watch.add(9), isFalse);
      expect(watch.add(17), isTrue);
    });

    test('can be reset', () {
      final watch = FrameDropWatch()
        ..add(0)
        ..add(50)
        ..reset();
      expect(watch.add(100), isFalse);
      expect(watch.add(150), isFalse);
      expect(watch.add(200), isTrue);
    });

    test('the limits are five seconds apart, twelve frames, ten seconds', () {
      expect(kFrameDropEvery, const Duration(seconds: 5));
      expect(kFrameDropLimit, 12);
      expect(kFrameDropEvery * (kFrameDropReadings - 1), const Duration(seconds: 10));
    });
  });

  group('a reading of the dropped frames', () {
    bool counts({
      bool playing = true,
      bool buffering = false,
      double rate = 1,
      bool jumped = false,
      bool seen = true,
    }) => frameDropReadingCounts(
      playing: playing,
      buffering: buffering,
      rate: rate,
      jumped: jumped,
      seen: seen,
    );

    test('counts for a film playing at 1× on a screen someone can see', () {
      expect(counts(), isTrue);
    });

    test('means nothing paused, buffering, at another speed or right after a jump', () {
      expect(counts(playing: false), isFalse);
      expect(counts(buffering: true), isFalse);
      expect(counts(rate: 1.5), isFalse);
      expect(counts(rate: 0.5), isFalse);
      expect(counts(jumped: true), isFalse);
    });

    test('means nothing while the film plays unseen, so the watch starts again', () {
      expect(counts(seen: false), isFalse);
      // Ten seconds of frames nobody was shown do not lower the picture.
      final watch = FrameDropWatch();
      for (final count in [0, 400, 800]) {
        expect(watch.add(counts(seen: false) ? count : null), isFalse);
      }
      // Seen again: the frames dropped meanwhile are not held against the device.
      expect(watch.add(800), isFalse);
      expect(watch.add(803), isFalse);
      expect(watch.add(806), isFalse);
    });
  });

  test('every level but the lowest has a step down', () {
    expect(PictureQuality.best.lower, PictureQuality.balanced);
    expect(PictureQuality.balanced.lower, PictureQuality.fast);
    expect(PictureQuality.fast.lower, isNull);
  });
}
