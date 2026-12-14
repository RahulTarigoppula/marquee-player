// The screen's refresh rate follows the film (lib/state/display_mode.dart): asked for once a
// film that has started is on screen in the player, given back whenever that stops being true.
// The rule that picks the rate has its own tests (test/engine/refresh_rate_test.dart); the
// screen here is a stand-in that records what it was asked.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/engine/models/settings.dart';
import 'package:marquee/platform/display_mode.dart';
import 'package:marquee/state/display_mode.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';

import 'shell_fakes.dart';

class _Screen extends DisplayModeChannel {
  final List<double> offered;
  final bool phone;
  _Screen(this.offered, {this.phone = true});

  /// Every request, in order: a rate, or null for "the system's choice again".
  final asked = <double?>[];

  @override
  bool get supported => phone;

  @override
  Future<List<double>> rates() async => offered;

  @override
  Future<bool> setRefreshRate(double? rate) async {
    asked.add(rate);
    return true;
  }
}

/// A container with the provider listened to, as the app shell does at start-up.
Future<ProviderContainer> _start(
  WidgetTester t,
  _Screen screen, {
  FilmSession? film,
  Settings settings = const Settings(),
}) async {
  final c = ProviderContainer(
    overrides: [
      displayModeChannelProvider.overrideWithValue(screen),
      sessionProvider.overrideWith(() => StandInSession(film)),
      settingsProvider.overrideWith(() => StandInSettings(settings)),
    ],
  );
  addTearDown(c.dispose);
  c.listen(displayModeProvider, (_, _) {});
  // Settings load in a microtask or two; the provider then looks at what is open.
  await t.pump(const Duration(milliseconds: 1));
  await t.pump(const Duration(milliseconds: 1));
  return c;
}

StandInSession _session(ProviderContainer c) => c.read(sessionProvider.notifier) as StandInSession;

/// Riverpod refreshes providers from a zero-length timer: a pump with no time in it leaves
/// that timer pending, and what it would have recomputed undone.
Future<void> _turn(WidgetTester t) async {
  await t.pump(const Duration(milliseconds: 1));
  await t.pump(const Duration(milliseconds: 1));
}

void main() {
  testWidgets('a 24 fps film that has started asks a 60 / 120 screen for 120', (t) async {
    final screen = _Screen([60, 120]);
    final c = await _start(t, screen);
    final film = standInFilm(fps: 24);

    // Opening: the room changes, the film is not playing yet.
    _session(c).show(film);
    c.read(roomProvider.notifier).go(Room.auditorium);
    await _turn(t);
    expect(screen.asked, isEmpty);
    expect(c.read(displayModeProvider), isNull);

    _session(c).show(film.copyWith(started: true));
    await _turn(t);
    expect(screen.asked, [120]);
    expect(c.read(displayModeProvider), 120);

    // Leaving the player gives the screen back.
    _session(c).show(null);
    c.read(roomProvider.notifier).go(Room.lobby);
    await _turn(t);
    expect(screen.asked, [120, null]);
    expect(c.read(displayModeProvider), isNull);
  });

  testWidgets('a screen with nothing that fits is left alone', (t) async {
    final screen = _Screen([60]);
    final c = await _start(t, screen);
    _session(c).show(standInFilm(fps: 24, started: true));
    c.read(roomProvider.notifier).go(Room.auditorium);
    await _turn(t);
    expect(screen.asked, isEmpty);
  });

  testWidgets('Settings over the film, and the app unseen, give the screen back', (t) async {
    final screen = _Screen([50, 60]);
    final c = await _start(t, screen);
    _session(c).show(standInFilm(fps: 25, started: true));
    c.read(roomProvider.notifier).go(Room.auditorium);
    await _turn(t);
    expect(screen.asked, [50]);

    c.read(roomProvider.notifier).go(Room.ticketOffice);
    await _turn(t);
    expect(screen.asked, [50, null]);
    c.read(roomProvider.notifier).go(Room.auditorium);
    await _turn(t);
    expect(screen.asked, [50, null, 50]);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await _turn(t);
    expect(screen.asked, [50, null, 50], reason: 'inactive is not unseen');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await _turn(t);
    expect(screen.asked, [50, null, 50, null]);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _turn(t);
    expect(screen.asked, [50, null, 50, null, 50]);
  });

  testWidgets('switching the setting off gives the screen back, on asks again', (t) async {
    final screen = _Screen([60, 120]);
    final c = await _start(t, screen);
    _session(c).show(standInFilm(fps: 30, started: true));
    c.read(roomProvider.notifier).go(Room.auditorium);
    await _turn(t);
    expect(screen.asked, [60]);

    await c.read(settingsProvider.notifier).save(const Settings(matchRefreshRate: false));
    await _turn(t);
    expect(screen.asked, [60, null]);
    await c.read(settingsProvider.notifier).save(const Settings());
    await _turn(t);
    expect(screen.asked, [60, null, 60]);
  });

  testWidgets('with the setting off nothing is ever asked', (t) async {
    final screen = _Screen([60, 120]);
    final c = await _start(t, screen, settings: const Settings(matchRefreshRate: false));
    _session(c).show(standInFilm(fps: 24, started: true));
    c.read(roomProvider.notifier).go(Room.auditorium);
    await _turn(t);
    expect(screen.asked, isEmpty);
  });

  testWidgets('the next film of a folder does not blink the screen back and forth', (t) async {
    final screen = _Screen([60, 120]);
    final c = await _start(t, screen);
    _session(c).show(standInFilm(fps: 24, started: true));
    c.read(roomProvider.notifier).go(Room.auditorium);
    await _turn(t);
    expect(screen.asked, [120]);

    // The next episode: not started yet, then started, at the same rate.
    final next = standInFilm(fps: 24);
    _session(c).show(next);
    await _turn(t);
    expect(screen.asked, [120]);
    _session(c).show(next.copyWith(started: true));
    await _turn(t);
    expect(screen.asked, [120]);

    // One at another rate moves the screen once, straight to the new rate.
    _session(c).show(standInFilm(fps: 30, started: true));
    await _turn(t);
    expect(screen.asked, [120, 60]);
  });

  testWidgets('a film whose rate libmpv does not know yet is asked again', (t) async {
    final screen = _Screen([60, 120]);
    final c = await _start(t, screen);
    final engine = _LateEngine();
    _session(c).show(standInFilm(started: true).withEngine(engine));
    c.read(roomProvider.notifier).go(Room.auditorium);
    await _turn(t);
    expect(screen.asked, isEmpty);

    engine.fpsNow = 24;
    await t.pump(kFilmRateRetry);
    await _turn(t);
    expect(screen.asked, [120]);
  });

  testWidgets('anywhere but a phone it does nothing at all', (t) async {
    final screen = _Screen([60, 120], phone: false);
    final c = await _start(t, screen);
    _session(c).show(standInFilm(fps: 24, started: true));
    c.read(roomProvider.notifier).go(Room.auditorium);
    await _turn(t);
    expect(screen.asked, isEmpty);
  });
}

/// A player whose frame rate becomes known a moment after it starts.
class _LateEngine extends StandInEngine {
  double? fpsNow;

  @override
  Future<double?> containerFps() async => fpsNow;
}

extension on FilmSession {
  /// This film, played by [engine].
  FilmSession withEngine(StandInEngine engine) =>
      FilmSession(file: file, engine: engine, threading: threading, title: title, started: started);
}
