// The Library's frames: which frame of a film is kept (past the black ones), what a folder's
// picture is made of, the two generations of frame names, and the queue that makes frames a
// few at a time, newest request first. The queue runs on fake time: no player, no Flutter.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:marquee/engine/library.dart';
import 'package:test/test.dart';

final _t0 = DateTime(2026, 10, 17, 21);

LibraryItem _item(String path, {int size = 1000}) =>
    LibraryItem.fromPath(path, sizeBytes: size, modifiedAt: _t0);

/// A picture of one colour, as RGBA bytes.
List<int> _flat(int r, int g, int b, {int pixels = 16}) => [
  for (var i = 0; i < pixels; i++) ...[r, g, b, 255],
];

void main() {
  group('how bright a frame is', () {
    test('black is 0, white is 255, and green counts for more than blue', () {
      expect(meanLuma(_flat(0, 0, 0)), 0);
      expect(meanLuma(_flat(255, 255, 255)), closeTo(255, 1e-9));
      expect(meanLuma(_flat(0, 255, 0)), greaterThan(meanLuma(_flat(255, 0, 0))));
      expect(meanLuma(_flat(255, 0, 0)), greaterThan(meanLuma(_flat(0, 0, 255))));
    });

    test('is the mean over the whole picture', () {
      final half = [..._flat(0, 0, 0, pixels: 8), ..._flat(200, 200, 200, pixels: 8)];
      expect(meanLuma(half), closeTo(100, 1e-9));
    });

    test('no pixels read as black, and a ragged tail is ignored', () {
      expect(meanLuma(const []), 0);
      expect(meanLuma(const [9, 9]), 0);
      expect(meanLuma([..._flat(100, 100, 100, pixels: 1), 7, 7]), closeTo(100, 1e-9));
    });
  });

  group('which frame is kept', () {
    test('the first place tried is a tenth of the way in', () {
      expect(nextGrabFraction(const []), 0.10);
      expect(kGrabFractions, [0.10, 0.25, 0.40]);
    });

    test('a bright first frame ends the search', () {
      expect(nextGrabFraction(const [80]), isNull);
      expect(nextGrabFraction(const [kDarkFrameLuma]), isNull);
      expect(brightestFrame(const [80]), 0);
    });

    test('black at 10 %, bright at 25 %: 25 % wins', () {
      expect(nextGrabFraction(const [3]), 0.25);
      expect(nextGrabFraction(const [3, 90]), isNull);
      expect(brightestFrame(const [3, 90]), 1);
    });

    test('dark twice: 40 % is tried, and then it stops wherever it is', () {
      expect(nextGrabFraction(const [3, 10]), 0.40);
      expect(nextGrabFraction(const [3, 10, 5]), isNull);
      expect(nextGrabFraction(const [3, 10, 120]), isNull);
    });

    test('a film that is dark everywhere keeps its brightest frame, the earliest of equals', () {
      expect(brightestFrame(const [3, 10, 5]), 1);
      expect(brightestFrame(const [7, 7, 7]), 0);
      expect(brightestFrame(const [2, 4, 9]), 2);
      expect(brightestFrame(const []), -1);
    });
  });

  group('a folder\'s picture', () {
    final videos = [for (var i = 1; i <= 6; i++) _item('D:\\Shows\\S\\e$i.mkv')];
    ({List<LibraryItem> frames, List<LibraryItem> wanted}) pictures({
      Set<int> have = const {},
      Set<int> broken = const {},
      List<LibraryItem>? of,
    }) => folderPictures(
      of ?? videos,
      hasFrame: (i) => have.contains(videos.indexOf(i) + 1),
      mayAsk: (i) => !broken.contains(videos.indexOf(i) + 1),
    );
    List<String> names(List<LibraryItem> items) => [for (final i in items) i.name];

    test('with no frames yet, the first four videos are asked for', () {
      final p = pictures();
      expect(p.frames, isEmpty);
      expect(names(p.wanted), ['e1.mkv', 'e2.mkv', 'e3.mkv', 'e4.mkv']);
    });

    test('four frames make the picture and nothing more is asked', () {
      final p = pictures(have: {1, 2, 3, 4, 5});
      expect(names(p.frames), ['e1.mkv', 'e2.mkv', 'e3.mkv', 'e4.mkv']);
      expect(p.wanted, isEmpty);
    });

    test('a video that gives no frame is passed over for the next one', () {
      final p = pictures(have: {1, 3}, broken: {2});
      expect(names(p.frames), ['e1.mkv', 'e3.mkv']);
      expect(names(p.wanted), ['e4.mkv', 'e5.mkv']);
    });

    test('a short folder gives what it has', () {
      final p = pictures(have: {1}, of: videos.sublist(0, 2));
      expect(names(p.frames), ['e1.mkv']);
      expect(names(p.wanted), ['e2.mkv']);
      final none = folderPictures(const [], hasFrame: (_) => true, mayAsk: (_) => true);
      expect(none.frames, isEmpty);
      expect(none.wanted, isEmpty);
    });
  });

  group('frame names', () {
    test('a frame made before 2.3 has another name than the one made now', () {
      final a = _item(r'D:\a.mkv');
      expect(thumbKey(a), isNot(legacyThumbKey(a)));
      expect(legacyThumbKey(a), matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(thumbKey(a), matches(RegExp(r'^[0-9a-f]{16}$')));
    });

    test('both follow the file: the same for the same bytes, new when it changes', () {
      final a = _item(r'D:\a.mkv');
      expect(thumbKey(a), thumbKey(_item(r'D:\a.mkv')));
      expect(legacyThumbKey(a), legacyThumbKey(_item(r'D:\a.mkv').withProbe(durationMs: 5)));
      expect(legacyThumbKey(a), isNot(legacyThumbKey(_item(r'D:\a.mkv', size: 2))));
      expect(thumbKey(a), isNot(thumbKey(_item(r'D:\b.mkv'))));
      // Asked twice of the same item: worked out once, the same answer.
      expect(thumbKey(a), thumbKey(a));
    });
  });

  group('how many frames at once', () {
    test('four on Android, one on Windows, two with cores to spare', () {
      expect(thumbsAtOnce(android: true, processors: 2), 4);
      expect(thumbsAtOnce(android: true, processors: 8), 4);
      expect(thumbsAtOnce(android: false, processors: 4), 1);
      expect(thumbsAtOnce(android: false, processors: 8), 2);
      expect(thumbsAtOnce(android: false, processors: 16), 2);
    });
  });

  group('the frame queue', () {
    test('forty frames of 30 ms each, four at a time, are done in well under 0.6 s', () {
      fakeAsync((async) {
        var inHand = 0, most = 0, made = 0;
        final runner = ThumbRunner<int>(
          atOnce: () => 4,
          make: (key, item) async {
            inHand++;
            if (inHand > most) most = inHand;
            await Future<void>.delayed(const Duration(milliseconds: 30));
            inHand--;
            made++;
          },
        );
        for (var i = 0; i < 40; i++) {
          runner.request('k$i', i);
        }
        expect(runner.running, 4);
        expect(runner.waiting, 36);
        async.elapse(const Duration(milliseconds: 299));
        expect(made, 36);
        async.elapse(const Duration(milliseconds: 1));
        expect(made, 40);
        expect(most, 4);
        expect(runner.idle, isTrue);
        // One at a time, with the old pause between frames, this was six seconds.
        expect(async.elapsed, lessThan(const Duration(milliseconds: 600)));
      });
    });

    test('what was asked for last is made first', () {
      fakeAsync((async) {
        final order = <String>[];
        var open = 0;
        final runner = ThumbRunner<String>(
          atOnce: () => open,
          make: (key, item) async {
            order.add(item);
            await Future<void>.delayed(const Duration(milliseconds: 10));
          },
        );
        for (final name in ['a', 'b', 'c', 'd']) {
          runner.request(name, name);
        }
        expect(order, isEmpty); // held: nothing may run yet
        open = 1;
        runner.kick();
        async.elapse(const Duration(milliseconds: 100));
        expect(order, ['d', 'c', 'b', 'a']);
      });
    });

    test('a frame that only replaces an older one waits for every missing frame', () {
      fakeAsync((async) {
        final order = <String>[];
        var open = 0;
        final runner = ThumbRunner<String>(
          atOnce: () => open,
          make: (key, item) async => order.add(item),
        );
        runner.request('old1', 'old1', again: true);
        runner.request('new1', 'new1');
        runner.request('old2', 'old2', again: true);
        runner.request('new2', 'new2');
        open = 1;
        runner.kick();
        async.flushMicrotasks();
        expect(order, ['new2', 'new1', 'old2', 'old1']);
      });
    });

    test('a card that scrolled away is not made; asking again moves it to the front', () {
      fakeAsync((async) {
        final order = <String>[];
        var open = 0;
        final runner = ThumbRunner<String>(
          atOnce: () => open,
          make: (key, item) async => order.add(item),
        );
        for (final name in ['a', 'b', 'c']) {
          runner.request(name, name);
        }
        runner.cancel('b');
        expect(runner.holds('b'), isFalse);
        expect(runner.request('a', 'a'), isTrue); // back on screen
        runner.request('c', 'c', again: true); // and one moves between the two queues
        expect(runner.waiting, 2);
        open = 1;
        runner.kick();
        async.flushMicrotasks();
        expect(order, ['a', 'c']);
      });
    });

    test('a frame in hand is not asked for twice', () {
      fakeAsync((async) {
        var made = 0;
        final runner = ThumbRunner<int>(
          atOnce: () => 2,
          make: (key, item) async {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            made++;
          },
        );
        expect(runner.request('a', 1), isTrue);
        expect(runner.holds('a'), isTrue);
        expect(runner.request('a', 1), isFalse);
        expect(runner.running, 1);
        expect(runner.waiting, 0);
        async.elapse(const Duration(milliseconds: 30));
        expect(made, 1);
        expect(runner.holds('a'), isFalse);
      });
    });

    test('holding stops new frames, lets the ones in hand finish, and carries on after', () {
      fakeAsync((async) {
        var made = 0;
        var open = 2;
        final runner = ThumbRunner<int>(
          atOnce: () => open,
          make: (key, item) async {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            made++;
          },
        );
        for (var i = 0; i < 6; i++) {
          runner.request('k$i', i);
        }
        open = 0; // a film opens
        async.elapse(const Duration(seconds: 1));
        expect(made, 2);
        expect(runner.running, 0);
        expect(runner.waiting, 4);
        expect(runner.idle, isFalse);
        open = 2; // the film closes
        runner.kick();
        async.elapse(const Duration(milliseconds: 60));
        expect(made, 6);
        expect(runner.idle, isTrue);
      });
    });

    test('a frame that fails does not stop the ones behind it', () {
      fakeAsync((async) {
        final made = <int>[];
        final runner = ThumbRunner<int>(
          atOnce: () => 1,
          make: (key, item) async {
            if (item == 2) throw StateError('no frame');
            made.add(item);
          },
        );
        for (var i = 1; i <= 3; i++) {
          runner.request('k$i', i);
        }
        async.flushMicrotasks();
        expect(made, [1, 3]);
        expect(runner.idle, isTrue);
      });
    });

    test('a lane rests between two frames when asked to', () {
      fakeAsync((async) {
        final at = <Duration>[];
        final runner = ThumbRunner<int>(
          atOnce: () => 1,
          gap: const Duration(milliseconds: 16),
          make: (key, item) async {
            at.add(async.elapsed);
            await Future<void>.delayed(const Duration(milliseconds: 30));
          },
        );
        runner.request('a', 1);
        runner.request('b', 2);
        async.elapse(const Duration(milliseconds: 45));
        expect(at, [Duration.zero]); // 30 ms of work, and still resting
        expect(runner.running, 0);
        expect(runner.idle, isFalse);
        async.elapse(const Duration(milliseconds: 1));
        expect(at, [Duration.zero, const Duration(milliseconds: 46)]);
        async.elapse(const Duration(milliseconds: 100));
        expect(runner.idle, isTrue);
      });
    });

    test('a backlog drops the oldest requests, replacements first', () {
      fakeAsync((async) {
        final order = <String>[];
        var open = 0;
        final runner = ThumbRunner<String>(
          atOnce: () => open,
          backlog: 3,
          make: (key, item) async => order.add(item),
        );
        runner.request('old', 'old', again: true);
        for (final name in ['a', 'b', 'c']) {
          runner.request(name, name);
        }
        expect(runner.holds('old'), isFalse);
        runner.request('d', 'd');
        expect(runner.holds('a'), isFalse);
        expect(runner.waiting, 3);
        runner.clear();
        expect(runner.waiting, 0);
        open = 4;
        runner.kick();
        async.flushMicrotasks();
        expect(order, isEmpty);
      });
    });
  });
}
