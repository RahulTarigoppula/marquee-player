// How one folder is watched (speed, audio and subtitle language), and the book that keeps
// that for every folder.
import 'dart:convert';

import 'package:marquee/engine/folder_prefs.dart';
import 'package:test/test.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 7, 20);

  group('what a folder is remembered under', () {
    test('is the parent folder of a path, without case', () {
      expect(folderKeyOf(r'D:\Shows\Severance\S02E03.mkv'), r'd:\shows\severance');
      expect(folderKeyOf(r'd:\shows\severance\S02E04.mkv'), r'd:\shows\severance');
      expect(folderKeyOf('D:/Shows/Severance/S02E03.mkv'), r'd:\shows\severance');
    });

    test('is the same for every video of the folder and different for the next folder', () {
      final a = folderKeyOf(r'D:\Shows\Severance\S02E03.mkv');
      expect(folderKeyOf(r'D:\Shows\Severance\S02E04.mkv'), a);
      expect(folderKeyOf(r'D:\Shows\Frieren\S01E01.mkv'), isNot(a));
    });

    test('keeps the root for a file at the top of a drive', () {
      expect(folderKeyOf(r'D:\film.mkv'), 'd:\\');
      expect(folderKeyOf('/film.mkv'), r'\');
      expect(folderKeyOf('/storage/emulated/0/Movies/clip.mp4'), r'\storage\emulated\0\movies');
    });

    test("is the library's own folder for a phone's video", () {
      const uri = 'content://media/external/video/media/42';
      expect(folderKeyOf(uri, libraryFolderPath: 'Movies/Severance/'), 'library:Movies/Severance/');
      expect(
        folderKeyOf('content://media/external/video/media/43', libraryFolderPath: 'DCIM/Camera/'),
        isNot(folderKeyOf(uri, libraryFolderPath: 'Movies/Severance/')),
      );
    });

    test('is nothing for a stream, a video outside the library, or a bare name', () {
      expect(folderKeyOf('https://example.org/films/a.mkv'), isNull);
      expect(folderKeyOf('rtsp://camera.local/live'), isNull);
      expect(folderKeyOf('content://media/external/video/media/42'), isNull);
      expect(
        folderKeyOf('content://media/external/video/media/42', libraryFolderPath: ' '),
        isNull,
      );
      expect(folderKeyOf('film.mkv'), isNull);
    });
  });

  group("one folder's choices", () {
    test('start empty and store nothing', () {
      const none = FolderPrefs();
      expect(none.isEmpty, isTrue);
      expect(none.toJson(), isEmpty);
      expect(none.carriedRate, isNull);
      expect(none.subtitlesOff, isFalse);
      expect(none.subtitleLanguage, isNull);
    });

    test('survive being stored and read back', () {
      const prefs = FolderPrefs(rate: 1.5, audioLanguage: 'ja', subtitle: 'en');
      final back = FolderPrefs.fromJson(jsonDecode(jsonEncode(prefs.toJson())));
      expect(back, prefs);
      expect(back.hashCode, prefs.hashCode);
      expect(back.carriedRate, 1.5);
      expect(back.subtitleLanguage, 'en');
      expect(back.isEmpty, isFalse);
    });

    test('tell "off" from a language', () {
      const off = FolderPrefs(subtitle: FolderPrefs.off);
      expect(off.subtitlesOff, isTrue);
      expect(off.subtitleLanguage, isNull);
      expect(off.toJson(), {'subtitle': 'off'});
    });

    test('remember normal speed as nothing at all', () {
      final fast = const FolderPrefs().withRate(1.5);
      expect(fast.rate, 1.5);
      expect(fast.withRate(1).rate, isNull);
      expect(fast.withRate(1).isEmpty, isTrue);
      // Binary floats drift: the speed is kept on the slider's grid.
      expect(const FolderPrefs().withRate(1.1500000001).rate, 1.15);
      expect(const FolderPrefs().withRate(99).rate, 4.0);
      expect(const FolderPrefs(rate: 1.0).carriedRate, isNull);
    });

    test('change one choice and keep the others', () {
      const prefs = FolderPrefs(rate: 1.25, audioLanguage: 'ja', subtitle: 'en');
      expect(prefs.copyWith(subtitle: FolderPrefs.off).audioLanguage, 'ja');
      expect(prefs.copyWith(subtitle: FolderPrefs.off).rate, 1.25);
      expect(prefs.copyWith(clearSubtitle: true).subtitle, isNull);
      expect(prefs.copyWith(clearRate: true).rate, isNull);
      expect(prefs.copyWith(audioLanguage: 'hi').audioLanguage, 'hi');
      expect(prefs.copyWith(), prefs);
    });

    test('read damaged values as far as they can', () {
      expect(FolderPrefs.fromJson(null), const FolderPrefs());
      expect(FolderPrefs.fromJson('nonsense'), const FolderPrefs());
      expect(
        FolderPrefs.fromJson({'rate': 'fast', 'audio': 7, 'subtitle': '', 'later': true}),
        const FolderPrefs(),
      );
      // A speed mpv would refuse is not a speed.
      expect(FolderPrefs.fromJson({'rate': 40}).rate, isNull);
      expect(FolderPrefs.fromJson({'rate': 0}).rate, isNull);
      expect(FolderPrefs.fromJson({'rate': double.nan}).rate, isNull);
      expect(
        FolderPrefs.fromJson({'rate': 2, 'audio': 'ja'}),
        const FolderPrefs(rate: 2, audioLanguage: 'ja'),
      );
    });
  });

  group('languages', () {
    test("shortens a track's tag to the code the app uses", () {
      expect(shortLanguage('eng'), 'en');
      expect(shortLanguage('JPN'), 'ja');
      expect(shortLanguage('en-US'), 'en');
      expect(shortLanguage('fre'), 'fr');
      expect(shortLanguage('fra'), 'fr');
      expect(shortLanguage('hi'), 'hi');
      expect(shortLanguage('tlh'), 'tlh');
    });

    test('has nothing to say for an untagged track', () {
      expect(shortLanguage(null), isNull);
      expect(shortLanguage(''), isNull);
      expect(shortLanguage('  '), isNull);
      expect(shortLanguage('und'), isNull);
    });

    test("puts the folder's language first", () {
      expect(languagesWith('ja', ['en', 'ja']), ['ja', 'en']);
      expect(languagesWith('jpn', ['en']), ['ja', 'en']);
      expect(languagesWith('en', ['en', 'hi']), ['en', 'hi']);
      expect(languagesWith('ja', []), ['ja']);
    });

    test('never asks for more languages than Settings allows', () {
      expect(languagesWith('ja', ['en', 'hi', 'ta']), ['ja', 'en', 'hi']);
      expect(languagesWith('ja', ['en', 'hi', 'ta'], max: 4), ['ja', 'en', 'hi', 'ta']);
    });

    test('leaves the list alone without a folder language', () {
      const wanted = ['en', 'hi'];
      expect(languagesWith(null, wanted), same(wanted));
      expect(languagesWith('und', wanted), same(wanted));
    });
  });

  group("every folder's choices", () {
    test('are empty for a folder never seen, and for a video with no folder', () {
      const book = FolderPrefsBook.empty();
      expect(book.length, 0);
      expect(book.of('nowhere'), const FolderPrefs());
      expect(book.of(null), const FolderPrefs());
    });

    test('are kept per folder: the next folder opens the plain way', () {
      final book = const FolderPrefsBook.empty().put(
        r'd:\lectures',
        const FolderPrefs(rate: 1.5, audioLanguage: 'ja'),
        t0,
      );
      expect(book.of(r'd:\lectures').rate, 1.5);
      expect(book.of(r'd:\lectures').audioLanguage, 'ja');
      expect(book.of(r'd:\films'), const FolderPrefs());
    });

    test('survive being stored and read back', () {
      var book = const FolderPrefsBook.empty();
      book = book.put(r'd:\lectures', const FolderPrefs(rate: 1.5), t0);
      book = book.put(
        'library:Movies/Anime/',
        const FolderPrefs(audioLanguage: 'ja', subtitle: 'en'),
        t0,
      );
      final back = FolderPrefsBook.fromJson(jsonDecode(jsonEncode(book.toJson())));
      expect(back.length, 2);
      expect(back.of(r'd:\lectures'), const FolderPrefs(rate: 1.5));
      expect(
        back.of('library:Movies/Anime/'),
        const FolderPrefs(audioLanguage: 'ja', subtitle: 'en'),
      );
      expect(back.keys, unorderedEquals([r'd:\lectures', 'library:Movies/Anime/']));
    });

    test('forget a folder whose choices are all back to plain', () {
      final book = const FolderPrefsBook.empty()
          .put('a', const FolderPrefs(rate: 2), t0)
          .put('a', const FolderPrefs(), t0);
      expect(book.length, 0);
      expect(book.toJson(), isEmpty);
    });

    test('never change the book they were made from', () {
      const empty = FolderPrefsBook.empty();
      final one = empty.put('a', const FolderPrefs(rate: 2), t0);
      one.put('b', const FolderPrefs(rate: 2), t0);
      expect(empty.length, 0);
      expect(one.length, 1);
    });

    test('keep 300 folders and drop the ones used longest ago', () {
      var book = const FolderPrefsBook.empty();
      for (var i = 0; i < kFolderPrefsCap + 20; i++) {
        book = book.put('folder $i', const FolderPrefs(rate: 1.5), t0.add(Duration(minutes: i)));
      }
      expect(kFolderPrefsCap, 300);
      expect(book.length, kFolderPrefsCap);
      expect(book.of('folder 0').isEmpty, isTrue);
      expect(book.of('folder 19').isEmpty, isTrue);
      expect(book.of('folder 20').rate, 1.5);
      expect(book.of('folder 319').rate, 1.5);
    });

    test('count a folder that is watched as used, so it is not the one dropped', () {
      var book = const FolderPrefsBook.empty().put('daily', const FolderPrefs(rate: 1.5), t0);
      for (var i = 0; i < kFolderPrefsCap - 1; i++) {
        book = book.put('folder $i', const FolderPrefs(rate: 2), t0.add(Duration(minutes: 1 + i)));
      }
      // Opened two days later, then one more folder arrives: the oldest OTHER folder goes.
      final later = t0.add(const Duration(days: 2));
      book = book.touched('daily', later);
      book = book.put('new', const FolderPrefs(rate: 2), later.add(const Duration(minutes: 1)));
      expect(book.length, kFolderPrefsCap);
      expect(book.of('daily').rate, 1.5);
      expect(book.of('folder 0').isEmpty, isTrue);
      expect(book.of('new').rate, 2);
    });

    test('write nothing for a folder with no choices, or one already noted today', () {
      final book = const FolderPrefsBook.empty().put('a', const FolderPrefs(rate: 2), t0);
      expect(book.touched('unknown', t0), same(book));
      expect(book.touched(null, t0), same(book));
      expect(book.touched('a', t0.add(const Duration(hours: 5))), same(book));
      final next = book.touched('a', t0.add(const Duration(hours: 25)));
      expect(next, isNot(same(book)));
      expect(next.of('a').rate, 2);
    });

    test('read a damaged book as far as they can', () {
      expect(FolderPrefsBook.fromJson(null).length, 0);
      expect(FolderPrefsBook.fromJson([1, 2]).length, 0);
      final book = FolderPrefsBook.fromJson({
        'good': {'rate': 1.5, 'at': 5},
        'undated': {'subtitle': 'off'},
        'empty': <String, Object?>{},
        'wrong': 'text',
        7: {'rate': 2},
      });
      expect(book.keys, unorderedEquals(['good', 'undated']));
      expect(book.of('undated').subtitlesOff, isTrue);
    });

    test('trim a stored book that is over the limit', () {
      final stored = {
        for (var i = 0; i < kFolderPrefsCap + 5; i++) 'folder $i': {'rate': 1.5, 'at': i},
      };
      final book = FolderPrefsBook.fromJson(stored);
      expect(book.length, kFolderPrefsCap);
      expect(book.of('folder 4').isEmpty, isTrue);
      expect(book.of('folder 5').rate, 1.5);
    });
  });
}
