// Which refresh rate to ask a phone's screen for while a film plays.
//
// A 24-frames-a-second film on a 60 Hz screen cannot be shown evenly: frames are held for
// three refreshes, then two, then three, and every slow pan stutters. On a rate that is a
// whole multiple of the film's (120 Hz for 24, 50 Hz for 25) each frame is held equally long.
// This file only chooses; the platform layer (lib/platform/display_mode.dart) asks.

/// How far a screen's rate may be from a whole multiple of the film's and still count as one.
/// Half a percent takes in the television rates (23.976 on 120 Hz, 29.97 on 59.94 Hz) and
/// the way screens report themselves (59.999996, 119.88).
const double kRefreshMatchTolerance = 0.005;

/// Never ask for less than this. The controls and the seek bar are drawn on the same screen:
/// at 24 or 30 Hz the film would be even and everything around it would stutter.
const double kLowestRefreshRate = 48;

/// The rate to ask for, out of [rates] (what the screen offers at its present resolution),
/// for a film of [fps] frames a second: the lowest one that is a whole multiple of the film's
/// rate (24 gives 48, 72, 96, 120, 144; 25 gives 50, 100; 30 gives 60, 90, 120).
///
/// Null means "leave the screen alone": the film's rate is not known, or nothing on offer
/// fits it.
double? refreshRateFor(double? fps, Iterable<double> rates) {
  if (fps == null || !fps.isFinite || fps <= 0) return null;
  double? best;
  var bestMultiple = 0;
  var bestMiss = double.infinity;
  for (final rate in rates) {
    if (!rate.isFinite || rate < kLowestRefreshRate * (1 - kRefreshMatchTolerance)) continue;
    final multiple = (rate / fps).round();
    if (multiple < 1) continue;
    final exact = multiple * fps;
    final miss = (rate - exact).abs() / exact;
    if (miss > kRefreshMatchTolerance) continue;
    // The lowest multiple wins (less battery, same evenness); between two modes of the same
    // multiple (119.88 and 120), the nearer one.
    if (best == null || multiple < bestMultiple || (multiple == bestMultiple && miss < bestMiss)) {
      best = rate;
      bestMultiple = multiple;
      bestMiss = miss;
    }
  }
  return best;
}
