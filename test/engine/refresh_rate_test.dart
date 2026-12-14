// The rule that picks a screen refresh rate for a film (lib/engine/refresh_rate.dart).
import 'package:marquee/engine/refresh_rate.dart';
import 'package:test/test.dart';

void main() {
  group('refreshRateFor', () {
    test('24 on a 60 / 90 / 120 screen asks for 120', () {
      expect(refreshRateFor(24, [60, 90, 120]), 120);
    });

    test('24 on a 60-only screen changes nothing', () {
      expect(refreshRateFor(24, [60]), isNull);
    });

    test('25 on a 50 / 60 screen asks for 50', () {
      expect(refreshRateFor(25, [50, 60]), 50);
    });

    test('30 takes the lowest multiple on offer', () {
      expect(refreshRateFor(30, [120, 90, 60]), 60);
      expect(refreshRateFor(30, [90, 120]), 90);
    });

    test('24 prefers 48 to 72 to 120', () {
      expect(refreshRateFor(24, [144, 120, 96, 72, 48]), 48);
      expect(refreshRateFor(24, [144, 120, 72]), 72);
    });

    test('television rates count as their round neighbours', () {
      expect(refreshRateFor(23.976, [60, 120]), 120);
      expect(refreshRateFor(29.97, [60]), 60);
      expect(refreshRateFor(59.94, [60, 120]), 60);
      expect(refreshRateFor(24, [59.94, 119.88]), 119.88);
    });

    test('a screen that reports its rates loosely still matches', () {
      expect(refreshRateFor(24, [60.000004, 119.99999]), 119.99999);
      expect(refreshRateFor(25, [50.000001]), 50.000001);
    });

    test('of two modes at the same multiple the nearer wins', () {
      expect(refreshRateFor(24, [119.88, 120]), 120);
      expect(refreshRateFor(23.976, [120, 119.88]), 119.88);
    });

    test('a film at the screen rate keeps it', () {
      expect(refreshRateFor(60, [60, 120]), 60);
      expect(refreshRateFor(50, [50, 60]), 50);
      expect(refreshRateFor(120, [60, 120]), 120);
    });

    test('never below 48: the controls are drawn on the same screen', () {
      expect(refreshRateFor(24, [24, 60]), isNull);
      expect(refreshRateFor(30, [30]), isNull);
      expect(refreshRateFor(24, [24, 30, 48]), 48);
    });

    test('nothing that fits changes nothing', () {
      expect(refreshRateFor(25, [60, 90, 120]), isNull);
      expect(refreshRateFor(50, [60, 120]), isNull);
      expect(refreshRateFor(240, [60, 120]), isNull);
      expect(refreshRateFor(1000, [60, 120]), isNull);
    });

    test('an unknown or impossible film rate changes nothing', () {
      expect(refreshRateFor(null, [60, 120]), isNull);
      expect(refreshRateFor(0, [60, 120]), isNull);
      expect(refreshRateFor(-24, [60, 120]), isNull);
      expect(refreshRateFor(double.nan, [60, 120]), isNull);
      expect(refreshRateFor(double.infinity, [60, 120]), isNull);
    });

    test('no modes, or modes that make no sense, change nothing', () {
      expect(refreshRateFor(24, const []), isNull);
      expect(refreshRateFor(24, [double.nan, double.infinity, 0, -120]), isNull);
    });
  });
}
