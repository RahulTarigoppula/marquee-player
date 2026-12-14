// The Library's rules about what has been watched: the "show" filters, the counts a toolbar
// and a folder card say, hidden folders, the next video that is not watched (in a folder and
// on Home) and the tab a new phone opens on.
import 'package:marquee/engine/library.dart';
import 'package:marquee/engine/models/media.dart';
import 'package:marquee/engine/models/settings.dart';
import 'package:test/test.dart';

final _now = DateTime(2026, 12, 7, 21);
final _old = DateTime(2026, 1, 1);

LibraryItem _item(String path, {DateTime? modified, int? durationMs}) => LibraryItem.fromPath(
  path,
  sizeBytes: 1000,
  modifiedAt: modified ?? _old,
  durationMs: durationMs,
);

var _ids = 0;

LobbyCard _watched(String locator, {DateTime? at}) => LobbyCard(
  id: ++_ids,
  locator: locator,
  displayName: locator.split(r'\').last,
  durationMs: 3000000,
  resumePositionMs: 3000000,
  resumeFraction: 1,
  finished: true,
  lastPlayedAt: at,
);

LobbyCard _partWay(String locator) => LobbyCard(
  id: ++_ids,
  locator: locator,
  displayName: locator.split(r'\').last,
  durationMs: 3000000,
  resumePositionMs: 600000,
  resumeFraction: 0.2,
);

LobbyCard _opened(String locator) =>
    LobbyCard(id: ++_ids, locator: locator, displayName: locator.split(r'\').last);

Map<String, LobbyCard> _history(List<LobbyCard> cards) => {
  for (final c in cards) historyKey(c.locator): c,
};

String _show(int e) => 'D:\\Shows\\Severance\\Severance.S02E${e.toString().padLeft(2, '0')}.mkv';

void main() {
  group('the history key', () {
    test('compares Windows paths without case and addresses exactly', () {
      expect(historyKey(r'D:\Films\A.mkv'), historyKey(r'd:\films\a.MKV'));
      expect(historyKey('content://media/Video/7'), 'content://media/Video/7');
    });
  });

  group('show: everything, not watched yet, started, new', () {
    final seen = _item(r'D:\f\seen.mkv');
    final half = _item(r'D:\f\half.mkv');
    final opened = _item(r'D:\f\opened.mkv', modified: _now);
    final untouched = _item(r'D:\f\untouched.mkv');
    final arrived = _item(r'D:\f\arrived.mkv', modified: _now.subtract(const Duration(days: 2)));
    final all = [seen, half, opened, untouched, arrived];
    final history = _history([
      _watched(r'd:\F\SEEN.mkv'),
      _partWay(half.locator),
      _opened(opened.locator),
    ]);

    List<String> names(LibraryFilter f) => [
      for (final i in filterLibrary(all, f, history, now: _now)) i.name,
    ];

    test('everything is everything, as a new list', () {
      final out = filterLibrary(all, LibraryFilter.all, history, now: _now);
      expect(out, all);
      expect(identical(out, all), isFalse);
    });

    test('not watched yet keeps what was never opened and what was stopped part-way', () {
      expect(names(LibraryFilter.unwatched), [
        'half.mkv',
        'opened.mkv',
        'untouched.mkv',
        'arrived.mkv',
      ]);
    });

    test('started keeps only what Resume would pick up', () {
      expect(names(LibraryFilter.started), ['half.mkv']);
    });

    test('new keeps what arrived this week and was never played', () {
      // `opened` arrived today but has been opened: it is no longer new.
      expect(names(LibraryFilter.fresh), ['arrived.mkv']);
    });

    test('with no history nothing is watched or started', () {
      expect(filterLibrary(all, LibraryFilter.unwatched, const {}, now: _now), all);
      expect(filterLibrary(all, LibraryFilter.started, const {}, now: _now), isEmpty);
      expect(matchesFilter(seen, LibraryFilter.all, const {}, now: _now), isTrue);
    });

    test('every filter has a menu line and a way to say it after a count', () {
      expect(
        [for (final f in LibraryFilter.values) f.label],
        ['Everything', 'Not watched yet', 'Started', 'New'],
      );
      expect(LibraryFilter.unwatched.said, 'not watched yet');
      expect(LibraryFilter.all.said, isEmpty);
    });

    test('counts the watched ones', () {
      expect(watchedCount(all, history), 1);
      expect(watchedCount(all, const {}), 0);
    });
  });

  group('what the counts say', () {
    test('the toolbar counts the videos, and says "of" under a filter', () {
      expect(libraryCountText(shown: 14, of: 14, filter: LibraryFilter.all), '14 videos');
      expect(libraryCountText(shown: 1, of: 1, filter: LibraryFilter.all), '1 video');
      expect(
        libraryCountText(shown: 8, of: 14, filter: LibraryFilter.unwatched),
        '8 of 14 · not watched yet',
      );
      expect(
        libraryCountText(shown: 0, of: 14, filter: LibraryFilter.started),
        '0 of 14 · started',
      );
      expect(libraryCountText(shown: 2, of: 14, filter: LibraryFilter.fresh), '2 of 14 · new');
    });

    test('a folder says how many are watched once any is', () {
      expect(folderCountText(6, 3), '6 videos · 3 watched');
      expect(folderCountText(6, 0), '6 videos');
      expect(folderCountText(1, 1), '1 video · 1 watched');
    });

    test('folders carry their watched count and their first four videos', () {
      final items = [
        for (final e in [10, 2, 1, 4, 3, 5]) _item(_show(e)),
        _item(r'D:\Films\Late Spring (1949).mkv'),
      ];
      final history = _history([_watched(_show(1)), _watched(_show(2)), _partWay(_show(3))]);
      final folders = groupFolders(items, history: history);
      final show = folders.firstWhere((f) => f.name == 'Severance');
      expect(show.count, 6);
      expect(show.watched, 2);
      expect(
        [for (final i in show.first) i.name],
        [
          'Severance.S02E01.mkv',
          'Severance.S02E02.mkv',
          'Severance.S02E03.mkv',
          'Severance.S02E04.mkv',
        ],
      );
      final films = folders.firstWhere((f) => f.name == 'Films');
      expect(films.watched, 0);
      expect(films.first, hasLength(1));
      // Without a history nothing is counted; the pictures are the same.
      final plain = groupFolders(items, sort: LibrarySort.newest);
      expect(plain.every((f) => f.watched == 0), isTrue);
      expect(plain.firstWhere((f) => f.name == 'Severance').first, show.first);
    });

    test('lists every folder in natural order', () {
      final by = videosByFolder([_item(_show(10)), _item(_show(2)), _item(r'D:\Films\b.mkv')]);
      expect(by.keys, [r'D:\Shows\Severance', r'D:\Films']);
      expect(
        [for (final i in by[r'D:\Shows\Severance']!) i.name],
        ['Severance.S02E02.mkv', 'Severance.S02E10.mkv'],
      );
    });
  });

  group('hidden folders', () {
    final items = [_item(_show(1)), _item(r'D:\Films\a.mkv'), _item(r'D:\Clips\b.mp4')];

    test('leave the lists, and only the lists', () {
      final shown = withoutHiddenFolders(items, {r'D:\Shows\Severance', r'D:\Nowhere'});
      expect([for (final i in shown) i.name], ['a.mkv', 'b.mp4']);
      // The player still finds a hidden folder's neighbours: it reads the whole library.
      final all = [...items, _item(_show(2))];
      expect(libraryNeighbours(all, _show(1)).next, _show(2));
    });

    test('nothing hidden hides nothing', () {
      final shown = withoutHiddenFolders(items, const {});
      expect(shown, items);
      expect(identical(shown, items), isFalse);
    });

    test('a parent folder does not hide the folders below it', () {
      expect(withoutHiddenFolders(items, {r'D:\Shows'}), items);
    });
  });

  group('the next one not watched', () {
    final season = [
      for (final e in [3, 1, 10, 2, 4]) _item(_show(e)),
    ];
    final items = [...season, _item(r'D:\Films\Late Spring (1949).mkv')];

    test('is the next episode in natural order', () {
      final next = nextUnwatched(items, _history([_watched(_show(3))]), _show(3));
      expect(next?.locator, _show(4));
    });

    test('is nothing after the last of the folder', () {
      expect(nextUnwatched(items, _history([_watched(_show(10))]), _show(10)), isNull);
      expect(nextUnwatched(items, const {}, r'D:\Films\Late Spring (1949).mkv'), isNull);
    });

    test('walks past the ones already watched', () {
      final history = _history([_watched(_show(2)), _watched(_show(3)), _watched(_show(4))]);
      expect(nextUnwatched(items, history, _show(2))?.locator, _show(10));
      final allSeen = _history([
        for (final e in [1, 2, 3, 4, 10]) _watched(_show(e)),
      ]);
      expect(nextUnwatched(items, allSeen, _show(1)), isNull);
    });

    test('offers one that was stopped part-way', () {
      final history = _history([_watched(_show(1)), _partWay(_show(2))]);
      expect(nextUnwatched(items, history, _show(1))?.locator, _show(2));
    });

    test('is nothing for a file that is not in the library', () {
      expect(nextUnwatched(items, const {}, r'E:\Elsewhere\film.mkv'), isNull);
      expect(nextUnwatchedIn(season, const {}, r'E:\Elsewhere\film.mkv'), isNull);
      expect(nextUnwatched(const [], const {}, _show(1)), isNull);
    });

    test('finds the file however the history spells its path', () {
      expect(nextUnwatched(items, const {}, _show(1).toUpperCase())?.locator, _show(2));
    });

    test('a folder starts from its first video that is not watched', () {
      final history = _history([_watched(_show(1)), _watched(_show(2))]);
      expect(firstUnwatched(items, history, r'D:\Shows\Severance')?.locator, _show(3));
      expect(firstUnwatched(items, const {}, r'D:\Shows\Severance')?.locator, _show(1));
      final allSeen = _history([
        for (final e in [1, 2, 3, 4, 10]) _watched(_show(e)),
      ]);
      expect(firstUnwatched(items, allSeen, r'D:\Shows\Severance'), isNull);
      expect(firstUnwatched(items, const {}, r'D:\Nowhere'), isNull);
    });
  });

  group('what Home offers next', () {
    String bear(int e) => 'D:\\Shows\\The Bear\\The.Bear.S01E0$e.mkv';
    String dark(int e) => 'D:\\Shows\\Dark\\Dark.S01E0$e.mkv';
    const film = r'D:\Films\Late Spring (1949).mkv';
    final items = [
      for (var e = 1; e <= 5; e++) _item(_show(e)),
      for (var e = 1; e <= 3; e++) _item(bear(e)),
      for (var e = 1; e <= 3; e++) _item(dark(e)),
      _item(film),
    ];

    test('the film played last, when finished, gives way to its next episode', () {
      final played = [_watched(_show(3)), _watched(_show(2))];
      final next = homeNextUp(played, items, _history(played));
      expect(next.hero?.next.locator, _show(4));
      expect(next.hero?.finished.locator, _show(3));
      expect(next.hero?.known, isNull);
      // The same folder does not speak twice.
      expect(next.others, isEmpty);
    });

    test('nothing is offered while the film played last is not finished', () {
      final played = [_partWay(_show(3)), _watched(_show(2))];
      final next = homeNextUp(played, items, _history(played));
      expect(next.hero, isNull);
      expect(next.others, isEmpty);
    });

    test('a film with nothing after it keeps Play again', () {
      final played = [_watched(film), _watched(_show(5))];
      final next = homeNextUp(played, items, _history(played));
      expect(next.hero, isNull);
      expect(next.others, isEmpty);
    });

    test('a film from outside the library offers nothing, other folders still do', () {
      final played = [_watched(r'E:\Elsewhere\film.mkv'), _watched(bear(1)), _watched(dark(2))];
      final next = homeNextUp(played, items, _history(played));
      expect(next.hero, isNull);
      expect([for (final n in next.others) n.next.locator], [bear(2), dark(3)]);
      expect(next.others.first.finished.locator, bear(1));
    });

    test('other folders follow, each once, newest first, up to the limit', () {
      final played = [_watched(_show(1)), _watched(bear(2)), _watched(bear(1)), _watched(dark(1))];
      final next = homeNextUp(played, items, _history(played));
      expect(next.hero?.next.locator, _show(2));
      expect([for (final n in next.others) n.next.locator], [bear(3), dark(2)]);
      final one = homeNextUp(played, items, _history(played), limit: 1);
      expect([for (final n in one.others) n.next.locator], [bear(3)]);
      expect(homeNextUp(played, items, _history(played), limit: 0).others, isEmpty);
    });

    test('a next video that is part-way already has its own card', () {
      final bearTwo = _partWay(bear(2));
      final showTwo = _partWay(_show(2));
      // Played order: Severance 1 (finished), then The Bear 1 (finished) longer ago; both
      // second episodes were started even longer ago.
      final played = [_watched(_show(1)), _watched(bear(1))];
      final history = _history([...played, bearTwo, showTwo]);
      final next = homeNextUp(played, items, history);
      // The main picture still shows it (and says how far in it is)…
      expect(next.hero?.next.locator, _show(2));
      expect(next.hero?.known, same(showTwo));
      // …the row of other folders does not repeat a card that Continue watching has.
      expect(next.others, isEmpty);
    });

    test('a folder whose newest film is part-way stays quiet', () {
      final played = [_watched(film), _partWay(bear(2)), _watched(bear(1))];
      expect(homeNextUp(played, items, _history(played)).others, isEmpty);
    });

    test('nothing played, nothing finished or no library: nothing', () {
      expect(homeNextUp(const [], items, const {}), same(HomeNext.none));
      expect(homeNextUp([_partWay(_show(1))], items, const {}), same(HomeNext.none));
      expect(homeNextUp([_watched(_show(1))], const [], const {}), same(HomeNext.none));
      expect(HomeNext.none.hero, isNull);
      expect(HomeNext.none.others, isEmpty);
    });
  });

  group('the first tab', () {
    test('a new phone opens on the Library', () {
      expect(startsOnLibrary(viewStored: false, deviceVideos: true, playedBefore: false), isTrue);
    });

    test('a chosen tab, a played film or a desktop keeps Home', () {
      expect(startsOnLibrary(viewStored: true, deviceVideos: true, playedBefore: false), isFalse);
      expect(startsOnLibrary(viewStored: false, deviceVideos: true, playedBefore: true), isFalse);
      expect(startsOnLibrary(viewStored: false, deviceVideos: false, playedBefore: false), isFalse);
    });
  });
}
