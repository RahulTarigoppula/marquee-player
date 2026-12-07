// What the eye follows while a film opens: the picture of the card that was tapped flies to
// where the film will be, waits there as a still, and gives way to the film's own first
// picture. None of it is in the film's way: the session opens at the tap whatever is drawn,
// and a film opened without a card (a key, "Open with", the next episode) has no flight.
//
// Three facts live here, each watched by what draws it (the app shell's FlightLayer and room
// switcher, the opening countdown):
//   openFlightProvider    the card that was tapped, until its still has faded
//   firstPictureProvider  the open film has drawn its first picture
//   leaderDueProvider     the film has been getting ready long enough to say so
import 'dart:async';
import 'dart:io';
import 'dart:ui' show Rect;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../player/engine.dart';
import 'session.dart';

/// The still travels from the card to the picture's place in this long.
const Duration kFlightTravel = Duration(milliseconds: 420);

/// The still, and the opening countdown, leave in this long. Always a fade, never a cut: the
/// still is the place the film was left at, the first picture is wherever libmpv landed.
const Duration kFlightFade = Duration(milliseconds: 180);

/// A still never waits longer than this for the film, counted from the tap.
const Duration kFlightCap = Duration(milliseconds: 1500);

/// A film that is ready sooner than this never shows the opening countdown: the room goes
/// from black to the picture, with no flash of a screen nobody had time to read.
const Duration kLeaderDelay = Duration(milliseconds: 300);

/// One flight: where the card's picture was on screen, the picture itself, and the film's
/// shape (width / height) so the still lands exactly where the film will be drawn.
class OpenFlight {
  /// The card's picture in global (window) coordinates.
  final Rect from;
  final File frame;
  final double aspect;

  /// Tells two flights apart, even from the same card.
  final int serial;

  const OpenFlight({
    required this.from,
    required this.frame,
    required this.aspect,
    required this.serial,
  });
}

class OpenFlightNotifier extends Notifier<OpenFlight?> {
  int _serial = 0;

  @override
  OpenFlight? build() => null;

  /// Called just before a film is opened from a card. [from] is the global rectangle of the
  /// card's picture, [frame] the file that picture was drawn from, [aspect] the film's width
  /// over its height. A card with no picture ([frame] null) or a rectangle that makes no
  /// sense starts nothing: the film opens without a flight, as it does from the keyboard.
  void start({required Rect from, required File? frame, required double aspect}) {
    if (frame == null || !from.isFinite || from.isEmpty || !aspect.isFinite || aspect <= 0) {
      state = null;
      return;
    }
    state = OpenFlight(from: from, frame: frame, aspect: aspect, serial: ++_serial);
  }

  /// Ends the flight. A still that is on screen fades away; it is never cut.
  void clear() => state = null;
}

final openFlightProvider = NotifierProvider<OpenFlightNotifier, OpenFlight?>(
  OpenFlightNotifier.new,
);

/// True once the open film has drawn its first picture (false again for the next film).
class FirstPictureNotifier extends Notifier<bool> {
  @override
  bool build() {
    final engine = ref.watch(sessionProvider.select((s) => s?.engine));
    if (engine == null) return false;
    var current = true;
    ref.onDispose(() => current = false);
    unawaited(
      _drawn(engine).then((drawn) {
        if (drawn && current) state = true;
      }),
    );
    return false;
  }

  static Future<bool> _drawn(PlayerEngine engine) async {
    try {
      await engine.controller.waitUntilFirstFrameRendered;
      return !engine.isDisposed;
    } on Object {
      return false; // no picture to wait for (a stand-in player in a test)
    }
  }
}

final firstPictureProvider = NotifierProvider<FirstPictureNotifier, bool>(FirstPictureNotifier.new);

/// True once the open film has been getting ready (`FilmSession.threadingVisible`) for
/// [kLeaderDelay] without a break: only then is the opening countdown worth drawing.
class LeaderDueNotifier extends Notifier<bool> {
  Timer? _timer;

  @override
  bool build() {
    ref
      ..onDispose(() => _timer?.cancel())
      // Each film has its own wait: the engine tells two films apart even when one follows
      // the other with no gap.
      ..listen(sessionProvider.select((s) => (s?.engine, s?.threadingVisible ?? false)), (_, now) {
        state = false;
        _wait(now.$2);
      });
    _wait(ref.read(sessionProvider)?.threadingVisible ?? false);
    return false;
  }

  void _wait(bool gettingReady) {
    _timer?.cancel();
    _timer = gettingReady ? Timer(kLeaderDelay, () => state = true) : null;
  }
}

final leaderDueProvider = NotifierProvider<LeaderDueNotifier, bool>(LeaderDueNotifier.new);
