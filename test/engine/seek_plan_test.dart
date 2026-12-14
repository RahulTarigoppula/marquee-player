import 'package:fake_async/fake_async.dart';
import 'package:marquee/engine/seek_plan.dart';
import 'package:test/test.dart';

Duration _s(num seconds) => Duration(milliseconds: (seconds * 1000).round());

/// A film as libmpv would report it: a keyframe every [gop] seconds, and seeks that land when
/// the test says so.
class _Film {
  _Film({this.gop = 4, num at = 100, num length = 7200, this.paused = false})
    : position = _s(at),
      duration = _s(length) {
    planner = SeekPlanner(
      send: sent.add,
      position: () => position,
      duration: () => duration,
      paused: () => paused,
      onPending: () => shown.add(planner.pending),
      onIssued: () => issued++,
      onLanded: () => landings++,
    );
  }

  final num gop;
  Duration position;
  Duration duration;
  bool paused;
  final sent = <SeekCommand>[];

  /// Every value [SeekPlanner.pending] took, in order.
  final shown = <Duration?>[];
  var issued = 0;
  var landings = 0;
  late final SeekPlanner planner;

  List<SeekCommand> get keyframes => [
    for (final c in sent)
      if (c.kind == SeekKind.keyframe) c,
  ];
  List<SeekCommand> get exacts => [
    for (final c in sent)
      if (c.kind == SeekKind.exact) c,
  ];

  /// libmpv finishes the last seek it was sent: the keyframe before the target, or the target.
  void land() {
    final c = sent.last;
    final ms = c.target.inMilliseconds;
    final step = (gop * 1000).round();
    position = c.kind == SeekKind.keyframe ? Duration(milliseconds: ms - ms % step) : c.target;
    planner.landed(position);
    planner.positionEvent(position);
  }
}

