// Which seeks libmpv is sent, and when.
//
// An exact seek decodes every frame from the keyframe before the target up to the target
// before anything new is shown: half a keyframe interval on average, a second or more of
// frozen picture on a 4K film. A keyframe seek shows one decoded frame. So a jump (the ±
// buttons, the arrow keys, a double-tap) goes to the keyframe first and lands exactly after:
// the picture moves at once, and a run of taps costs one exact seek at its end instead of one
// per tap. A drag along the seek bar uses the same keyframe queue, so the picture follows the
// finger.
//
// The planner also holds the place the viewer asked for ([SeekPlanner.pending]) so the clock
// and the playhead can show it in the same frame, before libmpv has answered.
//
// No mpv here: the player layer hands in what it knows (the position, the length, paused or
// not), is told what to send, and reports back when a seek has landed.
import 'dart:async';

import 'playback.dart' show clampSeek;

/// How long after the last jump of a run the exact landing is decided.
const Duration kSeekSettle = Duration(milliseconds: 180);

/// A keyframe this close to the target is good enough while the film plays: the second step
/// would be seen as a stutter and would gain nothing.
const Duration kSeekNear = Duration(seconds: 1);

/// The least time between two keyframe seeks: about ten pictures a second while dragging.
const Duration kCoarseEvery = Duration(milliseconds: 100);

/// A seek libmpv never reports as landed (a damaged file, a lost event) stops holding the
/// queue after this long.
const Duration kSeekLandTimeout = Duration(seconds: 1);

/// The shown position goes back to libmpv's own once libmpv reports one this close to the
/// target…
const Duration kPendingSeekNear = Duration(milliseconds: 1500);

/// …or after this long, whatever it reports (a stream that cannot seek).
const Duration kPendingSeekTimeout = Duration(seconds: 2);

enum SeekKind {
  /// To the keyframe before the target: one decoded frame, shown at once.
  keyframe,

  /// To the target itself.
  exact,
}

class SeekCommand {
  final SeekKind kind;
  final Duration target;
  const SeekCommand(this.kind, this.target);

  /// The command as libmpv takes it.
  List<String> get mpv => [
    'seek',
    (target.inMilliseconds / 1000).toStringAsFixed(3),
    kind == SeekKind.keyframe ? 'absolute+keyframes' : 'absolute+exact',
  ];

  @override
  bool operator ==(Object other) =>
      other is SeekCommand && other.kind == kind && other.target == target;

  @override
  int get hashCode => Object.hash(kind, target);

  @override
  String toString() => mpv.join(' ');
}

class SeekPlanner {
  SeekPlanner({
    required void Function(SeekCommand command) send,
    required Duration Function() position,
    required Duration Function() duration,
    required bool Function() paused,
    void Function()? onPending,
    void Function()? onIssued,
    void Function()? onLanded,
  }) : _send = send,
       _position = position,
       _duration = duration,
       _paused = paused,
       _onPending = onPending,
       _onIssued = onIssued,
       _onLanded = onLanded;

  final void Function(SeekCommand command) _send;

  /// Where libmpv says the film is (never [pending]).
  final Duration Function() _position;
  final Duration Function() _duration;
  final bool Function() _paused;

  /// [pending] changed: the shown position is different now.
  final void Function()? _onPending;

  /// A seek went to libmpv / the picture of one arrived. Not told about a drag: ten a second
  /// would bury every other timing in the log.
  final void Function()? _onIssued;
  final void Function()? _onLanded;

  /// A film read over the network: every seek is a new request to the server, so there is
  /// no keyframe step, only the one exact seek.
  bool remote = false;

  /// Where the viewer asked to be, until libmpv is there: what the clock should show.
  Duration? get pending => _pending;
  Duration? _pending;
  Timer? _pendingTimeout;

  /// The latest keyframe target not sent yet. Newer ones replace it: only the latest is ever
  /// sought.
  Duration? _want;
  bool _wantIsDrag = false;

  /// The seek libmpv is working on.
  SeekCommand? _flight;
  bool _flightTold = false;
  Timer? _flightTimeout;

  /// Runs for [kCoarseEvery] after each keyframe seek.
  Timer? _gap;

  /// Restarted by every jump; the exact landing is decided when it ends.
  Timer? _settle;

  /// Where the run of jumps ended.
  Duration? _run;

  /// The run has ended but its keyframe seek is still on its way: decide when it lands.
  Duration? _exactDue;

  /// Where the last keyframe seek landed.
  Duration? _keyframeAt;
  bool _closed = false;

