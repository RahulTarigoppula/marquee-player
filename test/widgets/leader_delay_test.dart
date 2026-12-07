// The opening countdown's timing (lib/ui/threading/threading_overlay.dart): it is drawn only
// when the film has been getting ready for kLeaderDelay, and it leaves by fading over the
// film's first picture.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/state/open_flight.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/ui/threading/subtitle_choice.dart' show kPlayWithoutSubtitles;
import 'package:marquee/ui/threading/threading_overlay.dart';

import 'shell_fakes.dart';

final _countdown = find.byKey(ThreadingOverlay.fadeKey);

/// The countdown mounted for as long as the player's room is, over a film that is [film].
Future<StandInSession> _open(WidgetTester t, FilmSession? film) async {
  t.view.physicalSize = const Size(1280, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWith(() => StandInSession(film)),
        settingsProvider.overrideWith(StandInSettings.new),
      ],
      child: shellRoom(const ThreadingOverlay(), reducedMotion: true),
    ),
  );
  final c = ProviderScope.containerOf(t.element(find.byType(ThreadingOverlay)));
  return c.read(sessionProvider.notifier) as StandInSession;
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 2));
}

double _opacity(WidgetTester t) => t.widget<FadeTransition>(_countdown).opacity.value;

void main() {
  test('the countdown waits 300 ms and leaves in 180', () {
    expect(kLeaderDelay, const Duration(milliseconds: 300));
    expect(kFlightFade, const Duration(milliseconds: 180));
  });

  testWidgets('a film that starts within 300 ms never shows the countdown', (t) async {
    final film = standInFilm();
    final session = await _open(t, film);
    expect(_countdown, findsNothing);
    await t.pump(const Duration(milliseconds: 250));
    expect(_countdown, findsNothing);
    expect(find.text(kPlayWithoutSubtitles), findsNothing);

    session.show(film.copyWith(started: true));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(_countdown, findsNothing);
    await t.pump(const Duration(seconds: 1));
    expect(_countdown, findsNothing);
    await _close(t);
  });

  testWidgets('a film still getting ready after 300 ms shows it', (t) async {
    await _open(t, standInFilm());
    await t.pump(const Duration(milliseconds: 250));
    expect(_countdown, findsNothing);
    await t.pump(const Duration(milliseconds: 100));
    expect(_countdown, findsOneWidget);
    expect(find.text(kPlayWithoutSubtitles), findsOneWidget);
    await t.pump(const Duration(milliseconds: 300));
    expect(_opacity(t), 1);
    await _close(t);
  });

  testWidgets('the 300 ms start again with each film', (t) async {
    final first = standInFilm();
    final session = await _open(t, first);
    await t.pump(const Duration(milliseconds: 200));
    // The next film takes the room with no gap: it has its own 300 ms.
    session.show(standInFilm());
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    expect(_countdown, findsNothing);
    await t.pump(const Duration(milliseconds: 150));
    expect(_countdown, findsOneWidget);
    await _close(t);
  });

  testWidgets('it leaves by fading over the picture, and takes no touch on the way', (t) async {
    final film = standInFilm();
    final session = await _open(t, film);
    await t.pump(const Duration(milliseconds: 350));
    await t.pump(const Duration(milliseconds: 300));
    expect(_opacity(t), 1);
    final pointer = find.ancestor(of: _countdown, matching: find.byType(IgnorePointer)).first;
    expect(t.widget<IgnorePointer>(pointer).ignoring, isFalse);

    session.show(film.copyWith(started: true));
    await t.pump();
    expect(_countdown, findsOneWidget, reason: 'a fade, never a cut');
    expect(t.widget<IgnorePointer>(pointer).ignoring, isTrue);
    await t.pump(const Duration(milliseconds: 90));
    expect(_opacity(t), inExclusiveRange(0, 1));

    await t.pump(const Duration(milliseconds: 120));
    await t.pump();
    expect(_countdown, findsNothing);
    await _close(t);
  });

  testWidgets('a film that closes takes the countdown with it at once', (t) async {
    final session = await _open(t, standInFilm());
    await t.pump(const Duration(milliseconds: 350));
    await t.pump(const Duration(milliseconds: 300));
    expect(_countdown, findsOneWidget);
    session.show(null);
    await t.pump();
    expect(_countdown, findsNothing);
    await _close(t);
  });
}
