// The player's menus as menu_panel.dart builds them from an open video: the subtitles a
// search found are one tap away (and fit a small phone held sideways without scrolling),
// Settings and the hardware decoding switch are in reach of the film, and a list opened from
// another slides in while the old one is still leaving.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/engine/models/models.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/ui/auditorium/controls/controls_bar.dart';
import 'package:marquee/ui/auditorium/controls/widgets.dart';
import 'package:marquee/ui/auditorium/menu_panel.dart';
import 'package:marquee/ui/booth/booth_sheet.dart' show BoothSection, boothStartProvider;

import '../screens/harness.dart';
import '../screens/player_fakes.dart';
import 'shell_fakes.dart' show shellRoom;

const _smallPhoneLandscape = Size(640, 360);

final _found = ThreadingState(
  phase: LeaderPhase.done,
  candidates: [
    foundSubtitle('201', 'en', downloads: 48210),
    foundSubtitle('202', 'hi', downloads: 9120),
    foundSubtitle('203', 'fr', downloads: 1),
    foundSubtitle('204', 'de'),
  ],
);

/// What the menu asked of the screen.
class _Calls {
  int closed = 0, booth = 0;
  final opened = <AuditoriumMenu>[];
}

/// The menu in its slot, as the player mounts it. Pumped again with another [menu] it is
/// the same panel showing another list.
Widget _menu(AuditoriumMenu menu, _Calls calls, {bool canGoBack = false}) => Stack(
  fit: StackFit.expand,
  children: [
    MenuSlot(
      desktop: false,
      builder: (maxHeight, sheet) => MenuPanel(
        menu: menu,
        canGoBack: canGoBack,
        desktop: false,
        maxHeight: maxHeight,
        fill: sheet,
        onBack: () {},
        onClose: () => calls.closed++,
        onOpen: calls.opened.add,
        onPickSubtitle: () {},
        onBooth: () => calls.booth++,
        onCueSheet: () {},
        onDetails: () {},
        onSync: () {},
      ),
    ),
  ],
);

