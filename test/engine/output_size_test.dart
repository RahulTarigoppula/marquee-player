// The size mpv is asked to draw at on Windows (lib/player/output_size.dart is pure Dart, so it
// is tested here with the other rules).
import 'package:marquee/engine/playback.dart';
import 'package:marquee/player/output_size.dart';
import 'package:test/test.dart';

({int width, int height})? _size(
  PictureFit fit, {
  double roomWidth = 1280,
  double roomHeight = 720,
  double dpr = 1,
  int filmWidth = 1920,
  int filmHeight = 1080,
}) => outputSize(
  roomWidth: roomWidth,
  roomHeight: roomHeight,
  devicePixelRatio: dpr,
  filmWidth: filmWidth,
  filmHeight: filmHeight,
  fit: fit,
);

void main() {
  group('the picture as shown, in physical pixels', () {
    test('a 1080p film in a 1280×720 room is drawn 1280×720', () {
      expect(_size(PictureFit.fit), (width: 1280, height: 720));
    });

    test('counts physical pixels: the same room at 150 % and 200 %', () {
      expect(_size(PictureFit.fit, dpr: 1.5), (width: 1920, height: 1080));
      expect(_size(PictureFit.fit, dpr: 2), (width: 2560, height: 1440));
    });

    test('a small film is drawn larger than itself, a large one smaller', () {
      expect(
        _size(PictureFit.fit, roomWidth: 1920, roomHeight: 1080, filmWidth: 640, filmHeight: 360),
        (width: 1920, height: 1080),
      );
      expect(_size(PictureFit.fit, filmWidth: 3840, filmHeight: 2160), (width: 1280, height: 720));
    });

    test('Fit: a wide film is letterboxed, a narrow one pillarboxed', () {
      // 2.39:1 in a 16:9 room: full width.
      expect(_size(PictureFit.fit, filmWidth: 1920, filmHeight: 804), (width: 1280, height: 536));
      // 4:3 in a 16:9 room: full height.
      expect(_size(PictureFit.fit, filmWidth: 1440, filmHeight: 1080), (width: 960, height: 720));
      // An upright phone clip in a wide room.
      expect(_size(PictureFit.fit, filmWidth: 1080, filmHeight: 1920), (width: 406, height: 720));
    });

    test('Fill: the size that covers the room, before Flutter clips it', () {
      expect(_size(PictureFit.fill, filmWidth: 1920, filmHeight: 804), (width: 1720, height: 720));
      expect(_size(PictureFit.fill, filmWidth: 1440, filmHeight: 1080), (width: 1280, height: 960));
      expect(_size(PictureFit.fill), (width: 1280, height: 720));
    });

    test('16:9 and 4:3: the height shown, with the film\'s own shape', () {
      // A 4:3 film forced to 16:9 in a 16:9 room fills it: 720 high, and mpv draws it 4:3;
      // Flutter does the sideways stretch.
      expect(_size(PictureFit.wide, filmWidth: 1440, filmHeight: 1080), (width: 960, height: 720));
      // A 16:9 film forced to 4:3 in the same room is 960×720 on screen: 720 high.
      expect(_size(PictureFit.classic), (width: 1280, height: 720));
      // In an upright room the forced shape is as wide as the room: 16:9 of 400 is 225 high.
      expect(
        _size(PictureFit.wide, roomWidth: 400, roomHeight: 800, filmWidth: 1440, filmHeight: 1080),
        (width: 300, height: 226),
      );
      expect(_size(PictureFit.classic, roomWidth: 400, roomHeight: 800), (width: 534, height: 300));
    });

    test('Stretch: the room\'s height, with the film\'s own shape', () {
      expect(_size(PictureFit.stretch, roomWidth: 1000, roomHeight: 900), (
        width: 1600,
        height: 900,
      ));
      expect(
        _size(
          PictureFit.stretch,
          roomWidth: 400,
          roomHeight: 800,
          filmWidth: 1440,
          filmHeight: 1080,
        ),
        (width: 1066, height: 800),
      );
    });

    test('a picture turned a quarter turn arrives with its sides swapped, and is sized so', () {
      // 16:9 on its side is 9:16: 720 high and 405 wide in the same room.
      expect(_size(PictureFit.fit, filmWidth: 1080, filmHeight: 1920), (width: 406, height: 720));
      expect(_size(PictureFit.fill, filmWidth: 1080, filmHeight: 1920), (
        width: 1280,
        height: 2276,
      ));
    });

    test('both sides are even', () {
      for (final fit in PictureFit.values) {
        for (final room in [(1279.0, 717.0), (333.0, 777.0), (1001.0, 563.0)]) {
          final s = _size(fit, roomWidth: room.$1, roomHeight: room.$2, dpr: 1.25)!;
          expect(s.width.isEven && s.height.isEven, isTrue, reason: '$fit in $room gave $s');
        }
      }
    });

    test('no side is over 4096, and a picture that would be keeps its shape', () {
      // An 8K room: 7680×4320 physical.
      expect(_size(PictureFit.fit, roomWidth: 3840, roomHeight: 2160, dpr: 2), (
        width: 4096,
        height: 2304,
      ));
      // Fill with a very wide film: the covering width would be 10 000.
      final s = _size(
        PictureFit.fill,
        roomWidth: 2000,
        roomHeight: 2000,
        filmWidth: 5000,
        filmHeight: 1000,
      )!;
      expect(s, (width: 4096, height: 820));
      // An upright film in a tall room.
      expect(
        _size(PictureFit.fit, roomWidth: 3000, roomHeight: 6000, filmWidth: 1080, filmHeight: 1920),
        (width: 2304, height: 4096),
      );
      expect(kOutputMaxSide, 4096);
    });

    test('is never smaller than 2×2', () {
      expect(_size(PictureFit.fit, roomWidth: 1, roomHeight: 1, filmWidth: 4000, filmHeight: 10), (
        width: 2,
        height: 2,
      ));
    });

    test('is unknown while the room or the film has no size', () {
      expect(_size(PictureFit.fit, filmWidth: 0), isNull);
      expect(_size(PictureFit.fit, filmHeight: 0), isNull);
      expect(_size(PictureFit.fit, roomWidth: 0), isNull);
      expect(_size(PictureFit.fit, roomHeight: double.infinity), isNull);
      expect(_size(PictureFit.fit, roomWidth: double.nan), isNull);
      expect(_size(PictureFit.fit, dpr: 0), isNull);
    });

    test('the debounce is 150 ms', () {
      expect(kOutputSizeDebounce, const Duration(milliseconds: 150));
    });
  });

  group('what media_kit made of the size', () {
    const wanted = (width: 2560, height: 1440);

    test('settled when the texture is the size asked for', () {
      expect(outputSizeState(width: 2560, height: 1440, wanted: wanted), OutputSizeState.settled);
    });

    test('lost when it is the film\'s own size again', () {
      expect(outputSizeState(width: 1280, height: 720, wanted: wanted), OutputSizeState.lost);
      expect(outputSizeState(width: 2560, height: 1080, wanted: wanted), OutputSizeState.lost);
    });

    test('capped when it is the size cut to the software renderer\'s 1920×1080', () {
      expect(outputSizeState(width: 1920, height: 1080, wanted: wanted), OutputSizeState.capped);
      // Over on one side only: media_kit cuts that side alone.
      expect(
        outputSizeState(width: 1920, height: 800, wanted: (width: 2400, height: 800)),
        OutputSizeState.capped,
      );
      expect(
        outputSizeState(width: 608, height: 1080, wanted: (width: 608, height: 1200)),
        OutputSizeState.capped,
      );
    });

    test('a size inside the cap is never "capped"', () {
      const small = (width: 1280, height: 720);
      expect(outputSizeState(width: 1280, height: 720, wanted: small), OutputSizeState.settled);
      expect(outputSizeState(width: 640, height: 360, wanted: small), OutputSizeState.lost);
    });

    test('retries are bounded', () {
      expect(kOutputSizeRetries, greaterThan(0));
      expect(kOutputSizeRetries, lessThan(10));
    });
  });

  group('a size the software renderer can make', () {
    test('is the size itself when it is inside 1920×1080', () {
      expect(softwareOutputSize((width: 1280, height: 720)), (width: 1280, height: 720));
      expect(softwareOutputSize((width: 1920, height: 1080)), (width: 1920, height: 1080));
    });

    test('is the whole picture brought inside, never one side cut', () {
      expect(softwareOutputSize((width: 2560, height: 1440)), (width: 1920, height: 1080));
      // 3:1, too wide only: media_kit alone would make it 1920×800 and squeeze it.
      expect(softwareOutputSize((width: 2400, height: 800)), (width: 1920, height: 640));
      // Upright, too tall only.
      expect(softwareOutputSize((width: 608, height: 1200)), (width: 548, height: 1080));
      expect(softwareOutputSize((width: 4096, height: 4096)), (width: 1080, height: 1080));
    });

    test('never comes back as "capped"', () {
      for (final s in [(2560, 1440), (2400, 800), (608, 1200), (4096, 2304), (3000, 3000)]) {
        final soft = softwareOutputSize((width: s.$1, height: s.$2));
        expect(
          outputSizeState(width: soft.width, height: soft.height, wanted: soft),
          OutputSizeState.settled,
          reason: '$s',
        );
        expect(soft.width, lessThanOrEqualTo(kSoftwareOutputMaxWidth));
        expect(soft.height, lessThanOrEqualTo(kSoftwareOutputMaxHeight));
      }
    });
  });
}
