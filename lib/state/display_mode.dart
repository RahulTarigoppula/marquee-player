// Keeps the phone screen's refresh rate in step with the open film, so a 24-frames-a-second
// film on a 120 Hz screen is shown evenly instead of with the 3:2 stutter of 60 Hz. Android
// only: on Windows the desktop's mode is left alone.
//
// The screen is asked while a film that has started is on screen in the player, and given
// back the moment that stops being true: the film closed, Settings opened over it, picture in
// picture, the app unseen, or "Match the screen to the video" switched off. The rule that
// picks the rate is lib/engine/refresh_rate.dart.
import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../engine/refresh_rate.dart';
import '../platform/display_mode.dart';
import '../platform/pip.dart';
import '../player/engine.dart';
import 'providers.dart';
import 'session.dart';

/// libmpv may not know a film's frame rate at the instant it starts: it is asked again this
/// much later, at most [kFilmRateTries] times in all.
const Duration kFilmRateRetry = Duration(seconds: 1);
const int kFilmRateTries = 3;

/// The channel to the screen: replaced in tests.
final displayModeChannelProvider = Provider<DisplayModeChannel>((ref) => DisplayModeChannel());

/// The refresh rate the screen has been asked for on the film's behalf, in Hz; null while the
/// choice is the system's. Listened to once from the app shell at start-up; it then follows
/// the session for the app's life.
final displayModeProvider = NotifierProvider<DisplayModeNotifier, double?>(DisplayModeNotifier.new);

class DisplayModeNotifier extends Notifier<double?> {
  late DisplayModeChannel _channel;
  AppLifecycleListener? _lifecycle;
  Timer? _retry;
  bool _gone = false;
  bool _unseen = false;
  bool _busy = false;
  bool _again = false;

  /// What the screen was last asked for (null: nothing).
  double? _asked;

  /// The film whose rate is known, and that rate: read from libmpv once per film.
  PlayerEngine? _engine;
  double? _fps;
  int _tries = 0;

  @override
  double? build() {
    _channel = ref.read(displayModeChannelProvider);
    if (!_channel.supported) return null;
    final life = WidgetsBinding.instance.lifecycleState;
    _unseen = life == AppLifecycleState.paused || life == AppLifecycleState.hidden;
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        // Inactive is not unseen: a dialog or the notification shade over a playing film.
        if (state == AppLifecycleState.inactive) return;
        _unseen = state != AppLifecycleState.resumed;
        _sync();
      },
    );
    ref
      ..listen(
        sessionProvider.select((s) => (s?.engine, s?.started ?? false, s?.error != null)),
        (_, _) => _sync(),
      )
      ..listen(roomProvider, (_, _) => _sync())
      ..listen(pipProvider, (_, _) => _sync())
      ..listen(settingsValueProvider.select((s) => s.matchRefreshRate), (_, _) => _sync())
      ..onDispose(() {
        _gone = true;
        _retry?.cancel();
        _lifecycle?.dispose();
        if (_asked != null) unawaited(_channel.setRefreshRate(null));
      });
    // A film may already be open (the app was started by "Open with").
    scheduleMicrotask(_sync);
    return null;
  }

  /// One change at a time, and always ending on the latest facts: a film closed while the
  /// screen was being asked is noticed by the next turn of the loop.
  void _sync() {
    if (_gone) return;
    if (_busy) {
      _again = true;
      return;
    }
    unawaited(_follow());
  }

  Future<void> _follow() async {
    _busy = true;
    try {
      do {
        _again = false;
        _retry?.cancel();
        final rate = await _wanted();
        if (_gone) return;
        // Something changed while the film's rate was being read: decide again first.
        if (_again || rate == _asked) continue;
        final done = await _channel.setRefreshRate(rate);
        if (_gone) return;
        _asked = done ? rate : null;
        state = _asked;
      } while (_again);
    } on Object {
      // A screen that cannot be asked is a screen left as it was.
    } finally {
      _busy = false;
    }
  }

  /// The rate the screen should have now; null to leave it to the system.
  Future<double?> _wanted() async {
    if (_unseen || ref.read(pipProvider) || ref.read(roomProvider) != Room.auditorium) return null;
    if (!ref.read(settingsValueProvider).matchRefreshRate) return null;
    final s = ref.read(sessionProvider);
    // Between two films of a folder the player's room is empty for a moment, and the next
    // film takes another to start: the screen keeps the rate it has until then, instead of
    // blinking back to the system's and out again.
    if (s == null) return ref.read(sessionProvider.notifier).isOpening ? _asked : null;
    if (s.error != null || s.engine.isDisposed) return null;
    if (!s.started) return _asked;
    final engine = s.engine;
    if (!identical(engine, _engine)) {
      _engine = engine;
      _fps = null;
      _tries = 0;
    }
    var fps = _fps;
    if (fps == null) {
      try {
        fps = await engine.containerFps();
      } on Object {
        fps = null;
      }
      _fps = fps;
    }
    if (fps == null) {
      if (++_tries < kFilmRateTries && !_gone) _retry = Timer(kFilmRateRetry, _sync);
      return _asked;
    }
    return refreshRateFor(fps, await _channel.rates());
  }
}
