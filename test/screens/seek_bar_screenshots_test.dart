// Screenshots of the seek bar on its own, over a picture: the thin lit line at rest, the open
// strip under a mouse and under a finger, the head at both ends, and a close-up at three times
// the size (a 6 px line is hard to judge at one). Tagged `screenshot` (see screenshots_test.dart).
//
// The film is one of the harness's drawn frames, under the same scrim the player lays below
// its controls (80 % → 40 % → 0 % black), so the bar is seen as it is seen in the player.
@Tags(['screenshot'])
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/theme/tokens.dart';
import 'package:marquee/ui/components/film_gate.dart';

import 'harness.dart';

/// A film of 1 h 44 min with its chapters, 42 % in.
const double _length = 104 * 60.0;
final _chapters = <double, String>{
  0: 'Vienna',
  640: 'The Porter',
  1480: 'Anna',
  2933: 'The Ferris Wheel',
  4310: 'The Sewers',
  5600: 'The Cemetery',
};

FilmGate _gate({
  required bool desktop,
  double at = 0.42,
  double buffered = 0.5,
  double? loopA,
  double? loopB,
  Widget? preview,
}) => FilmGate(
  position: _length * at,
  duration: _length,
  buffered: _length * buffered,
  detents: _chapters.keys.toList(),
  chapterTitles: _chapters,
  loopA: loopA == null ? null : _length * loopA,
  loopB: loopB == null ? null : _length * loopB,
  // The player's own sizes (lib/ui/auditorium/controls/controls_bar.dart).
  height: desktop ? Tokens.gateHeightDesktop : Tokens.gateHeight * 0.7,
  hitHeight: desktop ? null : Tokens.targetMin,
  onSeek: (_) {},
  preview: preview,
);

/// [film] filling the room (letterboxed, as the player shows it), the player's bottom scrim,
/// and [gate] where the controls put it.
Widget _stage(Widget film, Widget gate) => ColoredBox(
  color: Tokens.pictureBg,
  child: Stack(
    fit: StackFit.expand,
    children: [
      Center(
        child: AspectRatio(aspectRatio: 16 / 9, child: film),
      ),
      const Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          height: 200,
          width: double.infinity,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Color(0xCC000000), Color(0x66000000), Color(0x00000000)],
              ),
            ),
          ),
        ),
      ),
      Positioned(left: Tokens.space4, right: Tokens.space4, bottom: 64, child: gate),
    ],
  ),
);

/// (file suffix, size, platform).
const _rooms = [
  ('desktop', kDesktop, TargetPlatform.windows),
  ('phone', kPhone, TargetPlatform.android),
  ('phone_landscape', kPhoneLandscape, TargetPlatform.android),
];

void main() {
  for (final (room, size, platform) in _rooms) {
    final desktop = platform == TargetPlatform.windows;

    testWidgets('seek bar at rest over a dark frame, $room', (t) async {
      final film = await fakeFilmPicture(t);
      await shoot(
        t,
        'seek_bar_rest_$room',
        _stage(film, _gate(desktop: desktop)),
        size: size,
        platform: platform,
      );
    });

    testWidgets('seek bar at rest over a bright frame, $room', (t) async {
      final film = await fakeFilmPicture(t, scene: FilmScene.office);
      await shoot(
        t,
        'seek_bar_rest_bright_$room',
        _stage(film, _gate(desktop: desktop, at: 0.08, buffered: 0.2)),
        size: size,
        platform: platform,
      );
    });
  }

  testWidgets('seek bar open under the mouse, with the frame of that moment, desktop', (t) async {
    final film = await fakeFilmPicture(t);
    final frame = await fakeFilmPicture(t, scene: FilmScene.neon, width: 384, height: 216);
    await shoot(
      t,
      'seek_bar_active_desktop',
      _stage(film, _gate(desktop: true, preview: frame)),
      platform: TargetPlatform.windows,
      act: (t) async {
        // A mouse over the bar, in the "Ferris Wheel" chapter.
        final gate = t.getRect(find.byType(FilmGate));
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(Offset(gate.left + gate.width * 0.58, gate.center.dy));
        await t.pump();
      },
    );
  });

  testWidgets('seek bar open under the mouse, an A–B loop marked, desktop', (t) async {
    final film = await fakeFilmPicture(t, scene: FilmScene.valley);
    await shoot(
      t,
      'seek_bar_active_loop_desktop',
      _stage(film, _gate(desktop: true, loopA: 0.30, loopB: 0.38)),
      platform: TargetPlatform.windows,
      act: (t) async {
        final gate = t.getRect(find.byType(FilmGate));
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(Offset(gate.left + gate.width * 0.2, gate.center.dy));
        await t.pump();
      },
    );
  });

  for (final (room, size, _) in _rooms.skip(1)) {
    // The picture while the finger is down is taken inside `act` (the finger has to lift
    // before the test ends); the one `shoot` takes afterwards shows the bar closed again.
    testWidgets('seek bar open under a dragging finger, then let go, $room', (t) async {
      final film = await fakeFilmPicture(t, scene: FilmScene.seaDusk);
      await shoot(
        t,
        'seek_bar_released_$room',
        _stage(film, _gate(desktop: false)),
        size: size,
        platform: TargetPlatform.android,
        act: (t) async {
          final gate = t.getRect(find.byType(FilmGate));
          final y = gate.bottom - 16;
          final finger = await t.startGesture(Offset(gate.left + gate.width * 0.42, y));
          await finger.moveBy(const Offset(30, 0));
          await finger.moveTo(Offset(gate.left + gate.width * 0.63, y));
          await settleShot(t);
          await expectLater(
            find.byKey(const ValueKey('shot')),
            matchesGoldenFile('goldens/seek_bar_active_$room.png'),
          );
          await finger.up();
        },
      );
    });
  }

  testWidgets('seek bar, three times the size: the head at the start, the middle and the end', (
    t,
  ) async {
    await shoot(
      t,
      'seek_bar_ends_closeup',
      ColoredBox(
        color: Tokens.pictureBg,
        child: FittedBox(
          child: SizedBox(
            width: 360,
            height: 180,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final at in const [0.0, 0.5, 1.0])
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.space6),
                    child: _gate(desktop: true, at: at, buffered: at + 0.15),
                  ),
              ],
            ),
          ),
        ),
      ),
      size: const Size(1080, 540),
      platform: TargetPlatform.windows,
    );
  });

  testWidgets('seek bar, three times the size: at rest above, open below', (t) async {
    await shoot(
      t,
      'seek_bar_states_closeup',
      ColoredBox(
        color: Tokens.pictureBg,
        child: FittedBox(
          child: SizedBox(
            width: 360,
            height: 180,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final key in const ['rest', 'open'])
                  Padding(
                    key: ValueKey(key),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.space6),
                    child: _gate(desktop: true, loopA: 0.6, loopB: 0.7),
                  ),
              ],
            ),
          ),
        ),
      ),
      size: const Size(1080, 540),
      platform: TargetPlatform.windows,
      act: (t) async {
        final gate = t.getRect(find.byKey(const ValueKey('open')));
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(Offset(gate.left + gate.width * 0.8, gate.center.dy));
        await t.pump();
      },
    );
  });
}
