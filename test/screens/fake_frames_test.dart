// The harness's drawn film frames: the same bytes every run, a different picture per film,
// and the two extremes the interface has to read on (one dark frame, one bright one).
// Pure Dart: runs under `dart test` as well as `flutter test`. Not tagged `screenshot`.
import 'package:test/test.dart';

import 'fake_frames.dart';

void main() {
  const w = 96, h = 54;

  test('a frame is the same bytes every time it is drawn', () {
    for (final scene in FilmScene.values) {
      expect(filmFrameRgba(scene, w, h), filmFrameRgba(scene, w, h), reason: scene.name);
    }
  });

  test('a frame is opaque and exactly its size', () {
    final frame = filmFrameRgba(FilmScene.valley, w, h);
    expect(frame.length, w * h * 4);
    for (var i = 3; i < frame.length; i += 4) {
      expect(frame[i], 255);
    }
  });

  test('there is one dark frame and one bright one', () {
    expect(frameBrightness(filmFrameRgba(FilmScene.nightStreet, w, h)), lessThan(0.15));
    expect(frameBrightness(filmFrameRgba(FilmScene.office, w, h)), greaterThan(0.6));
  });

  test('every film has a picture of its own, and another take differs from the first', () {
    final frames = [for (final scene in FilmScene.values) filmFrameRgba(scene, w, h)];
    for (var a = 0; a < frames.length; a++) {
      for (var b = a + 1; b < frames.length; b++) {
        expect(
          frames[a],
          isNot(frames[b]),
          reason: '${FilmScene.values[a]} / ${FilmScene.values[b]}',
        );
      }
    }
    expect(filmFrameRgba(FilmScene.office, w, h, seed: 2), isNot(frames[FilmScene.office.index]));
  });

  test('a frame is a picture, not a flat colour or a plain gradient', () {
    // A gradient has the same colour all along a row; a picture has things in it.
    for (final scene in FilmScene.values) {
      final frame = filmFrameRgba(scene, w, h);
      var busiest = 0;
      for (var y = 0; y < h; y++) {
        var lo = 255, hi = 0;
        for (var x = 0; x < w; x++) {
          final g = frame[(y * w + x) * 4 + 1];
          if (g < lo) lo = g;
          if (g > hi) hi = g;
        }
        if (hi - lo > busiest) busiest = hi - lo;
      }
      expect(busiest, greaterThan(40), reason: scene.name);
    }
  });
}
