// The opening flight (lib/app.dart FlightLayer, lib/state/open_flight.dart): the tapped card's
// picture travels to where the film will be drawn, waits there as a still, and fades away.
// It is only ever a picture above the rooms.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/app.dart';
import 'package:marquee/state/open_flight.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';

import 'shell_fakes.dart';

const _window = Size(1280, 800);

/// A card's picture, low on the left of Home.
const _card = Rect.fromLTWH(96, 520, 320, 180);

/// A 16:9 film fitted to the 1280 x 800 room: full width, 40 px of black above and below.
const _picture = Rect.fromLTWH(0, 40, 1280, 720);

final _still = find.byKey(FlightLayer.frameKey);

void _expectRect(Rect actual, Rect wanted) {
  expect(actual.left, moreOrLessEquals(wanted.left, epsilon: 0.01));
  expect(actual.top, moreOrLessEquals(wanted.top, epsilon: 0.01));
  expect(actual.width, moreOrLessEquals(wanted.width, epsilon: 0.01));
  expect(actual.height, moreOrLessEquals(wanted.height, epsilon: 0.01));
}

/// The room with the flight layer above a button that counts its taps.
Future<ProviderContainer> _open(
  WidgetTester t, {
  bool reducedMotion = false,
  FilmSession? film,
  VoidCallback? onTapUnder,
}) async {
  t.view.physicalSize = _window;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWith(() => StandInSession(film)),
        firstPictureProvider.overrideWith(StandInFirstPicture.new),
      ],
      child: shellRoom(
        Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTapUnder),
            const FlightLayer(),
          ],
        ),
        reducedMotion: reducedMotion,
      ),
    ),
  );
  await t.pump();
  return ProviderScope.containerOf(t.element(find.byType(FlightLayer)));
}

/// What a card does on a tap: the flight is announced, then the film opens (here: the room
/// changes, as the session makes it do at once).
void _tapCard(ProviderContainer c, {File? frame, bool noFrame = false}) {
  c
      .read(openFlightProvider.notifier)
      .start(
        from: _card,
        frame: noFrame ? null : (frame ?? File('no-such-frame.jpg')),
        aspect: 16 / 9,
      );
  c.read(roomProvider.notifier).go(Room.auditorium);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 2));
}

double _opacity(WidgetTester t) => t
    .widget<FadeTransition>(
      find.descendant(of: find.byType(FlightLayer), matching: find.byType(FadeTransition)),
    )
    .opacity
    .value;

