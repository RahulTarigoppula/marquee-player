// The languages a new install starts with, and the order a picker offers them in.
//
// A file of its own: the eight engine test files mirrored by the TypeScript suite must keep
// the same test names on both sides (scripts/check-parity.mjs).
import 'package:marquee/engine/first_run.dart';
import 'package:marquee/engine/models/settings.dart';
import 'package:marquee/engine/sentences.dart';
import 'package:test/test.dart';

void main() {
  group('first-run languages', () {
    test("start from the device's language, then English", () {
      expect(firstRunLanguages(['hi-IN']), ['hi', 'en']);
      expect(firstRunLanguages(['ta_IN', 'en_IN']), ['ta', 'en']);
    });

    test('are English alone on an English device', () {
      expect(firstRunLanguages(['en-GB']), ['en']);
      expect(firstRunLanguages(['en-US', 'en-GB']), ['en']);
    });

    test('are English when the device speaks a language the app cannot name', () {
      expect(firstRunLanguages(['xx-XX']), ['en']);
      expect(firstRunLanguages(['tlh']), ['en']);
      expect(firstRunLanguages([]), ['en']);
      expect(firstRunLanguages(['']), ['en']);
    });

    test('take at most two device languages, in their order, and never more than the limit', () {
      expect(firstRunLanguages(['hi-IN', 'ta-IN', 'te-IN', 'ml-IN']), ['hi', 'ta', 'en']);
      expect(firstRunLanguages(['fr-FR', 'en-GB', 'de-DE']), ['fr', 'en']);
      expect(firstRunLanguages(['en-GB', 'fr-FR', 'de-DE']), ['en', 'fr']);
      for (final device in [
        ['hi-IN', 'ta-IN', 'te-IN'],
        ['en'],
        <String>[],
      ]) {
        expect(firstRunLanguages(device).length, lessThanOrEqualTo(Settings.maxLanguages));
      }
    });

    test('skip what the app cannot name and keep looking', () {
      expect(firstRunLanguages(['xx', 'ko-KR']), ['ko', 'en']);
    });

    test('read scripts, regions, case and the codes Android still uses for renamed languages', () {
      expect(knownLanguage('zh-Hans-CN'), 'zh');
      expect(knownLanguage('PT_br'), 'pt');
      expect(knownLanguage('iw-IL'), 'he');
      expect(knownLanguage('in-ID'), 'id');
      expect(knownLanguage('nb-NO'), 'no');
      expect(knownLanguage('nn'), 'no');
      expect(knownLanguage('xx'), isNull);
      expect(knownLanguages(['hi-IN', 'hi', 'en-IN', 'xx']), ['hi', 'en']);
    });
  });

  group('the languages a picker offers', () {
    test('are every language the app can name, each once', () {
      final all = languageChoices(chosen: const ['en']);
      expect(all.length, kLanguageNames.length);
      expect(all.toSet(), kLanguageNames.keys.toSet());
    });

    test("put the chosen ones first in their order, then the device's, then the rest by name", () {
      final all = languageChoices(
        chosen: const ['ta', 'en'],
        deviceCodes: const ['hi-IN', 'en-IN'],
      );
      expect(all.take(3), ['ta', 'en', 'hi']);
      final rest = all.skip(3).map((c) => kLanguageNames[c]!).toList();
      expect(rest, [...rest]..sort());
      expect(rest.first, 'Arabic');
    });

    test('offer everything by name when nothing is chosen', () {
      final all = languageChoices(chosen: const []);
      expect(all.first, 'ar');
      expect(all.last, 'vi');
    });

    test('keep a chosen code the app has no name for, so it can be removed', () {
      final all = languageChoices(chosen: const ['xx', 'en', 'xx']);
      expect(all.take(2), ['xx', 'en']);
      expect(all.length, kLanguageNames.length + 1);
    });
  });
}
