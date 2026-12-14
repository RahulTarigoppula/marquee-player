// Marking videos as watched (and not watched) by hand, taking it back, and the folders put
// away from the Library's lists.
import 'package:clock/clock.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:marquee/db/database.dart';
import 'package:marquee/engine/models/models.dart';
import 'package:test/test.dart';

MovieHash _h(int i) => MovieHash(i.toRadixString(16).padLeft(16, '0'));

WatchedMark _mark(int i, {int? durationMs = 3000000, String? locator}) => WatchedMark(
  locator: locator ?? 'D:\\Shows\\S\\e$i.mkv',
  displayName: 'e$i.mkv',
  sizeBytes: 1000 + i,
  hash: _h(i),
  durationMs: durationMs,
);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MarqueeDatabase db;
  setUp(() => db = MarqueeDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<Map<String, LobbyCard>> marks() async => {
    for (final c in await db.playedMarks()) c.locator: c,
  };

  group('marked as watched', () {
    test('twenty videos are twenty watched films, written as one change', () async {
      // Whoever watches the history hears of the whole folder once, not twenty times.
      final heard = <int>[];
      final sub = db.watchLobby().listen((cards) => heard.add(cards.length));
      await pumpEventQueue();
      heard.clear();

      final undo = await db.markWatched([for (var i = 1; i <= 20; i++) _mark(i)]);
      await pumpEventQueue();
      expect(undo.count, 20);
      expect(undo.addedMedia, hasLength(20));
      expect(heard, hasLength(1));
      await sub.cancel();

      final all = await marks();
      expect(all, hasLength(20));
      expect(all.values.every((c) => c.finished), isTrue);
      expect(all['D:\\Shows\\S\\e7.mkv']!.hash?.value, _h(7).value);
      expect(all['D:\\Shows\\S\\e7.mkv']!.durationMs, 3000000);
      expect((await db.resumeFor(_h(7)))!.finished, isTrue);
    });

    test('a marked video is not "recently played": Home never lists it', () async {
      await db.upsertMedia(locator: 'D:\\played.mkv', displayName: 'played.mkv', sizeBytes: 1);
      await db.markWatched([_mark(1)]);
      final rail = await db.watchLobby().first;
      expect(rail.single.locator, 'D:\\played.mkv');
      expect((await db.latestPlayed())!.locator, 'D:\\played.mkv');

      final only = await db.markedOnly();
      expect(only.single.locator, 'D:\\Shows\\S\\e1.mkv');
      expect(only.single.finished, isTrue);
    });

    test('nothing played yet is nothing played, however much is marked', () async {
      expect(await db.latestPlayed(), isNull);
      await db.markWatched([_mark(1)]);
      expect(await db.latestPlayed(), isNull);
      expect(await db.watchLobby().first, isEmpty);
    });

    test('once it is played it joins the rail, still watched', () async {
      await db.markWatched([_mark(1)]);
      final id = await db.upsertMedia(
        locator: 'D:\\Shows\\S\\e1.mkv',
        displayName: 'e1.mkv',
        sizeBytes: 1001,
        hash: _h(1),
      );
      final rail = await db.watchLobby().first;
      expect(rail.single.id, id);
      expect(rail.single.finished, isTrue);
      expect(await db.markedOnly(), isEmpty);
    });

    test('a film already in the history keeps its row and its play date', () async {
      final t0 = DateTime(2026, 6, 1);
      final id = await withClock(
        Clock.fixed(t0),
        () => db.upsertMedia(
          locator: 'D:\\Shows\\S\\e1.mkv',
          displayName: 'e1.mkv',
          sizeBytes: 1001,
          hash: _h(1),
        ),
      );
      await db.saveResume(_h(1), 600000, 2800000);
      final undo = await db.markWatched([_mark(1, durationMs: null)]);
      expect(undo.addedMedia, isEmpty);
      expect(undo.changedMedia, isEmpty);
      final card = (await db.watchLobby().first).single;
      expect(card.id, id);
      expect(card.finished, isTrue);
      expect(card.lastPlayedAt, t0);
      // The length it was last played with stands in for the one the library did not know.
      expect((await db.resumeFor(_h(1)))!.durationMs, 2800000);
    });

    test('a film of unknown length is watched all the same', () async {
      await db.markWatched([_mark(1, durationMs: null)]);
      final resume = (await db.resumeFor(_h(1)))!;
      expect(resume.finished, isTrue);
      expect(resume.durationMs, 1);
      expect((await db.markedOnly()).single.finished, isTrue);
    });

    test('a file played before it could be fingerprinted gets its fingerprint', () async {
      final id = await db.upsertMedia(
        locator: 'D:\\Shows\\S\\e1.mkv',
        displayName: 'e1.mkv',
        sizeBytes: 5,
      );
      final undo = await db.markWatched([_mark(1)]);
      expect(undo.changedMedia.single.id, id);
      expect((await db.watchLobby().first).single.finished, isTrue);
      await db.undoMarks(undo);
      final back = (await db.watchLobby().first).single;
      expect(back.hash, isNull);
      expect(back.finished, isFalse);
      expect(await db.resumeFor(_h(1)), isNull);
    });

    test('two copies of one film are two videos with one tick each', () async {
      final undo = await db.markWatched([_mark(1), _mark(1, locator: 'E:\\Copies\\e1.mkv')]);
      expect(undo.count, 1);
      expect(undo.addedMedia, hasLength(2));
      final all = await marks();
      expect(all.keys, containsAll(['D:\\Shows\\S\\e1.mkv', 'E:\\Copies\\e1.mkv']));
      expect(all.values.every((c) => c.finished), isTrue);
    });

    test('marking nothing changes nothing', () async {
      final undo = await db.markWatched(const []);
      expect(undo.isEmpty, isTrue);
      expect(undo.count, 0);
      expect((await db.markUnwatched(const [])).isEmpty, isTrue);
      await db.undoMarks(undo);
      expect(await marks(), isEmpty);
    });
  });

  group('undo', () {
    test('puts back exactly what was there: nothing, a place part-way, a watched film', () async {
      await db.upsertMedia(
        locator: 'D:\\Shows\\S\\e2.mkv',
        displayName: 'e2.mkv',
        sizeBytes: 1002,
        hash: _h(2),
      );
      await db.saveResume(_h(2), 600000, 3000000);
      await db.upsertMedia(
        locator: 'D:\\Shows\\S\\e3.mkv',
        displayName: 'e3.mkv',
        sizeBytes: 1003,
        hash: _h(3),
      );

      final undo = await db.markWatched([_mark(1), _mark(2), _mark(3)]);
      expect((await marks()).values.every((c) => c.finished), isTrue);
      await db.undoMarks(undo);

      final all = await marks();
      expect(all.keys, isNot(contains('D:\\Shows\\S\\e1.mkv')));
      expect(await db.resumeFor(_h(1)), isNull);
      expect(all['D:\\Shows\\S\\e2.mkv']!.positionMs, 600000);
      expect(all['D:\\Shows\\S\\e2.mkv']!.inProgress, isTrue);
      expect(all['D:\\Shows\\S\\e3.mkv']!.finished, isFalse);
      expect(await db.resumeFor(_h(3)), isNull);
    });
  });

  group('marked as not watched', () {
    test('a played film keeps its place in the history and loses its progress', () async {
      final id = await db.upsertMedia(
        locator: 'D:\\Shows\\S\\e1.mkv',
        displayName: 'e1.mkv',
        sizeBytes: 1001,
        hash: _h(1),
      );
      await db.saveResume(_h(1), 3000000, 3000000);
      final undo = await db.markUnwatched([id]);
      expect(undo.count, 1);
      expect(undo.removedMedia, isEmpty);
      final card = (await db.watchLobby().first).single;
      expect(card.finished, isFalse);
      expect(card.positionMs, 0);
      expect(await db.resumeFor(_h(1)), isNull);

      await db.undoMarks(undo);
      expect((await db.watchLobby().first).single.finished, isTrue);
    });

    test('a video that was only ever marked reads as untouched again', () async {
      await db.markWatched([_mark(1), _mark(2)]);
      final one = (await db.markedOnly()).firstWhere((c) => c.locator.endsWith('e1.mkv'));
      final undo = await db.markUnwatched([one.id]);
      expect(undo.removedMedia.single.id, one.id);
      expect((await marks()).keys, ['D:\\Shows\\S\\e2.mkv']);
      expect(await db.resumeFor(_h(1)), isNull);

      await db.undoMarks(undo);
      final back = await marks();
      expect(back['D:\\Shows\\S\\e1.mkv']!.finished, isTrue);
      expect(back['D:\\Shows\\S\\e1.mkv']!.id, one.id);
    });

    test('leaves alone what has no fingerprint, no progress, or is not there', () async {
      final noHash = await db.upsertMedia(locator: 'a.mkv', displayName: 'a.mkv', sizeBytes: 1);
      final fresh = await db.upsertMedia(
        locator: 'b.mkv',
        displayName: 'b.mkv',
        sizeBytes: 1,
        hash: _h(9),
      );
      final undo = await db.markUnwatched([noHash, fresh, 4242]);
      expect(undo.isEmpty, isTrue);
      expect(await db.watchLobby().first, hasLength(2));
    });
  });

  group('hidden folders', () {
    test('are remembered in the order they were hidden', () async {
      expect(await db.hiddenFolders(), isEmpty);
      await db.writeHiddenFolders(['DCIM/Camera', r'D:\Clips']);
      expect(await db.hiddenFolders(), ['DCIM/Camera', r'D:\Clips']);
      expect(await db.readState('hidden_folders'), ['DCIM/Camera', r'D:\Clips']);
      await db.writeHiddenFolders(const []);
      expect(await db.hiddenFolders(), isEmpty);
    });

    test('anything else stored under the key reads as none', () async {
      await db.writeState('hidden_folders', {'not': 'a list'});
      expect(await db.hiddenFolders(), isEmpty);
      await db.writeState('hidden_folders', ['ok', 7, null]);
      expect(await db.hiddenFolders(), ['ok']);
    });

    test('travel with an export and merge into what is hidden here', () async {
      await db.writeHiddenFolders(['DCIM/Camera', 'Movies/Old']);
      final json = await db.exportLibrary(version: '2.3.0', platform: 'android');
      expect(json['hiddenFolders'], ['DCIM/Camera', 'Movies/Old']);

      final other = MarqueeDatabase(NativeDatabase.memory());
      await other.writeHiddenFolders(['Movies/Old', 'Download']);
      await other.importLibrary(json);
      expect(await other.hiddenFolders(), ['Movies/Old', 'Download', 'DCIM/Camera']);
      // An export from before 2.3 has no such list: nothing changes.
      await other.importLibrary({...json}..remove('hiddenFolders'));
      expect(await other.hiddenFolders(), ['Movies/Old', 'Download', 'DCIM/Camera']);
      await other.close();
    });
  });
}
