// The pause that lasts as long as a scrub. While a hand holds the seek bar (or swipes the
// picture) a playing film is paused, and plays on when the hand lets go. This is the memory
// of that: whether to play on is decided when the scrub ends, by everything that happened
// while it lasted.

/// What the film was doing when a scrub took hold of it, until the scrub ends.
class ScrubHold {
  bool? _wasPlaying;

  /// A scrub is in progress.
  bool get active => _wasPlaying != null;

  /// The film is paused for the scrub alone and plays on when it ends. Other apps' music
  /// must not start up for a pause like that.
  bool get resumes => _wasPlaying ?? false;

  /// A scrub takes hold of a film that is [playing]. True when the film is to be paused for
  /// it now. A scrub already in progress keeps what it knew (and nothing is paused twice).
  bool begin({required bool playing}) {
    if (active) return false;
    _wasPlaying = playing;
    return playing;
  }

  /// Something paused the film ON PURPOSE while the scrub held it (headphones unplugged, a
  /// call, the sleep timer, the app going unseen). The film is paused already, so that pause
  /// does nothing by itself: what it must change is the end of the scrub, which no longer
  /// plays on. True when it did change that.
  bool pausedOnPurpose() {
    if (!resumes) return false;
    _wasPlaying = false;
    return true;
  }

  /// The hand let go (or the scrub was abandoned). True when the film plays on.
  bool end() {
    final play = resumes;
    _wasPlaying = null;
    return play;
  }

  /// A new film, or none: nothing is held.
  void reset() => _wasPlaying = null;
}