/// Opens [menu] on a video in a room of [size]; [motion] leaves the animations on.
Future<(RecordingSession, _Calls, ProviderContainer)> _open(
  WidgetTester t,
  AuditoriumMenu menu, {
  FilmSession? film,
  Settings settings = const Settings(),
  Size size = _smallPhoneLandscape,
  bool motion = false,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final video = film ?? fakeFilm();
  final session = RecordingSession(video);
  final calls = _Calls();
  final container = ProviderContainer(
    overrides: screenOverrides(
      settings: settings,
      extra: [
        sessionProvider.overrideWith(() => session),
        playbackProvider.overrideWith((ref) => Stream.value(video.engine.snapshot)),
      ],
    ),
  );
  addTearDown(container.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: motion ? shellRoom(_menu(menu, calls)) : roomFor(_menu(menu, calls)),
    ),
  );
  // Settings arrive a moment after the first frame.
  await t.pump(const Duration(milliseconds: 100));
  await t.pump(const Duration(milliseconds: 100));
  return (session, calls, container);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  test('a found subtitle says its language and how it was matched', () {
    expect(foundSubtitleLabel(_found.candidates[0].candidate), 'English · by name');
    expect(
      foundSubtitleLabel(foundSubtitle('1', 'hi', exact: true).candidate),
      'Hindi · made for this file',
    );
    expect(foundSubtitleDetail(_found.candidates[0].candidate), '48,210 downloads');
    expect(foundSubtitleDetail(_found.candidates[2].candidate), '1 download');
    // A count of zero is "not known", so it is not said.
    expect(foundSubtitleDetail(_found.candidates[3].candidate), isNull);
  });

  testWidgets('the best three found subtitles are rows; a tap takes one and closes the menu', (
    t,
  ) async {
    final (session, calls, _) = await _open(
      t,
      AuditoriumMenu.subtitles,
      film: fakeFilm(threading: _found),
    );
    expect(find.text(kFoundOnline.toUpperCase()), findsOneWidget);
    expect(find.text('English · by name'), findsOneWidget);
    expect(find.text('Hindi · by name'), findsOneWidget);
    expect(find.text('French · by name'), findsOneWidget);
    expect(find.text('German · by name'), findsNothing, reason: 'three, not four');
    expect(find.text('48,210 downloads'), findsOneWidget);

    await t.tap(find.text('Hindi · by name'));
    await t.pump();
    expect(session.picked.single.candidate.id, '202');
    expect(calls.closed, 1);
    await _close(t);
  });

  testWidgets('with nothing found there is no "Found online", and the search is still a row', (
    t,
  ) async {
    await _open(t, AuditoriumMenu.subtitles);
    expect(find.text(kFoundOnline.toUpperCase()), findsNothing);
    expect(find.text(kFindSubtitlesOnline), findsOneWidget);
    expect(find.text(kSubtitleOptions), findsOneWidget);
    await _close(t);
  });

  testWidgets('on a small phone held sideways the found rows need no scrolling', (t) async {
    // Measured in the app's own typefaces: in the test font every letter is a 16 px square
    // and the labels would wrap.
    await loadAppFonts();
    await _open(t, AuditoriumMenu.subtitles, film: fakeFilm(threading: _found));
    for (final row in ['English · by name', 'Hindi · by name', 'French · by name']) {
      expect(t.getRect(find.text(row)).bottom, lessThanOrEqualTo(360.0), reason: row);
    }
    expect(t.getRect(find.text(kFindSubtitlesOnline)).bottom, lessThanOrEqualTo(360.0));
    expect(t.getRect(find.text(kSubtitleOptions)).bottom, lessThanOrEqualTo(360.0));
    await _close(t);
  });

  testWidgets('"Find subtitles online…" opens the subtitle panel at its search', (t) async {
    final (_, calls, container) = await _open(t, AuditoriumMenu.subtitles);
    await t.tap(find.text(kFindSubtitlesOnline));
    await t.pump();
    expect(calls.booth, 1);
    expect(container.read(boothStartProvider), BoothSection.search);
    await _close(t);
  });

  testWidgets('"Subtitle options…" opens it at the timing and the look', (t) async {
    final (_, calls, container) = await _open(t, AuditoriumMenu.subtitles);
    await t.tap(find.text(kSubtitleOptions));
    await t.pump();
    expect(calls.booth, 1);
    expect(container.read(boothStartProvider), BoothSection.timing);
    await _close(t);
  });

  testWidgets('More ends with Settings, which goes to the Settings room', (t) async {
    final (_, calls, container) = await _open(t, AuditoriumMenu.more, size: const Size(412, 915));
    await t.ensureVisible(find.text('Settings'));
    await t.pump();
    await t.tap(find.text('Settings'));
    await t.pump();
    expect(calls.closed, 1);
    expect(container.read(roomProvider), Room.ticketOffice);
    await _close(t);
  });

  testWidgets('Picture has the hardware decoding switch, showing the setting', (t) async {
    final (session, _, _) = await _open(t, AuditoriumMenu.picture, size: const Size(412, 915));
    await t.ensureVisible(find.text('Hardware decoding'));
    await t.pump();
    final row = find.ancestor(
      of: find.text('Hardware decoding'),
      matching: find.byType(MenuToggle),
    );
    expect(t.widget<MenuToggle>(row).value, isTrue);

    await t.tap(find.text('Hardware decoding'));
    await t.pump();
    expect(session.hardwareDecoding, [false]);
    await _close(t);
  });

  testWidgets('the switch is off when Settings say so, and a tap turns it on', (t) async {
    final (session, _, _) = await _open(
      t,
      AuditoriumMenu.picture,
      settings: const Settings(hwdec: 'no'),
      size: const Size(412, 915),
    );
    await t.ensureVisible(find.text('Hardware decoding'));
    await t.pump();
    final row = find.ancestor(
      of: find.text('Hardware decoding'),
      matching: find.byType(MenuToggle),
    );
    expect(t.widget<MenuToggle>(row).value, isFalse);

    await t.tap(find.text('Hardware decoding'));
    await t.pump();
    expect(session.hardwareDecoding, [true]);
    await _close(t);
  });

  testWidgets('a speed from the menu goes through the session, which remembers it', (t) async {
    final (session, _, _) = await _open(t, AuditoriumMenu.speed, size: const Size(412, 915));
    await t.tap(find.text('Normal'));
    await t.pump();
    expect(session.rates, [1.0]);
    await _close(t);
  });

  testWidgets('a list opened from another arrives while the old one is still leaving', (t) async {
    final (_, calls, container) = await _open(
      t,
      AuditoriumMenu.more,
      size: const Size(412, 915),
      motion: true,
    );
    expect(find.text('MORE'), findsOneWidget);

    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: shellRoom(_menu(AuditoriumMenu.picture, calls, canGoBack: true)),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    // Half-way through the 120 ms cross-fade both are there.
    expect(find.text('PICTURE'), findsOneWidget);
    expect(find.text('MORE'), findsOneWidget);

    await t.pump(const Duration(milliseconds: 100));
    await t.pump();
    expect(find.text('PICTURE'), findsOneWidget);
    expect(find.text('MORE'), findsNothing);
    await _close(t);
  });
}
