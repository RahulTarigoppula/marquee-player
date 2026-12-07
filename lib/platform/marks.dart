// Timing marks: when things happened, counted from the start of the process. Local only:
// they go to the device's own log (`adb logcat -s flutter`, or the console on Windows) and to
// the DevTools timeline, never anywhere else. They exist so "it feels faster" can be a number:
// CI reads them from the emulator's logcat and from the Windows playback test, and fails when
// a path that should take a tenth of a second takes a second.
//
//   MARQUEE_MARK open_tap 5321
//   MARQUEE_MARK play 5388
import 'dart:developer' as developer;

final Stopwatch _sinceStart = Stopwatch()..start();

/// The names in use, so a typo is a compile error and CI can list what it expects.
enum Mark {
  /// `main()` entered.
  main,

  /// The first frame of the app was drawn.
  firstFrame,

  /// Home has its content (not a loading state).
  homeReady,

  /// A film was asked for (a tap, a key, "Open with", the next episode).
  openTap,

  /// The player's room is on screen.
  room,

  /// libmpv has the file (its length and tracks are known).
  fileLoaded,

  /// The first video frame of the film was drawn.
  firstPicture,

  /// The film was told to play.
  play,

  /// A subtitle was attached to the film.
  subsAttached,

  /// A seek was sent to libmpv.
  seekIssued,

  /// The position reported by libmpv reached the seek's target.
  seekLanded,

  /// The viewer left the film.
  closeTap,

  /// Home was drawn again after a film.
  lobbyFrame,
}

/// Every mark so far, newest last: tests and the Windows playback test read this.
final List<({Mark mark, int ms})> marksSoFar = [];

/// Notes that [what] happened now.
void mark(Mark what) {
  final ms = _sinceStart.elapsedMilliseconds;
  if (marksSoFar.length >= 2000) marksSoFar.removeRange(0, 1000);
  marksSoFar.add((mark: what, ms: ms));
  // print() is what reaches `adb logcat` (tag "flutter") and the Windows console in a release
  // build; developer.log does not.
  // ignore: avoid_print
  print('MARQUEE_MARK ${what.name} $ms');
  developer.Timeline.instantSync('marquee.${what.name}');
}

/// Milliseconds from the latest [from] to the first [to] after it, or null when either is
/// missing.
int? markSpan(Mark from, Mark to) {
  final start = marksSoFar.lastIndexWhere((m) => m.mark == from);
  if (start < 0) return null;
  for (var i = start + 1; i < marksSoFar.length; i++) {
    if (marksSoFar[i].mark == to) return marksSoFar[i].ms - marksSoFar[start].ms;
  }
  return null;
}
