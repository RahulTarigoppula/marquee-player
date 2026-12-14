// Screenshots of the app shell: the Windows title bar in each of its states, and the opening
// flight (the tapped card's picture on its way to becoming the film). Tagged `screenshot`
// (see screenshots_test.dart).
//
// The title bar is only built on Windows, and the harness renders on Linux: here the bar is
// built directly, above Home, as the shell places it. The flight needs motion, which the
// harness's room switches off: these rooms bring their own house lights.
@Tags(['screenshot'])
library;

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show timeDilation;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/app.dart';
import 'package:marquee/platform/window.dart';
import 'package:marquee/state/open_flight.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/state/thumbnails.dart';
import 'package:marquee/theme/house.dart';
import 'package:marquee/theme/tokens.dart';
import 'package:marquee/ui/lobby/lobby_screen.dart';

import '../widgets/shell_fakes.dart';
import 'harness.dart';

/// The title bar above a room, as the shell stacks them.
Widget _window(WindowBar bar, Widget room) => Column(
  children: [
    bar,
    Expanded(child: room),
  ],
);

/// A strip of the window's top edge, large enough to read the glyphs: the bar, and a little
/// of the room under it.
const _closeUp = Size(480, 120);

Widget _strip(WindowBar bar) => _window(bar, const SizedBox.expand());

Future<void> _hover(WidgetTester t, String button) async {
  final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(8, 100));
  addTearDown(mouse.removePointer);
  await mouse.moveTo(t.getCenter(find.byTooltip(button)));
}

/// The switcher following the room, with the flight above it: the shell's own stack.
class _Shell extends ConsumerWidget {
  const _Shell();

  @override
  Widget build(BuildContext context, WidgetRef ref) => House(
    palette: Tokens.auditorium,
    matinee: false,
    house: const AlwaysStoppedAnimation(1),
    reducedMotion: false,
    child: Stack(
      fit: StackFit.expand,
      children: [
        RoomSwitcher(room: ref.watch(roomProvider)),
        const FlightLayer(),
      ],
    ),
  );
}

List<Override> _noFilm(Directory thumbs) => screenOverrides(
  library: sampleLibrary(),
  thumbnails: thumbs,
  extra: [
    // The player's room is empty (black), as it is until libmpv has a picture.
    sessionProvider.overrideWith(StandInSession.new),
    firstPictureProvider.overrideWith(StandInFirstPicture.new),
  ],
);

/// Taps "a card": the first card-sized picture Home is showing flies, from where it is.
void _fly(WidgetTester t, Directory thumbs) {
  var from = const Rect.fromLTWH(48, 440, 304, 171);
  var frame = File(thumbnailPath(thumbs, 1));
  for (final element in find.byType(Image).evaluate()) {
    final provider = (element.widget as Image).image;
    final file = switch (provider) {
      ResizeImage(imageProvider: FileImage(:final file)) => file,
      FileImage(:final file) => file,
      _ => null,
    };
    final box = element.renderObject;
    if (file == null || box is! RenderBox || !box.hasSize || box.size.width > 480) continue;
    from = box.localToGlobal(Offset.zero) & box.size;
    frame = file;
    break;
  }
  final c = ProviderScope.containerOf(t.element(find.byType(_Shell)));
  c.read(openFlightProvider.notifier).start(from: from, frame: frame, aspect: 16 / 9);
  c.read(roomProvider.notifier).go(Room.auditorium);
}

void main() {
  // ── The Windows title bar ──

  testWidgets('title bar above Home, desktop', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'window_bar_home_desktop',
      _window(const WindowBar(maximized: false), const LobbyScreen()),
      platform: TargetPlatform.windows,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
    );
  });

  testWidgets('title bar above Home by day, desktop', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'window_bar_home_matinee_desktop',
      _window(const WindowBar(maximized: false), const LobbyScreen()),
      platform: TargetPlatform.windows,
      at: kDay,
      matinee: true,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
    );
  });

  testWidgets('title bar, at rest, close-up', (t) async {
    await shoot(
      t,
      'window_bar_rest',
      _strip(const WindowBar(maximized: false)),
      size: _closeUp,
      platform: TargetPlatform.windows,
    );
  });

  testWidgets('title bar, pointer on Close, close-up', (t) async {
    await shoot(
      t,
      'window_bar_hover_close',
      _strip(const WindowBar(maximized: false)),
      size: _closeUp,
      platform: TargetPlatform.windows,
      act: (t) => _hover(t, 'Close'),
    );
  });

  testWidgets('title bar, pointer on Minimise, close-up', (t) async {
    await shoot(
      t,
      'window_bar_hover_minimise',
      _strip(const WindowBar(maximized: false)),
      size: _closeUp,
      platform: TargetPlatform.windows,
      act: (t) => _hover(t, 'Minimise'),
    );
  });

  testWidgets('title bar, maximised, close-up', (t) async {
    await shoot(
      t,
      'window_bar_maximised',
      _strip(const WindowBar(maximized: true)),
      size: _closeUp,
      platform: TargetPlatform.windows,
    );
  });

  testWidgets('title bar, in the player: the video is named, close-up', (t) async {
    await shoot(
      t,
      'window_bar_film_title',
      _strip(const WindowBar(title: 'The Third Man', maximized: false)),
      size: _closeUp,
      platform: TargetPlatform.windows,
    );
  });

  testWidgets('title bar, by day, close-up', (t) async {
    await shoot(
      t,
      'window_bar_rest_matinee',
      _strip(const WindowBar(maximized: false)),
      size: _closeUp,
      platform: TargetPlatform.windows,
      matinee: true,
    );
  });

  // ── The opening flight ──

  testWidgets('opening flight, mid-way, desktop', (t) async {
    final thumbs = fakeThumbnails();
    try {
      await shoot(
        t,
        'open_flight_midway_desktop',
        const _Shell(),
        platform: TargetPlatform.windows,
        thumbnails: thumbs,
        overrides: _noFilm(thumbs),
        act: (t) async {
          // Ten times slower from here on: the 600 ms the harness then waits are the first
          // 60 ms after the tap. Home is nearly gone, the picture is about half-way.
          timeDilation = 10;
          _fly(t, thumbs);
        },
      );
    } finally {
      timeDilation = 1;
    }
  });

  testWidgets('opening flight, landed and waiting for the film, desktop', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'open_flight_still_desktop',
      const _Shell(),
      platform: TargetPlatform.windows,
      thumbnails: thumbs,
      overrides: _noFilm(thumbs),
      act: (t) async => _fly(t, thumbs),
    );
  });

  testWidgets('opening flight, mid-way, phone', (t) async {
    final thumbs = fakeThumbnails();
    try {
      await shoot(
        t,
        'open_flight_midway_phone',
        const _Shell(),
        size: kPhone,
        thumbnails: thumbs,
        overrides: _noFilm(thumbs),
        act: (t) async {
          timeDilation = 10;
          _fly(t, thumbs);
        },
      );
    } finally {
      timeDilation = 1;
    }
  });
}
