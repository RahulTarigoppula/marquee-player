// The Library tab's manners (lib/ui/lobby/library_view.dart, library_cards.dart): it keeps its
// place while a film plays, Esc steps out of the search, then the filter, then the folder, a
// row's frame is decoded no wider than it is drawn, a tap starts the opening flight from the
// card's own picture, a hidden folder comes back with Undo, and Ctrl+F on Home is answered.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/app.dart';
import 'package:marquee/platform/files.dart' show OpenedFile;
import 'package:marquee/state/library.dart';
import 'package:marquee/state/notice.dart';
import 'package:marquee/state/open_flight.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/state/thumbnails.dart';
import 'package:marquee/ui/lobby/library_cards.dart';
import 'package:marquee/ui/lobby/library_view.dart';
import 'package:marquee/ui/lobby/lobby_screen.dart';

import '../screens/harness.dart';
import '../screens/library_fakes.dart';
import 'shell_fakes.dart';

/// The switcher following the room, as the app shell has it.
class _Rooms extends ConsumerWidget {
  const _Rooms();

  @override
  Widget build(BuildContext context, WidgetRef ref) => RoomSwitcher(room: ref.watch(roomProvider));
}

/// A session that only writes down what it was asked to open.
class _OpenedOnly extends SessionNotifier {
  final opened = <OpenedFile>[];

  @override
  FilmSession? build() => null;

  @override
  Future<void> open(OpenedFile file, {bool verified = false}) async => opened.add(file);
}

/// The Lobby over the sample library, on the Library tab unless [tab] says otherwise.
Future<ProviderContainer> _open(
  WidgetTester t, {
  bool android = true,
  Size size = kPhone,
  double pixelRatio = 1,
  bool allVideos = false,
  LobbyTab tab = LobbyTab.library,
  bool frames = false,
  List<String> hidden = const [],
}) async {
  t.view.physicalSize = size * pixelRatio;
  t.view.devicePixelRatio = pixelRatio;
  addTearDown(t.view.reset);
  final items = sampleDeviceLibrary(android: android);
  Directory? thumbs;
  if (frames) {
    final dir = thumbs = fakeThumbnails();
    fakeLibraryThumbnails(dir, items);
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // Already gone: the system clears its temp folder itself.
      }
    });
  }
  await t.pumpWidget(
    ProviderScope(
      overrides: screenOverrides(
        library: sampleLibraryHistory(android: android),
        thumbnails: thumbs,
        deviceLibrary: DeviceLibrary(
          source: android ? LibrarySource.mediaStore : LibrarySource.folders,
          items: items,
          scanned: true,
        ),
        lobbyView: LobbyView(tab: tab, allVideos: allVideos),
        extra: [
          sessionProvider.overrideWith(_OpenedOnly.new),
          firstPictureProvider.overrideWith(StandInFirstPicture.new),
          hiddenFoldersProvider.overrideWith(() => FakeHiddenFolders(hidden)),
        ],
      ),
      child: roomFor(const _Rooms()),
    ),
  );
  await _settle(t);
  return ProviderScope.containerOf(t.element(find.byType(_Rooms)));
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 100));
  await t.pump(const Duration(milliseconds: 400));
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 3));
}

String _locator(String nameStart) =>
    sampleDeviceLibrary(android: true).firstWhere((i) => i.name.startsWith(nameStart)).locator;

/// The Library's own scroll position (the search field has a small one of its own).
ScrollPosition _scroll(WidgetTester t) => t
    .state<ScrollableState>(
      find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first,
    )
    .position;

/// Where each video row that is built stands on screen, by locator.
Map<String, double> _rows(WidgetTester t) => {
  for (final i in sampleDeviceLibrary(android: true))
    if (find.byKey(ValueKey('lib-${i.locator}')).evaluate().isNotEmpty)
      i.locator: t.getTopLeft(find.byKey(ValueKey('lib-${i.locator}'))).dy,
};

