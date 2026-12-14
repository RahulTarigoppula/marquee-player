// Home (lib/ui/lobby/lobby_screen.dart, lobby_hero.dart, film_card.dart): the film's picture
// leads and Resume is on the first screen at every size; a finished episode makes way for the
// next one; the picture is decoded no larger than it is drawn; a card's tap starts the opening
// flight from where its picture is; Enter and Ctrl+F do what a keyboard expects.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/engine/models/media.dart';
import 'package:marquee/platform/files.dart' show OpenedFile;
import 'package:marquee/state/library.dart';
import 'package:marquee/state/open_flight.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/state/thumbnails.dart';
import 'package:marquee/ui/lobby/lobby_actions.dart';
import 'package:marquee/ui/lobby/lobby_hero.dart';
import 'package:marquee/ui/lobby/lobby_screen.dart';

import '../screens/harness.dart';
import 'shell_fakes.dart';

/// A session that only writes down what it was asked to open.
class _Session extends StandInSession {
  final opened = <OpenedFile>[];
  final verified = <bool>[];

  @override
  Future<void> open(OpenedFile file, {bool verified = false}) async {
    opened.add(file);
    this.verified.add(verified);
  }
}

const _play = ValueKey('hero-play');

/// Home at [size] over [overrides], with the app's own fonts (the test font is a row of
/// squares: nothing measured with it says anything about the real layout).
Future<ProviderContainer> _home(
  WidgetTester t,
  List<Override> overrides, {
  Size size = kDesktop,
  double pixelRatio = 1,
  bool matinee = false,
}) async {
  await loadAppFonts();
  t.view.physicalSize = size * pixelRatio;
  t.view.devicePixelRatio = pixelRatio;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: roomFor(const LobbyScreen(), matinee: matinee),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  return ProviderScope.containerOf(t.element(find.byType(LobbyScreen)));
}

/// Drops the room, and with it the Lobby's minute tick.
Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 2));
}

void _drop(Directory dir) {
  try {
    dir.deleteSync(recursive: true);
  } on FileSystemException {
    // Still open somewhere, or already gone: the system clears its temp folder itself.
  }
}

/// The newest film is a finished episode with more of its season to come.
List<LobbyCard> _finishedEpisode(List<LibraryItem> items) {
  final now = DateTime(2026, 10, 17, 21);
  LobbyCard card(int id, String start, {bool finished = false, double fraction = 0, int ago = 0}) {
    final item = items.firstWhere((i) => i.name.startsWith(start));
    return LobbyCard(
      id: id,
      locator: item.locator,
      displayName: item.name,
      title: start.startsWith('Severance') ? 'Severance' : null,
      durationMs: item.durationMs,
      resumeFraction: fraction,
      finished: finished,
      lastPlayedAt: now.subtract(Duration(days: ago)),
    );
  }

  return [
    card(3, 'Severance.S02E03', finished: true),
    card(1, 'The.Third.Man', fraction: 0.42, ago: 1),
    card(6, 'Severance.S02E02', finished: true, ago: 2),
  ];
}

