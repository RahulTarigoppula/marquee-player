import 'package:fake_async/fake_async.dart';
import 'package:marquee/engine/emit_throttle.dart';
import 'package:test/test.dart';

const _window = Duration(milliseconds: 100);

void main() {
  group('the pace of player snapshots', () {
    test('shows a change that follows a quiet spell in the same turn', () {
      fakeAsync((async) {
        var snapshots = 0;
        final throttle = EmitThrottle(_window, () => snapshots++);
        throttle.mark(); // pause pressed
        expect(snapshots, 1, reason: 'no waiting for the end of a window');
        async.elapse(const Duration(seconds: 3));
        expect(snapshots, 1, reason: 'one change, one snapshot');
        throttle.mark();
        expect(snapshots, 2);
      });
    });

    test('turns 50 position ticks in a second into at most 11 snapshots', () {
      fakeAsync((async) {
        var snapshots = 0;
        final throttle = EmitThrottle(_window, () => snapshots++);
        for (var i = 0; i < 50; i++) {
          throttle.mark();
          async.elapse(const Duration(milliseconds: 20));
        }
        expect(snapshots, lessThanOrEqualTo(11));
        expect(snapshots, greaterThanOrEqualTo(10), reason: 'still ten a second');
      });
    });

    test('never loses the last change of a burst', () {
      fakeAsync((async) {
        final seen = <int>[];
        var value = 0;
        final throttle = EmitThrottle(_window, () => seen.add(value));
        value = 1;
        throttle.mark();
        value = 2;
        throttle.mark();
        value = 3;
        throttle.mark();
        expect(seen, [1]);
        async.elapse(_window);
        expect(seen, [1, 3], reason: 'the trailing snapshot carries the newest state');
        async.elapse(const Duration(seconds: 1));
        expect(seen, [1, 3]);
      });
    });

    test('lets what the viewer did out at once, inside a window too', () {
      fakeAsync((async) {
        var snapshots = 0;
        final throttle = EmitThrottle(_window, () => snapshots++);
        throttle.mark(); // a position tick
        async.elapse(const Duration(milliseconds: 10));
        throttle.flush(); // play pressed 10 ms later
        expect(snapshots, 2);
        // The window starts again at the flush: the next tick waits for its end.
        async.elapse(const Duration(milliseconds: 60));
        throttle.mark();
        expect(snapshots, 2);
        async.elapse(const Duration(milliseconds: 40));
        expect(snapshots, 3);
      });
    });

    test('a flush carries the changes that were waiting, so they are not sent twice', () {
      fakeAsync((async) {
        var snapshots = 0;
        final throttle = EmitThrottle(_window, () => snapshots++);
        throttle.mark();
        throttle.mark(); // waiting for the window
        throttle.flush();
        expect(snapshots, 2);
        async.elapse(const Duration(seconds: 1));
        expect(snapshots, 2);
      });
    });

    test('runs no timer while nothing changes', () {
      fakeAsync((async) {
        final throttle = EmitThrottle(_window, () {});
        expect(async.pendingTimers, isEmpty);
        throttle.mark();
        async.elapse(_window);
        expect(async.pendingTimers, isEmpty, reason: 'a paused film wakes nobody');
      });
    });

    test('says nothing once closed', () {
      fakeAsync((async) {
        var snapshots = 0;
        final throttle = EmitThrottle(_window, () => snapshots++);
        throttle.mark();
        throttle.mark();
        throttle.close();
        async.elapse(const Duration(seconds: 1));
        throttle.mark();
        throttle.flush();
        expect(snapshots, 1);
        expect(async.pendingTimers, isEmpty);
      });
    });
  });
}