void main() {
  group('the commands', () {
    test('are mpv seeks to an absolute place, by keyframe or exact', () {
      expect(SeekCommand(SeekKind.keyframe, _s(83.5)).mpv, [
        'seek',
        '83.500',
        'absolute+keyframes',
      ]);
      expect(SeekCommand(SeekKind.exact, _s(150)).mpv, ['seek', '150.000', 'absolute+exact']);
      expect(SeekCommand(SeekKind.exact, _s(150)).toString(), 'seek 150.000 absolute+exact');
      expect(SeekCommand(SeekKind.exact, _s(1)), SeekCommand(SeekKind.exact, _s(1)));
      expect(SeekCommand(SeekKind.exact, _s(1)), isNot(SeekCommand(SeekKind.keyframe, _s(1))));
      expect(
        SeekCommand(SeekKind.exact, _s(1)).hashCode,
        SeekCommand(SeekKind.exact, _s(1)).hashCode,
      );
    });
  });

  group('a run of jumps', () {
    test('five jumps of ten seconds in half a second: keyframes, then one exact landing', () {
      fakeAsync((async) {
        final film = _Film(gop: 4, at: 100);
        for (var i = 0; i < 5; i++) {
          film.planner.seekBy(_s(10));
          async.elapse(const Duration(milliseconds: 30));
          film.land();
          async.elapse(const Duration(milliseconds: 70));
        }
        expect(film.exacts, isEmpty, reason: 'nothing exact while the taps keep coming');
        expect(film.keyframes.map((c) => c.target), [
          for (final t in [110, 120, 130, 140, 150]) _s(t),
        ]);
        async.elapse(const Duration(seconds: 1));
        // The keyframe before 2:30 is at 2:28: two seconds short, so the exact step follows.
        expect(film.exacts, [SeekCommand(SeekKind.exact, _s(150))]);
        expect(film.exacts.single.mpv, ['seek', '150.000', 'absolute+exact']);
        expect(film.sent.last.kind, SeekKind.exact);
        film.land();
        async.elapse(const Duration(seconds: 5));
        expect(film.sent, hasLength(6), reason: 'and nothing after it');
      });
    });

    test('adds up from the place asked for, not from where libmpv happens to be', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        film.planner.seekBy(_s(10));
        film.planner.seekBy(_s(10));
        film.planner.seekBy(_s(-5));
        // libmpv has not moved at all yet.
        expect(film.position, _s(100));
        expect(film.planner.pending, _s(115));
        expect(film.shown, [_s(110), _s(120), _s(115)]);
      });
    });

    test('stays on a keyframe that is within a second of the target while playing', () {
      fakeAsync((async) {
        final film = _Film(gop: 0.5, at: 100);
        film.planner.seekBy(_s(10.2));
        async.elapse(const Duration(milliseconds: 40));
        film.land(); // 110.0, the target is 110.2
        async.elapse(const Duration(seconds: 3));
        expect(film.sent, [SeekCommand(SeekKind.keyframe, _s(110.2))]);
        expect(film.planner.pending, isNull);
      });
    });

    test('always lands exactly on a paused film: the one frame shown must be the right one', () {
      fakeAsync((async) {
        final film = _Film(gop: 0.5, at: 100, paused: true);
        film.planner.seekBy(_s(10.2));
        async.elapse(const Duration(milliseconds: 40));
        film.land();
        async.elapse(const Duration(seconds: 1));
        expect(film.exacts, [SeekCommand(SeekKind.exact, _s(110.2))]);
      });
    });

    test('keeps one seek in flight and only ever seeks the latest target', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        // A held arrow key: 20 repeats in 600 ms, and a decoder that needs 250 ms a keyframe.
        for (var i = 0; i < 20; i++) {
          film.planner.seekBy(_s(5));
          async.elapse(const Duration(milliseconds: 30));
          if (i == 8 || i == 17) film.land();
        }
        expect(film.keyframes.map((c) => c.target), [_s(105), _s(145), _s(190)]);
        expect(film.exacts, isEmpty);
        expect(film.planner.pending, _s(200));
      });
    });

    test('sends no more than ten keyframe seeks a second, however fast libmpv lands', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        for (var i = 0; i < 100; i++) {
          film.planner.seekBy(_s(1));
          async.elapse(const Duration(milliseconds: 5));
          film.land();
          async.elapse(const Duration(milliseconds: 5));
        }
        expect(film.keyframes.length, lessThanOrEqualTo(11));
        expect(film.keyframes.length, greaterThanOrEqualTo(9));
      });
    });

    test('goes straight to the target when the last jump never went out as a keyframe', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        film.planner.seekBy(_s(10)); // sent, and slow to land
        async.elapse(const Duration(milliseconds: 50));
        film.planner.seekBy(_s(10)); // waits behind it
        async.elapse(kSeekSettle);
        expect(film.sent, [
          SeekCommand(SeekKind.keyframe, _s(110)),
          SeekCommand(SeekKind.exact, _s(120)),
        ]);
        film.land();
        async.elapse(const Duration(seconds: 3));
        expect(film.sent, hasLength(2));
        expect(film.planner.pending, isNull);
      });
    });

    test('decides on landing when the keyframe is still on its way as the run ends', () {
      fakeAsync((async) {
        final film = _Film(gop: 4, at: 100);
        film.planner.seekBy(_s(10));
        async.elapse(const Duration(milliseconds: 400)); // the run ended at 180 ms
        expect(film.sent, hasLength(1));
        film.land(); // 108: two seconds short
        expect(film.sent.last, SeekCommand(SeekKind.exact, _s(110)));
      });
    });

    test('a seek libmpv never reports as landed stops holding the queue', () {
      fakeAsync((async) {
        final film = _Film(gop: 4, at: 100);
        film.planner.seekBy(_s(10));
        async.elapse(kSeekLandTimeout + const Duration(milliseconds: 10));
        // Counted as landed where libmpv says it is (still 100): the exact step follows.
        expect(film.sent, [
          SeekCommand(SeekKind.keyframe, _s(110)),
          SeekCommand(SeekKind.exact, _s(110)),
        ]);
      });
    });

    test('never jumps before the start or onto the end', () {
      fakeAsync((async) {
        final film = _Film(at: 3, length: 60);
        film.planner.seekBy(_s(-10));
        expect(film.planner.pending, Duration.zero);
        expect(film.sent.single.target, Duration.zero);
        film.land();
        async.elapse(const Duration(seconds: 3));
        film.planner.seekBy(_s(500));
        expect(film.planner.pending, _s(59), reason: 'one second short of the end');
      });
    });
  });

  group('an absolute seek', () {
    test('is one exact seek, clamped to the film', () {
      fakeAsync((async) {
        final film = _Film(at: 100, length: 600);
        film.planner.seekTo(_s(300));
        expect(film.sent, [SeekCommand(SeekKind.exact, _s(300))]);
        film.planner.seekTo(_s(9999));
        expect(film.sent.last, SeekCommand(SeekKind.exact, _s(599)));
        film.planner.seekTo(_s(-4));
        expect(film.sent.last, SeekCommand(SeekKind.exact, Duration.zero));
        async.elapse(const Duration(seconds: 5));
        expect(film.keyframes, isEmpty);
      });
    });

    test('ends a run of jumps: no keyframe and no second landing follow it', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        film.planner.seekBy(_s(10));
        film.planner.seekBy(_s(10)); // waiting
        film.planner.seekTo(_s(500));
        film.land();
        async.elapse(const Duration(seconds: 5));
        expect(film.sent, [
          SeekCommand(SeekKind.keyframe, _s(110)),
          SeekCommand(SeekKind.exact, _s(500)),
        ]);
      });
    });
  });

  group('a film read over the network', () {
    test('gets one exact seek per jump and never a keyframe step', () {
      fakeAsync((async) {
        final film = _Film(at: 100)..planner.remote = true;
        film.planner.seekBy(_s(10));
        film.planner.seekBy(_s(10));
        async.elapse(const Duration(seconds: 5));
        expect(film.sent, [
          SeekCommand(SeekKind.exact, _s(110)),
          SeekCommand(SeekKind.exact, _s(120)),
        ]);
        expect(film.sent.every((c) => !c.mpv.last.contains('keyframes')), isTrue);
      });
    });

    test('is not scrubbed at all', () {
      fakeAsync((async) {
        final film = _Film(at: 100)..planner.remote = true;
        film.planner.scrubTo(_s(400));
        async.elapse(const Duration(seconds: 5));
        expect(film.sent, isEmpty);
      });
    });
  });

  group('dragging along the film', () {
    test('sends keyframe seeks only, at most ten a second, the latest target winning', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        // A finger moving for one second, reported 60 times, with a quick decoder.
        for (var i = 1; i <= 60; i++) {
          film.planner.scrubTo(_s(100 + i * 10));
          async.elapse(const Duration(milliseconds: 8));
          if (film.sent.isNotEmpty) film.land();
          async.elapse(const Duration(milliseconds: 8));
        }
        expect(film.exacts, isEmpty, reason: 'the caller lands the drag with seekTo');
        expect(film.keyframes.length, lessThanOrEqualTo(11));
        expect(film.keyframes.length, greaterThanOrEqualTo(8));
        async.elapse(const Duration(seconds: 5));
        expect(film.keyframes.last.target, _s(700), reason: 'where the finger stopped');
        expect(film.exacts, isEmpty, reason: 'and no landing by itself afterwards');
      });
    });

    test('waits for the picture before asking for the next one', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        film.planner.scrubTo(_s(200));
        async.elapse(const Duration(milliseconds: 300));
        film.planner.scrubTo(_s(300));
        film.planner.scrubTo(_s(400));
        expect(film.sent, hasLength(1), reason: 'the first is still decoding');
        film.land();
        expect(film.sent.last, SeekCommand(SeekKind.keyframe, _s(400)));
        expect(film.sent, hasLength(2));
      });
    });

    test('takes over from a run of jumps and leaves the clock to the pictures', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        film.planner.seekBy(_s(10));
        expect(film.planner.pending, _s(110));
        film.planner.scrubTo(_s(300));
        expect(film.planner.pending, isNull);
        film.land();
        async.elapse(const Duration(seconds: 5));
        expect(film.exacts, isEmpty, reason: 'the run it interrupted does not land later');
      });
    });

    test('is clamped to the film', () {
      fakeAsync((async) {
        final film = _Film(at: 100, length: 600);
        film.planner.scrubTo(_s(-20));
        expect(film.sent.last.target, Duration.zero);
        film.land();
        async.elapse(const Duration(seconds: 1));
        film.planner.scrubTo(_s(5000));
        expect(film.sent.last.target, _s(599));
      });
    });
  });

  group('the place shown while libmpv is on its way', () {
    test('is the target at once, and libmpv\'s own position again once it is there', () {
      fakeAsync((async) {
        final film = _Film(at: 600);
        film.planner.seekTo(_s(3000));
        expect(film.planner.pending, _s(3000), reason: 'no frame shows the old place');
        // A tick from before the seek: far from the target, so it changes nothing.
        film.planner.positionEvent(_s(600.04));
        expect(film.planner.pending, _s(3000));
        film.land();
        expect(film.planner.pending, isNull);
        expect(film.shown, [_s(3000), null]);
      });
    });

    test('is not pulled back by the keyframes a run of jumps passes through', () {
      fakeAsync((async) {
        final film = _Film(gop: 1, at: 100);
        film.planner.seekBy(_s(10.5));
        async.elapse(const Duration(milliseconds: 30));
        film.land(); // 110.0: within 1.5 s of the target, but the run is not over
        expect(film.planner.pending, _s(110.5));
        async.elapse(kSeekSettle);
        // Over now, and close enough for a playing film: the clock is libmpv's again.
        expect(film.exacts, isEmpty);
        expect(film.planner.pending, isNull);
      });
    });

    test('holds through the keyframe and lets go at the exact landing', () {
      fakeAsync((async) {
        final film = _Film(gop: 10, at: 100);
        film.planner.seekBy(_s(15));
        async.elapse(const Duration(milliseconds: 30));
        film.land(); // 110: five seconds short
        async.elapse(kSeekSettle);
        expect(film.sent.last, SeekCommand(SeekKind.exact, _s(115)));
        expect(film.planner.pending, _s(115));
        film.land();
        expect(film.planner.pending, isNull);
      });
    });

    test('gives up after two seconds when libmpv never gets there', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        film.planner.seekTo(_s(900)); // a stream that cannot seek
        async.elapse(kPendingSeekTimeout - const Duration(milliseconds: 1));
        expect(film.planner.pending, _s(900));
        async.elapse(const Duration(milliseconds: 2));
        expect(film.planner.pending, isNull);
        expect(film.shown, [_s(900), null]);
      });
    });
  });

  group('timing marks', () {
    test('are told about every jump that goes to libmpv and every picture that arrives', () {
      fakeAsync((async) {
        final film = _Film(gop: 10, at: 100);
        film.planner.seekBy(_s(15));
        expect((film.issued, film.landings), (1, 0));
        async.elapse(const Duration(milliseconds: 30));
        film.land();
        expect((film.issued, film.landings), (1, 1));
        async.elapse(kSeekSettle);
        film.land();
        expect((film.issued, film.landings), (2, 2));
      });
    });

    test('are not told about a drag', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        film.planner.scrubTo(_s(300));
        film.land();
        expect((film.issued, film.landings), (0, 0));
      });
    });

    test('ignore a landing nobody asked for', () {
      fakeAsync((async) {
        final film = _Film(at: 100);
        film.planner.landed(_s(100)); // the file opening, a loop point
        expect(film.landings, 0);
        expect(film.sent, isEmpty);
      });
    });
  });

  test('a closed planner sends nothing and leaves no timer behind', () {
    fakeAsync((async) {
      final film = _Film(at: 100);
      film.planner.seekBy(_s(10));
      film.planner.close();
      expect(async.pendingTimers, isEmpty);
      film.planner.seekBy(_s(10));
      film.planner.seekTo(_s(10));
      film.planner.scrubTo(_s(10));
      film.planner.landed(_s(10));
      async.elapse(const Duration(seconds: 5));
      expect(film.sent, hasLength(1));
    });
  });
}
