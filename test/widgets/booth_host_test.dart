// The subtitle panel stands beside the picture, never over it: where it goes in each kind of
// room, what the picture gives up for it, how it arrives and leaves, and that a phone gets a
// solid panel (no blur over a playing picture).
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/ui/auditorium/controls/widgets.dart' show kShortRoom;
import 'package:marquee/ui/booth/booth_sheet.dart';
import 'package:marquee/ui/booth/picture_inset.dart';
import 'package:marquee/ui/components/sync_rule.dart';

import '../screens/harness.dart';
import '../screens/player_fakes.dart';
import 'shell_fakes.dart' show shellRoom;

const _film = ColoredBox(color: Color(0xFF335577));

/// The three rooms the panel is laid out for: (name, size, platform, the panel is a column).
const _rooms = [
  ('desktop', kDesktop, TargetPlatform.windows, true),
  ('phone held sideways', kPhoneLandscape, TargetPlatform.android, true),
  ('phone held upright', kPhone, TargetPlatform.android, false),
];

/// The stand-in player with a video open, the panel [open] or shut.
Future<ProviderContainer> _player(
  WidgetTester t, {
  required Size size,
  bool open = true,
  bool motion = false,
  BoothSection start = BoothSection.top,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final video = fakeFilm();
  final container = ProviderContainer(
    overrides: screenOverrides(
      extra: [
        sessionProvider.overrideWith(() => RecordingSession(video)),
        playbackProvider.overrideWith((ref) => Stream.value(video.engine.snapshot)),
        boothOpenProvider.overrideWith(() => FixedToggle(open)),
        boothStartProvider.overrideWith(() => FixedBoothStart(start)),
      ],
    ),
  );
  addTearDown(container.dispose);
  const player = FakePlayer(film: _film);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: motion ? shellRoom(player) : roomFor(player),
    ),
  );
  await _settle(t);
  return container;
}