void main() {
  test('the picture rectangle is the film, as large as fits, centred', () {
    _expectRect(FlightLayer.pictureRect(_window, 16 / 9), _picture);
    // A film wider than the room is letterboxed; a narrower one is pillarboxed.
    _expectRect(
      FlightLayer.pictureRect(const Size(1000, 1000), 2),
      const Rect.fromLTWH(0, 250, 1000, 500),
    );
    _expectRect(
      FlightLayer.pictureRect(const Size(1000, 500), 1),
      const Rect.fromLTWH(250, 0, 500, 500),
    );
  });

  testWidgets('the still is at the card at 0 ms, between at 210, at the picture at 420', (t) async {
    final c = await _open(t);
    expect(_still, findsNothing);

    _tapCard(c);
    await t.pump();
    _expectRect(t.getRect(_still), _card);

    await t.pump(const Duration(milliseconds: 210));
    final mid = t.getRect(_still);
    expect(mid.width, greaterThan(_card.width));
    expect(mid.width, lessThan(_picture.width));
    expect(mid.top, lessThan(_card.top));
    expect(mid.top, greaterThan(_picture.top));
    // Still a rounded card on the way, a square picture on arrival.
    final clip = find.ancestor(of: _still, matching: find.byType(ClipRRect)).first;
    expect(t.widget<ClipRRect>(clip).borderRadius, isNot(BorderRadius.zero));

    await t.pump(const Duration(milliseconds: 210));
    _expectRect(t.getRect(_still), _picture);
    expect(t.widget<ClipRRect>(clip).borderRadius, BorderRadius.zero);
    expect(_opacity(t), 1);
    await _close(t);
  });

  testWidgets('it waits as a still, then fades when the film draws its first picture', (t) async {
    final c = await _open(t);
    _tapCard(c);
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    expect(_still, findsOneWidget);
    expect(_opacity(t), 1);

    (c.read(firstPictureProvider.notifier) as StandInFirstPicture).drawn();
    await t.pump();
    await t.pump(const Duration(milliseconds: 90));
    expect(_still, findsOneWidget, reason: 'a fade, never a cut');
    expect(_opacity(t), inExclusiveRange(0, 1));

    await t.pump(const Duration(milliseconds: 120));
    await t.pump();
    expect(_still, findsNothing);
    expect(c.read(openFlightProvider), isNull);
    await _close(t);
  });

  testWidgets('a film that never draws a picture loses its still after the cap', (t) async {
    final c = await _open(t);
    _tapCard(c);
    await t.pump();
    await t.pump(kFlightCap - const Duration(milliseconds: 100));
    expect(_still, findsOneWidget);
    expect(_opacity(t), 1);

    await t.pump(const Duration(milliseconds: 150));
    await t.pump(kFlightFade + const Duration(milliseconds: 50));
    await t.pump();
    expect(_still, findsNothing);
    expect(c.read(openFlightProvider), isNull);
    await _close(t);
  });

  testWidgets('the opening countdown coming up sends the still away', (t) async {
    // The film is still getting ready: after kLeaderDelay the countdown is due.
    final c = await _open(t, film: standInFilm());
    _tapCard(c);
    await t.pump();
    await t.pump(const Duration(milliseconds: 250));
    expect(_opacity(t), 1);
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(kFlightFade + const Duration(milliseconds: 50));
    await t.pump();
    expect(_still, findsNothing);
    await _close(t);
  });

  testWidgets('a film that could not open does not leave a still over Home', (t) async {
    final c = await _open(t);
    // The flight is announced, and the room never changes.
    c
        .read(openFlightProvider.notifier)
        .start(from: _card, frame: File('no-such-frame.jpg'), aspect: 16 / 9);
    await t.pump();
    expect(_still, findsOneWidget);
    // Landed (the frame after the last of the travel), and still in Home: it fades from there.
    await t.pump(kFlightTravel);
    await t.pump(const Duration(milliseconds: 20));
    expect(_still, findsOneWidget);
    await t.pump(kFlightFade + const Duration(milliseconds: 50));
    await t.pump();
    expect(_still, findsNothing);
    await _close(t);
  });

  testWidgets('clear() fades the still, it does not cut it', (t) async {
    final c = await _open(t);
    _tapCard(c);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    c.read(openFlightProvider.notifier).clear();
    await t.pump();
    await t.pump(const Duration(milliseconds: 90));
    expect(_still, findsOneWidget);
    expect(_opacity(t), inExclusiveRange(0, 1));
    await t.pump(const Duration(milliseconds: 150));
    await t.pump();
    expect(_still, findsNothing);
    await _close(t);
  });

  testWidgets('it never takes a touch from the room under it', (t) async {
    var taps = 0;
    final c = await _open(t, onTapUnder: () => taps++);
    _tapCard(c);
    await t.pump();
    await t.pump(kFlightTravel);
    // The middle of the window, under the still.
    await t.tapAt(_picture.center);
    await t.pump();
    expect(taps, 1);
    await _close(t);
  });

  testWidgets('with reduced motion there is no flight', (t) async {
    final c = await _open(t, reducedMotion: true);
    _tapCard(c);
    await t.pump();
    expect(_still, findsNothing);
    await t.pump(const Duration(milliseconds: 210));
    expect(_still, findsNothing);
    expect(c.read(openFlightProvider), isNull, reason: 'nothing is left waiting to fly');
    await _close(t);
  });

  testWidgets('a film opened without a card draws nothing', (t) async {
    final c = await _open(t);
    c.read(roomProvider.notifier).go(Room.auditorium);
    await t.pump();
    await t.pump(const Duration(milliseconds: 210));
    expect(_still, findsNothing);

    // A card with no picture of its own has nothing to fly either.
    _tapCard(c, noFrame: true);
    await t.pump();
    expect(_still, findsNothing);
    expect(c.read(openFlightProvider), isNull);
    await _close(t);
  });
}