void main() {
  testWidgets('the Library is where it was left after a film', (t) async {
    final c = await _open(t, allVideos: true);
    await t.drag(find.byType(CustomScrollView), const Offset(0, -320));
    await _settle(t);
    final offset = _scroll(t).pixels;
    expect(offset, greaterThan(100));
    final before = _rows(t);
    expect(before, isNotEmpty);

    // A film opens: the Lobby leaves the tree, as it does for as long as the film plays.
    c.read(roomProvider.notifier).go(Room.auditorium);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byType(LobbyScreen), findsNothing);

    // And closes: the Lobby is built again from nothing.
    c.read(roomProvider.notifier).go(Room.lobby);
    await _settle(t);
    expect(find.byType(LobbyScreen), findsOneWidget);
    expect(_scroll(t).pixels, offset);
    expect(_rows(t), before);
    await _close(t);
  });

  testWidgets('a folder opens at its top, and its list is found again on the way back', (t) async {
    // A short window, so that four folders are more than a screenful.
    final c = await _open(t, size: const Size(412, 560));
    await t.drag(find.byType(CustomScrollView), const Offset(0, -140));
    await _settle(t);
    final offset = _scroll(t).pixels;
    expect(offset, greaterThan(40));

    await t.tap(find.byKey(const ValueKey('folder-Movies/Severance')));
    await _settle(t);
    expect(c.read(libraryBrowseProvider).folder, 'Movies/Severance');
    expect(_scroll(t).pixels, 0);
    await t.drag(find.byType(CustomScrollView), const Offset(0, -120));
    await _settle(t);
    expect(_scroll(t).pixels, greaterThan(40));

    c.read(libraryBrowseProvider.notifier).back();
    await _settle(t);
    expect(c.read(libraryBrowseProvider).folder, isNull);
    expect(_scroll(t).pixels, offset);

    // Opened again, the folder still starts at its top.
    await t.tap(find.byKey(const ValueKey('folder-Movies/Severance')));
    await _settle(t);
    expect(_scroll(t).pixels, 0);
    await _close(t);
  });

  testWidgets('Esc leaves the search, then the filter, then the folder', (t) async {
    final c = await _open(t, android: false, size: kDesktop);
    final browse = c.read(libraryBrowseProvider.notifier)
      ..openFolder(r'D:\Shows\Severance')
      ..setFilter(LibraryFilter.unwatched)
      ..setQuery('sever');
    await _settle(t);
    expect(c.read(lobbyCanGoBackProvider), isTrue);
    expect(
      t.widget<TextField>(find.byKey(const ValueKey('library-search'))).controller!.text,
      'sever',
    );
    // Episodes 1 and 2 are watched: four of the six are left.
    expect(find.text('4 of 6 · not watched yet · Name'), findsOneWidget);

    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(t);
    var now = c.read(libraryBrowseProvider);
    expect(now.query, '');
    expect(now.filter, LibraryFilter.unwatched);
    expect(now.folder, r'D:\Shows\Severance');
    expect(t.widget<TextField>(find.byKey(const ValueKey('library-search'))).controller!.text, '');

    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(t);
    now = c.read(libraryBrowseProvider);
    expect(now.filter, LibraryFilter.all);
    expect(now.folder, r'D:\Shows\Severance');
    expect(find.text('6 videos · Name'), findsOneWidget);

    // Android's Back takes the same steps (the app shell calls the same `back`).
    expect(browse.back(), isTrue);
    await _settle(t);
    expect(c.read(libraryBrowseProvider).folder, isNull);
    expect(c.read(lobbyCanGoBackProvider), isFalse);
    expect(browse.back(), isFalse);
    await _close(t);
  });

  testWidgets("a row's frame is decoded no wider than the row draws it", (t) async {
    const ratio = 3.0;
    await _open(t, allVideos: true, pixelRatio: ratio, frames: true);
    final step = thumbnailDecodeWidth(kLibraryRowThumb.width * ratio);
    expect(step, 400, reason: '128 px at 3x is 384, and the next step up is 400');
    // Both rows are on the first screen. No `ensureVisible` here: it scrolls its row to the
    // very top, and a lazy list then lets go of the rows above it.
    for (final name in ['Chungking', 'Paprika']) {
      final row = find.byKey(ValueKey('lib-${_locator(name)}'));
      expect(row, findsOneWidget);
      final images = t.widgetList<Image>(find.descendant(of: row, matching: find.byType(Image)));
      expect(images, isNotEmpty, reason: '$name has a frame');
      for (final image in images) {
        expect(image.image, isA<ResizeImage>());
        expect((image.image as ResizeImage).width, step);
      }
    }
    await _close(t);
  });

  testWidgets("a tap starts the flight from the card's own picture", (t) async {
    final c = await _open(t, allVideos: true, frames: true);
    final item = sampleDeviceLibrary(android: true).firstWhere((i) => i.name.startsWith('Paprika'));
    final row = find.byKey(ValueKey('lib-${item.locator}'));
    await t.ensureVisible(row);
    await t.pump();
    final picture = find.descendant(
      of: row,
      matching: find.byWidgetPredicate((w) => w is SizedBox && w.key is GlobalKey),
    );
    expect(t.getSize(picture), kLibraryRowThumb);
    final from = t.getRect(picture);

    await t.tap(row);
    await t.pump();
    final flight = c.read(openFlightProvider);
    expect(flight, isNotNull);
    expect(flight!.from, from);
    expect(flight.frame.path, endsWith('${thumbKey(item)}.jpg'));
    expect(flight.aspect, closeTo(3840 / 2160, 0.0001));
    final opened = (c.read(sessionProvider.notifier) as _OpenedOnly).opened;
    expect(opened.single.locator, item.locator);
    await _close(t);
  });

  testWidgets('a video with no frame opens without a flight', (t) async {
    final c = await _open(t, allVideos: true, frames: true);
    final row = find.byKey(ValueKey('lib-${_locator('screen recording')}'));
    await t.ensureVisible(row);
    await t.pump();
    await t.tap(row);
    await t.pump();
    expect(c.read(openFlightProvider), isNull);
    expect((c.read(sessionProvider.notifier) as _OpenedOnly).opened, hasLength(1));
    await _close(t);
  });

  testWidgets('"Hide this folder", then Undo', (t) async {
    final c = await _open(t);
    final folder = find.byKey(const ValueKey('folder-Movies/Severance'));
    expect(folder, findsOneWidget);
    expect(find.textContaining('6 videos · 2 watched'), findsOneWidget);

    await t.longPress(folder);
    await _settle(t);
    expect(find.text('Play from the first not watched'), findsOneWidget);
    expect(find.text('Mark all as watched'), findsOneWidget);
    await t.tap(find.text('Hide this folder'));
    await _settle(t);
    expect(folder, findsNothing);
    expect(c.read(hiddenFolderPathsProvider), ['Movies/Severance']);

    final notice = c.read(noticeProvider);
    expect(notice?.text, 'Severance is hidden. Settings › Library brings it back.');
    expect(notice?.actionLabel, 'Undo');
    notice!.onAction!();
    await _settle(t);
    expect(folder, findsOneWidget);
    expect(c.read(hiddenFolderPathsProvider), isEmpty);
    await _close(t);
  });

  testWidgets('with every folder hidden the Library points to Settings', (t) async {
    await _open(t, hidden: const ['Movies', 'Movies/Severance', 'DCIM/Camera', 'Download']);
    expect(find.text('All 4 folders with videos are hidden.'), findsOneWidget);
    expect(find.byKey(const ValueKey('library-hidden-settings')), findsOneWidget);
    expect(find.byKey(const ValueKey('library-search')), findsNothing);
    await _close(t);
  });

  testWidgets('the video menu offers "Mark as watched" only where it is not', (t) async {
    await _open(t, allVideos: true);
    Future<void> menuOf(String name) async {
      // The list is lazy: a row far down does not exist until the page has scrolled to it.
      final more = find.byKey(ValueKey('lib-more-${_locator(name)}'));
      await scrollTo(t, more);
      await t.pump();
      await t.tap(more);
      await _settle(t);
    }

    await menuOf('Paprika');
    expect(find.text('Mark as watched'), findsOneWidget);
    expect(find.text('Mark as not watched'), findsNothing);
    await t.tapAt(const Offset(4, 4));
    await _settle(t);

    await menuOf('Spirited.Away');
    expect(find.text('Mark as watched'), findsNothing);
    expect(find.text('Mark as not watched'), findsOneWidget);
    await t.tapAt(const Offset(4, 4));
    await _settle(t);
    await _close(t);
  });

  testWidgets('"Sort and show" filters the list and lights its mark', (t) async {
    final c = await _open(t, allVideos: true);
    expect(find.text('14 videos'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('library-sort')));
    await _settle(t);
    expect(find.text('SORT BY'), findsOneWidget);
    expect(find.text('SHOW'), findsOneWidget);
    await t.tap(find.text('Started'));
    await _settle(t);
    expect(c.read(libraryBrowseProvider).filter, LibraryFilter.started);
    // The Third Man, Chungking Express and the third episode are part-way.
    expect(find.text('3 of 14 · started'), findsOneWidget);
    expect(find.byKey(ValueKey('lib-${_locator('The.Third.Man')}')), findsOneWidget);
    expect(find.byKey(ValueKey('lib-${_locator('Paprika')}')), findsNothing);
    await _close(t);
  });

  testWidgets('a request for the search field is answered once the Library is there', (t) async {
    final c = await _open(t, tab: LobbyTab.home);
    expect(find.byKey(const ValueKey('library-search')), findsNothing);

    // What Ctrl+F on Home does: the Library tab, and the request.
    c.read(librarySearchFocusProvider.notifier).bump();
    c.read(lobbyViewProvider.notifier).setTab(LobbyTab.library);
    await _settle(t);
    expect(find.byKey(const ValueKey('library-search')), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'library search');

    // And again while the tab is already in front.
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
    c.read(librarySearchFocusProvider.notifier).bump();
    await _settle(t);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'library search');
    await _close(t);
  });
}
