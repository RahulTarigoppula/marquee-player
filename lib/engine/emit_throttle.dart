// The pace of the player's state stream.
//
// The controls redraw from snapshots of the player. Position ticks arrive up to 60 times a
// second and must not become 60 rebuilds, so snapshots are spaced a window apart. The first
// version waited a whole window before every snapshot, which made an isolated change (pause, a
// jump, a volume step) show a tenth of a second late. This one emits the FIRST change at once
// and only spaces out what follows it, and anything a person did with their hand goes out
// through [flush], whatever the window says.
import 'dart:async';

class EmitThrottle {
  EmitThrottle(this.window, this._emit);

  /// The least time between two snapshots made by [mark].
  final Duration window;
  final void Function() _emit;

  /// Runs for [window] after every snapshot. No timer at all while nothing changes: a paused
  /// film wakes nobody.
  Timer? _open;
  bool _dirty = false;
  bool _closed = false;

  /// Something changed. The snapshot goes out now when none went out in the last [window];
  /// otherwise once, at the end of the window.
  void mark() {
    if (_closed) return;
    if (_open == null) {
      _emitNow();
    } else {
      _dirty = true;
    }
  }

  /// Something the viewer did (play, pause, a seek, the volume): the snapshot goes out now,
  /// and the window starts again from here.
  void flush() {
    if (_closed) return;
    _open?.cancel();
    _emitNow();
  }

  void _emitNow() {
    _dirty = false;
    _open = Timer(window, _onWindow);
    _emit();
  }

  void _onWindow() {
    _open = null;
    if (_dirty && !_closed) _emitNow();
  }

  void close() {
    _closed = true;
    _open?.cancel();
    _open = null;
  }
}