/// Past the panel's entrance and the picture's 240 ms move, in frames (a value that arrives
/// on one frame starts an animation on the next).
Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  test('the short room is the one the menus know', () {
    expect(kBoothShortRoom, kShortRoom);
  });

  group('where the panel goes', () {
    test('a window: a 380 px column under the top bar, the picture beside it', () {
      final l = boothLayout(kDesktop);
      expect(l.side, isTrue);
      expect(l.width, 380);
      expect(l.top, kBoothTopBar);
      expect(l.inset, const EdgeInsets.only(right: 380));
      expect(l.panelRect(kDesktop), const Rect.fromLTRB(900, 56, 1280, 800));
    });

    test('a phone held sideways: the right half, top to bottom', () {
      final l = boothLayout(kPhoneLandscape);
      expect(l.side, isTrue);
      expect(l.width, 457);
      expect(l.top, 0);
      expect(l.inset, const EdgeInsets.only(right: 457));

      final small = boothLayout(const Size(640, 360));
      expect(small.width, 320);
      expect(small.inset, const EdgeInsets.only(right: 320));
    });

    test('a phone held upright: a sheet under a 16:9 picture at the top', () {
      final l = boothLayout(kPhone);
      final picture = kPhone.width * 9 / 16;
      expect(l.side, isFalse);
      expect(l.maxHeight, kPhone.height - picture - kBoothGap);
      expect(l.inset, EdgeInsets.only(bottom: kPhone.height - picture));
      // The picture's room is exactly a 16:9 frame across the top.
      expect(l.pictureRoom(kPhone), Rect.fromLTWH(0, 0, kPhone.width, picture));
    });

    test('a status bar pushes the picture down and takes from the sheet', () {
      final l = boothLayout(kPhone, padTop: 24);
      final picture = kPhone.width * 9 / 16;
      expect(l.maxHeight, kPhone.height - 24 - picture - kBoothGap);
      expect(l.pictureRoom(kPhone).bottom, 24 + picture);
    });

    test('a tablet held upright gets the sheet too: a column would squeeze the picture', () {
      const tablet = Size(800, 1280);
      final l = boothLayout(tablet);
      expect(l.side, isFalse);
      expect(l.width, 560);
      expect(l.pictureRoom(tablet), const Rect.fromLTWH(0, 0, 800, 450));
    });

    test('a small window that is wider than tall still gets a column, not a sliver of a sheet', () {
      final l = boothLayout(const Size(640, 520));
      expect(l.side, isTrue);
      expect(l.width, 320);
    });

    test('the keyboard never leaves the sheet too small to type in', () {
      const small = Size(360, 640);
      final l = boothLayout(small, keyboard: 300);
      expect(l.maxHeight, greaterThanOrEqualTo(240));
      expect(l.maxHeight, lessThanOrEqualTo(340));
    });

    test('the panel and the picture never share a pixel', () {
      for (final room in const [
        kDesktop,
        kPhoneLandscape,
        kPhone,
        Size(640, 360),
        Size(360, 740),
        Size(800, 1280),
        Size(1920, 1080),
        Size(720, 480),
        Size(700, 500),
      ]) {
        final l = boothLayout(room);
        final panel = l.panelRect(room);
        final picture = l.pictureRoom(room);
        expect(panel.overlaps(picture), isFalse, reason: '$room: $panel over $picture');
        expect(picture.width, greaterThan(0), reason: '$room');
        expect(picture.height, greaterThan(0), reason: '$room');
      }
    });
  });

  for (final (name, size, platform, side) in _rooms) {
    testWidgets('$name: the panel does not cover the picture or its subtitle', (t) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final container = await _player(t, size: size);
        final panel = t.getRect(find.byKey(kBoothPanelKey));
        final picture = t.getRect(find.byKey(kFakePictureKey));
        final words = t.getRect(find.textContaining('old Vienna', findRichText: true).last);

        expect(panel.overlaps(picture), isFalse, reason: '$panel over $picture');
        expect(panel.overlaps(words), isFalse, reason: '$panel over the subtitle at $words');
        expect(picture.contains(words.center), isTrue, reason: 'the subtitle is on the picture');
        // The picture kept its shape and is as large as its room allows.
        expect(picture.width / picture.height, closeTo(16 / 9, 0.01));
        if (side) {
          expect(panel.right, size.width);
          expect(panel.bottom, size.height);
          expect(picture.right, lessThanOrEqualTo(panel.left));
          expect(container.read(pictureInsetProvider), EdgeInsets.only(right: panel.width));
        } else {
          expect(panel.bottom, size.height);
          expect(picture.top, 0);
          expect(picture.width, size.width);
          expect(picture.bottom, lessThanOrEqualTo(panel.top));
        }
        await _close(t);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('shut, the host shows nothing and the picture has the whole room', (t) async {
    final container = await _player(t, size: kDesktop, open: false);
    expect(find.byKey(kBoothPanelKey), findsNothing);
    expect(container.read(pictureInsetProvider), EdgeInsets.zero);
    expect(t.getRect(find.byKey(kFakePictureKey)), const Rect.fromLTWH(0, 40, 1280, 720));
    await _close(t);
  });

  testWidgets('opening gives the picture its inset; closing gives the room back', (t) async {
    final container = await _player(t, size: kDesktop, open: false);

    container.read(boothOpenProvider.notifier).set(true);
    await _settle(t);
    expect(find.byKey(kBoothPanelKey), findsOneWidget);
    expect(container.read(pictureInsetProvider), const EdgeInsets.only(right: 380));
    expect(t.getRect(find.byKey(kFakePictureKey)).right, 900);

    container.read(boothOpenProvider.notifier).set(false);
    await _settle(t);
    expect(find.byKey(kBoothPanelKey), findsNothing);
    expect(container.read(pictureInsetProvider), EdgeInsets.zero);
    expect(t.getRect(find.byKey(kFakePictureKey)).right, 1280);
    await _close(t);
  });

  testWidgets('the column slides in from the right edge and never past its place', (t) async {
    final container = await _player(t, size: kDesktop, open: false, motion: true);

    container.read(boothOpenProvider.notifier).set(true);
    await t.pump();
    await t.pump();
    var last = t.getRect(find.byKey(kBoothPanelKey)).left;
    expect(last, greaterThan(900), reason: 'it starts off its place, towards the edge');
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(milliseconds: 16));
      final left = t.getRect(find.byKey(kBoothPanelKey)).left;
      expect(left, greaterThanOrEqualTo(900.0), reason: 'no overshoot');
      expect(left, lessThanOrEqualTo(last + 0.01), reason: 'one way only');
      last = left;
    }
    expect(last, 900);

    // On the way out it is still there for a moment, moving back to the edge.
    container.read(boothOpenProvider.notifier).set(false);
    await t.pump();
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    expect(find.byKey(kBoothPanelKey), findsOneWidget);
    expect(t.getRect(find.byKey(kBoothPanelKey)).left, greaterThan(900));
    await t.pump(const Duration(milliseconds: 300));
    await t.pump();
    expect(find.byKey(kBoothPanelKey), findsNothing);
    await _close(t);
  });

  testWidgets('the sheet rises from the bottom edge and never past its place', (t) async {
    final container = await _player(t, size: kPhone, open: false, motion: true);

    container.read(boothOpenProvider.notifier).set(true);
    await t.pump();
    await t.pump();
    for (var i = 0; i < 60; i++) {
      await t.pump(const Duration(milliseconds: 16));
      expect(
        t.getRect(find.byKey(kBoothPanelKey)).bottom,
        greaterThanOrEqualTo(kPhone.height - 0.01),
        reason: 'no gap under the sheet',
      );
    }
    expect(t.getRect(find.byKey(kBoothPanelKey)).bottom, closeTo(kPhone.height, 0.5));
    await _close(t);
  });

  testWidgets('a phone gets a solid panel: nothing blurs the playing picture', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await _player(t, size: kPhoneLandscape);
      expect(find.byKey(kBoothPanelKey), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      await _close(t);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a desktop keeps the glass', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await _player(t, size: kDesktop);
      expect(find.byType(BackdropFilter), findsOneWidget);
      await _close(t);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a tap on the picture puts the panel away', (t) async {
    final container = await _player(t, size: kDesktop);
    await t.tapAt(const Offset(200, 400));
    await t.pump();
    expect(container.read(boothOpenProvider), isFalse);
    await _close(t);
  });

  testWidgets('asked to open at the search, the panel arrives with the search at its top', (
    t,
  ) async {
    final container = await _player(t, size: kPhoneLandscape, start: BoothSection.search);
    final panel = t.getRect(find.byKey(kBoothPanelKey));
    final heading = t.getRect(find.text(kFindSubtitlesHeading));
    expect(heading.top, lessThan(panel.top + 120), reason: 'just under the panel\'s title');
    // Taken: the next time it opens at its top again.
    expect(container.read(boothStartProvider), BoothSection.top);
    await _close(t);
  });

  testWidgets('the content and its order are as they were', (t) async {
    await _player(t, size: kPhone);
    final headings = [
      kFindSubtitlesHeading,
      kSubtitleTimingHeading,
      'How subtitles look',
      'Sound too early or late?',
    ];
    // Every part is laid out, on screen or below the fold: their order is their height.
    double? above;
    for (final h in headings) {
      final at = t.getRect(find.text(h)).top;
      if (above != null) expect(at, greaterThan(above), reason: h);
      above = at;
    }
    expect(find.text(kSubtitleOptions), findsOneWidget);
    await _close(t);
  });

  testWidgets('the timing rule over the picture lifts the picture above itself on a phone', (
    t,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      t.view.physicalSize = kPhoneLandscape;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      Widget room({required bool rule}) => UncontrolledProviderScope(
        container: container,
        child: roomFor(
          Stack(
            fit: StackFit.expand,
            children: [
              if (rule)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 100,
                  child: SyncRule(delayMs: 0, onChanged: (_) {}, onClose: () {}),
                ),
            ],
          ),
        ),
      );
      await t.pumpWidget(room(rule: true));
      await t.pump();
      final top = t.getRect(find.byType(SyncRule)).top;
      expect(
        container.read(pictureInsetProvider),
        EdgeInsets.only(bottom: kPhoneLandscape.height - top + 8),
      );

      await t.pumpWidget(room(rule: false));
      await t.pump();
      expect(container.read(pictureInsetProvider), EdgeInsets.zero);
      await _close(t);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a rule on a desktop asks for nothing', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: roomFor(
            Align(
              alignment: Alignment.bottomCenter,
              child: SyncRule(delayMs: 150, onChanged: (_) {}, onClose: () {}),
            ),
          ),
        ),
      );
      await t.pump();
      expect(container.read(pictureInsetProvider), EdgeInsets.zero);
      await _close(t);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the rule inside the panel (no close button) asks for nothing', (t) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: roomFor(
          Align(
            alignment: Alignment.bottomCenter,
            child: SyncRule(delayMs: 150, onChanged: (_) {}),
          ),
        ),
      ),
    );
    await t.pump();
    expect(container.read(pictureInsetProvider), EdgeInsets.zero);
    await _close(t);
  });
}