  /// The seek bar let go, a chapter, a percent key, the resume point: one exact seek.
  void seekTo(Duration target) {
    if (_closed) return;
    final to = clampSeek(target, _duration());
    _dropKeyframes();
    _setPending(to);
    _dispatch(SeekCommand(SeekKind.exact, to));
  }

  /// A jump from where the viewer asked to be last, so a run of taps adds up here and not
  /// from whatever stale position libmpv reports in between.
  void seekBy(Duration delta) {
    if (_closed) return;
    final to = clampSeek((_pending ?? _position()) + delta, _duration());
    _setPending(to);
    if (remote) {
      _dropKeyframes();
      _dispatch(SeekCommand(SeekKind.exact, to));
      return;
    }
    _run = to;
    _exactDue = null;
    _want = to;
    _wantIsDrag = false;
    _settle?.cancel();
    _settle = Timer(kSeekSettle, _onSettle);
    _pump();
  }

  /// The picture under a finger that is still moving: keyframes only, the latest wins. The
  /// caller ends the drag with [seekTo].
  void scrubTo(Duration target) {
    if (_closed || remote) return;
    _settle?.cancel();
    _settle = null;
    _run = null;
    _exactDue = null;
    // The drag shows its own readout; the film's clock follows the pictures.
    _clearPending();
    _want = clampSeek(target, _duration());
    _wantIsDrag = true;
    _pump();
  }

  /// libmpv finished a seek and shows the frame at [at].
  void landed(Duration at) {
    final was = _flight;
    if (_closed || was == null) return;
    _flight = null;
    _flightTimeout?.cancel();
    _flightTimeout = null;
    if (_flightTold) _onLanded?.call();
    if (was.kind == SeekKind.keyframe) _keyframeAt = at;
    if (_want != null) {
      _pump();
      return;
    }
    final due = _exactDue;
    if (due != null && was.kind == SeekKind.keyframe) {
      _exactDue = null;
      _decide(due, at);
      return;
    }
    _maybeClearPending(at);
  }

  /// libmpv reported a position.
  void positionEvent(Duration at) => _maybeClearPending(at);

  void _onSettle() {
    _settle = null;
    final to = _run;
    if (to == null) return;
    if (_want != null) {
      // The last target never went out as a keyframe seek: go straight to it.
      _want = null;
      _dispatch(SeekCommand(SeekKind.exact, to));
    } else if (_flight?.kind == SeekKind.keyframe) {
      _exactDue = to;
    } else {
      _decide(to, _keyframeAt ?? _position());
    }
  }

  /// The run is over and its keyframe landed at [at]: is the second, exact step needed?
  void _decide(Duration to, Duration at) {
    if (_paused() || (at - to).abs() > kSeekNear) {
      // Paused, the viewer is looking at one frame: it must be the right one.
      _dispatch(SeekCommand(SeekKind.exact, to));
    } else {
      _maybeClearPending(at);
    }
  }

  void _pump() {
    final to = _want;
    if (to == null || _flight != null || _gap != null) return;
    _want = null;
    _keyframeAt = null;
    _gap = Timer(kCoarseEvery, () {
      _gap = null;
      _pump();
    });
    _dispatch(SeekCommand(SeekKind.keyframe, to), tell: !_wantIsDrag);
  }

  void _dispatch(SeekCommand command, {bool tell = true}) {
    _flight = command;
    _flightTold = tell;
    _flightTimeout?.cancel();
    _flightTimeout = Timer(kSeekLandTimeout, () => landed(_position()));
    if (tell) _onIssued?.call();
    _send(command);
  }

  void _dropKeyframes() {
    _want = null;
    _run = null;
    _exactDue = null;
    _settle?.cancel();
    _settle = null;
  }

  void _setPending(Duration to) {
    _pending = to;
    _pendingTimeout?.cancel();
    _pendingTimeout = Timer(kPendingSeekTimeout, _clearPending);
    _onPending?.call();
  }

  void _clearPending() {
    _pendingTimeout?.cancel();
    _pendingTimeout = null;
    if (_pending == null) return;
    _pending = null;
    _onPending?.call();
  }

  /// A keyframe step is still to come or to land: positions reported now are stops on the
  /// way, not the answer, and must not pull the clock back from the target.
  bool get _onTheWay =>
      _want != null || _settle != null || _exactDue != null || _flight?.kind == SeekKind.keyframe;

  void _maybeClearPending(Duration at) {
    final to = _pending;
    if (to == null || _onTheWay) return;
    if ((at - to).abs() <= kPendingSeekNear) _clearPending();
  }

  void close() {
    _closed = true;
    _pendingTimeout?.cancel();
    _flightTimeout?.cancel();
    _gap?.cancel();
    _settle?.cancel();
  }
}