void main() {
  for (final (name, size) in const [
    ('360 x 740', Size(360, 740)),
    ('412 x 915', Size(412, 915)),
    ('640 x 360', Size(640, 360)),
    ('915 x 412', Size(915, 412)),
    ('1280 x 800', Size(1280, 800)),
  ]) {
    for (final matinee in const [false, true]) {
      testWidgets('Resume is on the first screen at $name${matinee ? ' by day' : ''}', (t) async {
        await _home(
          t,
          screenOverrides(library: sampleLibrary()),
          size: size,
          matinee: matinee,
        );
        expect(find.text('Resume 43:40'), findsOneWidget);
        final button = t.getRect(find.byKey(_play));
        expect(button.bottom, lessThanOrEqualTo(size.height));
        expect(button.top, greaterThanOrEqualTo(0));
        expect(button.right, lessThanOrEqualTo(size.width));
        // The picture is there, and it is a picture's shape.
        final picture = t.getRect(find.byKey(heroPictureKey));
        expect(picture.width, greaterThan(size.width * 0.4));
        expect(picture.top, lessThan(size.height * 0.5));
        await _close(t);
      });
    }
  }

  testWidgets('the hero says the episode above the title, the cards beside it', (t) async {
    final cards = sampleLibrary();
    // Severance first: it is the film played last.
    await _home(t, screenOverrides(library: [cards[2], cards[0], cards[4]]));
    expect(find.text('S02E03 · CONTINUE WATCHING'), findsOneWidget);
    // The large title stays short: the show's name alone.
    expect(t.widget<Text>(find.byKey(const ValueKey('hero-title'))).data, 'SEVERANCE');
    await _close(t);

    await _home(t, screenOverrides(library: cards));
    expect(find.text('CONTINUE WATCHING'), findsWidgets); // the label and the heading
    expect(find.text('Severance S02E03'), findsOneWidget); // its card
    await _close(t);
  });

  testWidgets('a finished episode makes way for the next one, and a tap opens that', (t) async {
    final items = sampleDeviceLibrary(android: true);
    final session = _Session();
    await _home(t, [
      ...screenOverrides(
        library: _finishedEpisode(items),
        deviceLibrary: DeviceLibrary(source: LibrarySource.mediaStore, items: items, scanned: true),
      ),
      sessionProvider.overrideWith(() => session),
    ], size: kPhone);

    expect(find.text('S02E04 · NEXT EPISODE'), findsOneWidget);
    expect(find.text('You finished S02E03'), findsOneWidget);
    expect(find.text('Play S02E04'), findsOneWidget);
    expect(find.text('Play again'), findsNothing);

    await t.tap(find.byKey(_play));
    await t.pump();
    final next = items.firstWhere((i) => i.name.startsWith('Severance.S02E04'));
    expect(session.opened.map((f) => f.locator), [next.locator]);
    await _close(t);
  });

  testWidgets('a film with nothing after it keeps Play again', (t) async {
    final cards = sampleLibrary();
    await _home(t, screenOverrides(library: [cards[1], cards[0]]));
    expect(find.text('Play again'), findsOneWidget);
    expect(find.text('WATCHED'), findsWidgets);
    await _close(t);
  });

  testWidgets('the main picture is decoded for its drawn width, and never past 1920', (t) async {
    int decodeWidth() {
      final image = t.widget<Image>(
        find.descendant(of: find.byKey(heroPictureKey), matching: find.byType(Image)),
      );
      return (image.image as ResizeImage).width!;
    }

    // 1280 x 800 at 1x: the picture is 1024 px wide, decoded at the 1280 step.
    final thumbs = fakeThumbnails();
    addTearDown(() => _drop(thumbs));
    await _home(t, screenOverrides(library: sampleLibrary(), thumbnails: thumbs));
    var drawn = t.getRect(find.byKey(heroPictureKey)).width;
    expect(decodeWidth(), thumbnailDecodeWidth(drawn, max: kHeroDecodeWidth));
    expect(decodeWidth(), lessThanOrEqualTo(math.min(1920, 1280)));
    await _close(t);

    // A phone at 3x: 412 px drawn, 1236 physical.
    final phone = fakeThumbnails();
    addTearDown(() => _drop(phone));
    await _home(
      t,
      screenOverrides(library: sampleLibrary(), thumbnails: phone),
      size: kPhone,
      pixelRatio: 3,
    );
    drawn = t.getRect(find.byKey(heroPictureKey)).width;
    expect(drawn, 412);
    expect(decodeWidth(), 1280);
    await _close(t);

    // The same window at 2x would want 2048: it stops at 1920.
    final big = fakeThumbnails();
    addTearDown(() => _drop(big));
    await _home(t, screenOverrides(library: sampleLibrary(), thumbnails: big), pixelRatio: 2);
    expect(decodeWidth(), 1920);
    await _close(t);
  });

  testWidgets("a card's tap starts the flight from where its picture is", (t) async {
    final thumbs = fakeThumbnails();
    addTearDown(() => _drop(thumbs));
    final session = _Session();
    final c = await _home(t, [
      ...screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
      sessionProvider.overrideWith(() => session),
    ]);
    expect(c.read(openFlightProvider), isNull);

    final card = t.getRect(find.byKey(const ValueKey('row-3')));
    await t.tapAt(card.topLeft + const Offset(40, 40));
    await t.pump();

    final flight = c.read(openFlightProvider);
    expect(flight, isNotNull);
    // The picture is the card's full width, 16:9, at its top.
    expect(flight!.from.left, moreOrLessEquals(card.left, epsilon: 0.5));
    expect(flight.from.top, moreOrLessEquals(card.top, epsilon: 0.5));
    expect(flight.from.width, moreOrLessEquals(280, epsilon: 0.5));
    expect(flight.from.height, moreOrLessEquals(280 * 9 / 16, epsilon: 0.5));
    expect(flight.frame.path, thumbnailPath(thumbs, 3));
    expect(flight.aspect, moreOrLessEquals(16 / 9, epsilon: 0.001));
    await _close(t);
  });

  testWidgets('the hero starts the flight from its own picture', (t) async {
    final thumbs = fakeThumbnails();
    addTearDown(() => _drop(thumbs));
    final c = await _home(t, [
      ...screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
      sessionProvider.overrideWith(_Session.new),
    ]);
    final picture = t.getRect(find.byKey(heroPictureKey));
    await t.tap(find.byKey(_play));
    await t.pump();
    final flight = c.read(openFlightProvider);
    expect(flight, isNotNull);
    expect(flight!.from, picture);
    expect(flight.frame.path, thumbnailPath(thumbs, 1));
    await _close(t);
  });

  testWidgets('a card with no picture starts no flight', (t) async {
    final c = await _home(t, [
      ...screenOverrides(library: sampleLibrary()),
      sessionProvider.overrideWith(_Session.new),
    ]);
    await t.tap(find.byKey(_play));
    await t.pump();
    expect(c.read(openFlightProvider), isNull);
    await _close(t);
  });

  testWidgets('both rows of Home use one card width', (t) async {
    await _home(t, screenOverrides(library: sampleLibrary()));
    final inRow = t.getSize(find.byKey(const ValueKey('row-3'))).width;
    final recent = t.getSize(find.byKey(const ValueKey('recent-2'), skipOffstage: false)).width;
    expect(inRow, 280);
    expect(recent, inRow);
    await _close(t);
  });

  testWidgets('on desktop Enter starts the hero, and Ctrl+F goes to the Library search', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final items = sampleDeviceLibrary(android: true);
      final session = _Session();
      final c = await _home(t, [
        ...screenOverrides(
          library: _finishedEpisode(items),
          deviceLibrary: DeviceLibrary(
            source: LibrarySource.mediaStore,
            items: items,
            scanned: true,
          ),
        ),
        sessionProvider.overrideWith(() => session),
      ]);

      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(session.opened, hasLength(1));

      expect(c.read(searchFocusRequestProvider), isFalse);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(c.read(lobbyViewProvider).value?.tab, LobbyTab.library);
      // Asked for; the Library takes the request when its search field is on screen.
      expect(c.read(searchFocusRequestProvider), isTrue);
      await _close(t);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a phone not yet asked for its videos leads with Show my videos', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final c = await _home(
        t,
        screenOverrides(
          deviceLibrary: const DeviceLibrary(
            source: LibrarySource.mediaStore,
            access: VideoAccess.denied,
          ),
        ),
        size: kPhone,
      );
      expect(find.text('Show my videos'), findsOneWidget);
      expect(find.text('Open a video'), findsOneWidget);
      expect(find.text('Open link'), findsOneWidget);
      expect(find.text('Browse the videos on this device'), findsNothing);

      await t.tap(find.byKey(const ValueKey('show-my-videos')));
      await t.pump();
      expect(c.read(lobbyViewProvider).value?.tab, LobbyTab.library);
      await _close(t);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('once asked, the empty Home is as it was', (t) async {
    await _home(
      t,
      screenOverrides(
        deviceLibrary: const DeviceLibrary(
          source: LibrarySource.mediaStore,
          access: VideoAccess.denied,
          asked: true,
        ),
      ),
      size: kPhone,
    );
    expect(find.text('Show my videos'), findsNothing);
    expect(find.text('Browse the videos on this device'), findsOneWidget);
    await _close(t);
  });
}
