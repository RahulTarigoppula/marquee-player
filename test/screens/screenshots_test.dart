// Screenshots of every room, for review and for the README. Tagged `screenshot`: normal CI
// excludes them; screenshots.yml renders them with --update-goldens and publishes the PNGs to
// the `screenshots` branch. Add a case here for every new screen or state worth looking at.
@Tags(['screenshot'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/engine/models/media.dart';
import 'package:marquee/engine/models/settings.dart';
import 'package:marquee/state/library.dart';
import 'package:marquee/ui/lobby/lobby_screen.dart';
import 'package:marquee/ui/ticket_office/ticket_office_screen.dart';

import 'harness.dart';

/// The smallest phone the layouts promise to fit, and the same phone on its side.
const _smallPhone = Size(360, 740);
const _smallLandscape = Size(640, 360);

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

/// Home with the reader's text size turned up (the system's "font size" setting).
class _Scaled extends StatelessWidget {
  final double scale;
  const _Scaled(this.scale);

  @override
  Widget build(BuildContext context) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: const LobbyScreen(),
  );
}

/// A history whose newest film is a finished episode with more of its season to come (the
/// hero offers the next one), with two films part-way and, in another folder, a finished clip
/// that has one after it (a NEXT card in Continue watching).
List<LobbyCard> _finishedEpisodeHistory(List<LibraryItem> items) {
  final now = DateTime(2026, 10, 17, 21);
  LobbyCard card(
    int id,
    String start,
    String? title, {
    int? year,
    double fraction = 0,
    bool finished = false,
    int daysAgo = 0,
  }) {
    final item = items.firstWhere((i) => i.name.startsWith(start));
    return LobbyCard(
      id: id,
      locator: item.locator,
      displayName: item.name,
      title: title,
      year: year,
      container: 'matroska,webm',
      durationMs: item.durationMs,
      resumeFraction: fraction,
      finished: finished,
      subtitleLanguage: title == null ? null : 'en',
      lastPlayedAt: now.subtract(Duration(days: daysAgo)),
    );
  }

  return [
    card(3, 'Severance.S02E03', 'Severance', finished: true),
    card(1, 'The.Third.Man', 'The Third Man', year: 1949, fraction: 0.42, daysAgo: 1),
    card(6, 'Severance.S02E02', 'Severance', finished: true, daysAgo: 2),
    card(7, 'Severance.S02E01', 'Severance', finished: true, daysAgo: 3),
    card(8, 'birthday cake', null, finished: true, daysAgo: 4),
    card(5, 'Chungking', 'Chungking Express', year: 1994, fraction: 0.12, daysAgo: 12),
  ];
}

/// Home over the sample device library with [_finishedEpisodeHistory].
Future<void> _nextEpisode(
  WidgetTester t,
  String name, {
  required bool android,
  Size size = kDesktop,
  Future<void> Function(WidgetTester t)? act,
}) async {
  final items = sampleDeviceLibrary(android: android);
  final thumbs = fakeThumbnails();
  fakeLibraryThumbnails(thumbs, items);
  await shoot(
    t,
    name,
    const LobbyScreen(),
    size: size,
    platform: android ? TargetPlatform.android : TargetPlatform.windows,
    thumbnails: thumbs,
    overrides: screenOverrides(
      library: _finishedEpisodeHistory(items),
      thumbnails: thumbs,
      deviceLibrary: DeviceLibrary(
        source: android ? LibrarySource.mediaStore : LibrarySource.folders,
        items: items,
        scanned: true,
      ),
    ),
    act: (t) async {
      await _settle(t);
      await act?.call(t);
    },
  );
}

void main() {
  // ── Lobby ──

  testWidgets('lobby, empty, night, desktop', (t) async {
    await shoot(
      t,
      'lobby_empty_desktop',
      const LobbyScreen(),
      platform: TargetPlatform.windows,
      overrides: screenOverrides(),
    );
  });

  testWidgets('lobby, empty, phone', (t) async {
    await shoot(
      t,
      'lobby_empty_phone',
      const LobbyScreen(),
      size: kPhone,
      overrides: screenOverrides(),
    );
  });

  testWidgets('lobby, empty, drag over, desktop', (t) async {
    await shoot(
      t,
      'lobby_empty_dragover_desktop',
      const LobbyScreen(dragOver: true),
      platform: TargetPlatform.windows,
      overrides: screenOverrides(),
    );
  });

  testWidgets('lobby, library, night, desktop', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_library_desktop',
      const LobbyScreen(),
      platform: TargetPlatform.windows,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
    );
  });

  testWidgets('lobby, library, scrolled to the grid, desktop', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_library_grid_desktop',
      const LobbyScreen(),
      platform: TargetPlatform.windows,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
      // Recently played holds only what is neither the hero nor in Continue watching: a row
      // of cards as wide as the row above.
      act: (t) async {
        await scrollTo(t, find.byKey(const ValueKey('recent-4')));
        await t.pump(const Duration(milliseconds: 300));
      },
    );
  });

  testWidgets('lobby, library, no frames yet (title cards), desktop', (t) async {
    await shoot(
      t,
      'lobby_library_titlecards_desktop',
      const LobbyScreen(),
      platform: TargetPlatform.windows,
      overrides: screenOverrides(library: sampleLibrary()),
    );
  });

  // ── Home's main picture ──
  // The same Home at every size it promises (the picture leads, Resume is on the first
  // screen): lobby_library_desktop / _phone / _small_phone / _phone_landscape /
  // _small_landscape, and by day lobby_matinee_desktop / _phone / _phone_landscape.

  testWidgets('lobby, main picture with no frame yet (title card), phone', (t) async {
    await shoot(
      t,
      'lobby_hero_no_frame_phone',
      const LobbyScreen(),
      size: kPhone,
      overrides: screenOverrides(library: sampleLibrary()),
    );
  });

  testWidgets('lobby, main picture with no frame yet (title card), phone landscape', (t) async {
    await shoot(
      t,
      'lobby_hero_no_frame_phone_landscape',
      const LobbyScreen(),
      size: kPhoneLandscape,
      overrides: screenOverrides(library: sampleLibrary()),
    );
  });

  testWidgets('lobby, matinee, 640 x 360 landscape', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_matinee_small_landscape',
      const LobbyScreen(),
      size: _smallLandscape,
      at: kDay,
      matinee: true,
      thumbnails: thumbs,
      overrides: screenOverrides(
        library: sampleLibrary(),
        settings: const Settings(lobbyTheme: LobbyTheme.matinee),
        thumbnails: thumbs,
      ),
    );
  });

  testWidgets('lobby, the next episode leads, phone', (t) async {
    await _nextEpisode(t, 'lobby_next_episode_phone', android: true, size: kPhone);
  });

  testWidgets('lobby, the next episode leads, desktop', (t) async {
    await _nextEpisode(t, 'lobby_next_episode_desktop', android: false);
  });

  testWidgets('lobby, the next episode leads, phone landscape', (t) async {
    await _nextEpisode(
      t,
      'lobby_next_episode_phone_landscape',
      android: true,
      size: kPhoneLandscape,
    );
  });

  testWidgets('lobby, Continue watching with a NEXT card, desktop', (t) async {
    await _nextEpisode(
      t,
      'lobby_continue_next_card_desktop',
      android: false,
      act: (t) async {
        await scrollTo(t, find.byKey(const ValueKey('rail-recent')));
        await t.pump(const Duration(milliseconds: 300));
      },
    );
  });

  testWidgets('lobby, Continue watching with a NEXT card, phone', (t) async {
    await _nextEpisode(
      t,
      'lobby_continue_next_card_phone',
      android: true,
      size: kPhone,
      act: (t) async {
        await scrollTo(t, find.byKey(const ValueKey('rail-continue')));
        await t.pump(const Duration(milliseconds: 300));
        // The NEXT card is the third of the row: bring it in from the right.
        await t.drag(find.byKey(const ValueKey('rail-continue')), const Offset(-420, 0));
        await t.pump(const Duration(milliseconds: 300));
      },
    );
  });

  testWidgets('lobby, empty on a phone that has not been asked for its videos', (t) async {
    await shoot(
      t,
      'lobby_empty_android_phone',
      const LobbyScreen(),
      size: kPhone,
      platform: TargetPlatform.android,
      overrides: screenOverrides(
        deviceLibrary: const DeviceLibrary(
          source: LibrarySource.mediaStore,
          access: VideoAccess.denied,
        ),
      ),
    );
  });

  // Large text: nothing under a card is cut, and Resume is still easy to reach.

  testWidgets('lobby, library, phone, text at 130 %', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_library_phone_text130',
      const _Scaled(1.3),
      size: kPhone,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
    );
  });

  testWidgets('lobby, the cards, phone, text at 200 %', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_library_phone_text200',
      const _Scaled(2),
      size: kPhone,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
      act: (t) async {
        await scrollTo(t, find.byKey(const ValueKey('recent-4')));
        await t.pump(const Duration(milliseconds: 300));
      },
    );
  });

  testWidgets('lobby, library, phone', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_library_phone',
      const LobbyScreen(),
      size: kPhone,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
    );
  });

  testWidgets('lobby, library, phone scrolled', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_library_phone_scrolled',
      const LobbyScreen(),
      size: kPhone,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
      act: (t) async {
        await scrollTo(t, find.byKey(const ValueKey('recent-4')));
        await t.pump(const Duration(milliseconds: 300));
      },
    );
  });

  testWidgets('lobby, library, phone landscape', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_library_phone_landscape',
      const LobbyScreen(),
      size: kPhoneLandscape,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
    );
  });

  testWidgets('lobby, empty, phone landscape', (t) async {
    await shoot(
      t,
      'lobby_empty_phone_landscape',
      const LobbyScreen(),
      size: kPhoneLandscape,
      overrides: screenOverrides(),
    );
  });

  // On a phone held sideways the button that starts something must be on the first screen:
  // these fail the review if "Open a video" or Resume is cut by the bottom edge.

  testWidgets('lobby, empty, 640 x 360 landscape', (t) async {
    await shoot(
      t,
      'lobby_empty_small_landscape',
      const LobbyScreen(),
      size: _smallLandscape,
      overrides: screenOverrides(),
    );
  });

  testWidgets('lobby, library, 640 x 360 landscape', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_library_small_landscape',
      const LobbyScreen(),
      size: _smallLandscape,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
    );
  });

  testWidgets('lobby, library, 360 px phone', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_library_small_phone',
      const LobbyScreen(),
      size: _smallPhone,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
    );
  });

  testWidgets('lobby, library, 360 px phone scrolled to the tags', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_library_small_phone_scrolled',
      const LobbyScreen(),
      size: _smallPhone,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
      act: (t) async {
        await scrollTo(t, find.byKey(const ValueKey('recent-4')));
        await t.pump(const Duration(milliseconds: 300));
      },
    );
  });

  testWidgets('lobby, one film only: no empty headings, credits at the foot, phone', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_one_film_phone',
      const LobbyScreen(),
      size: kPhone,
      thumbnails: thumbs,
      overrides: screenOverrides(library: [sampleLibrary().first], thumbnails: thumbs),
    );
  });

  testWidgets("lobby, the phone bar's Open menu", (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_open_menu_phone',
      const LobbyScreen(),
      size: kPhone,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('open-menu')));
        await _settle(t);
      },
    );
  });

  testWidgets('lobby, matinee, desktop', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_matinee_desktop',
      const LobbyScreen(),
      at: kDay,
      matinee: true,
      platform: TargetPlatform.windows,
      thumbnails: thumbs,
      overrides: screenOverrides(
        library: sampleLibrary(),
        settings: const Settings(lobbyTheme: LobbyTheme.matinee),
        thumbnails: thumbs,
      ),
    );
  });

  testWidgets('lobby, matinee, phone', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_matinee_phone',
      const LobbyScreen(),
      size: kPhone,
      at: kDay,
      matinee: true,
      thumbnails: thumbs,
      overrides: screenOverrides(
        library: sampleLibrary(),
        settings: const Settings(lobbyTheme: LobbyTheme.matinee),
        thumbnails: thumbs,
      ),
    );
  });

  testWidgets('lobby, matinee, phone landscape', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_matinee_phone_landscape',
      const LobbyScreen(),
      size: kPhoneLandscape,
      at: kDay,
      matinee: true,
      thumbnails: thumbs,
      overrides: screenOverrides(
        library: sampleLibrary(),
        settings: const Settings(lobbyTheme: LobbyTheme.matinee),
        thumbnails: thumbs,
      ),
    );
  });

  testWidgets('lobby, card menu open, desktop', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_card_menu_desktop',
      const LobbyScreen(),
      platform: TargetPlatform.windows,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
      act: (t) async {
        final more = find.byKey(const ValueKey('card-more-3')).last;
        await t.ensureVisible(more);
        await t.pump(const Duration(milliseconds: 300));
        await t.tap(more);
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
      },
    );
  });

  testWidgets('lobby, card menu open, phone', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_card_menu_phone',
      const LobbyScreen(),
      size: kPhone,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
      act: (t) async {
        final card = find.byKey(const ValueKey('row-3'));
        await t.ensureVisible(card);
        await t.pump(const Duration(milliseconds: 300));
        await t.longPress(card);
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
      },
    );
  });

  testWidgets('lobby, card details from Home, phone', (t) async {
    final thumbs = fakeThumbnails();
    await shoot(
      t,
      'lobby_card_details_phone',
      const LobbyScreen(),
      size: kPhone,
      thumbnails: thumbs,
      overrides: screenOverrides(library: sampleLibrary(), thumbnails: thumbs),
      act: (t) async {
        final card = find.byKey(const ValueKey('row-5'));
        await t.ensureVisible(card);
        await t.pump(const Duration(milliseconds: 300));
        await t.longPress(card);
        await _settle(t);
        await t.tap(find.text('Details'));
        await _settle(t);
      },
    );
  });

  testWidgets('lobby, open link dialog with an invalid link, desktop', (t) async {
    await shoot(
      t,
      'lobby_open_url_desktop',
      const LobbyScreen(),
      platform: TargetPlatform.windows,
      overrides: screenOverrides(library: sampleLibrary()),
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('open-url')));
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
        await t.enterText(find.byType(TextField), 'my film.mkv');
        await t.tap(find.byKey(const ValueKey('url-play')));
        await t.pump();
        await t.pump(const Duration(milliseconds: 200));
      },
    );
  });

  testWidgets('lobby, open link dialog, phone', (t) async {
    await shoot(
      t,
      'lobby_open_url_phone',
      const LobbyScreen(),
      size: kPhone,
      overrides: screenOverrides(),
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('open-url')));
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
      },
    );
  });

  // ── Settings (Ticket office) ──

  testWidgets('settings, section list, phone', (t) async {
    await shoot(
      t,
      'settings_index_phone',
      const TicketOfficeScreen(),
      size: kPhone,
      overrides: screenOverrides(),
    );
  });

  for (final section in SettingsSection.values) {
    testWidgets('settings, ${section.name}, desktop', (t) async {
      await shoot(
        t,
        'settings_${section.name}_desktop',
        TicketOfficeScreen(initialSection: section),
        overrides: screenOverrides(
          settings: const Settings(languages: ['en', 'hi'], subdlEnabled: true),
        ),
      );
    });

    testWidgets('settings, ${section.name}, phone', (t) async {
      await shoot(
        t,
        'settings_${section.name}_phone',
        TicketOfficeScreen(initialSection: section),
        size: kPhone,
        overrides: screenOverrides(
          settings: const Settings(languages: ['en', 'hi'], subdlEnabled: true),
        ),
      );
    });
  }

  testWidgets('settings, subtitles, matinee, desktop', (t) async {
    await shoot(
      t,
      'settings_subtitles_matinee_desktop',
      const TicketOfficeScreen(initialSection: SettingsSection.subtitles),
      at: kDay,
      matinee: true,
      overrides: screenOverrides(
        settings: const Settings(
          lobbyTheme: LobbyTheme.matinee,
          subtitleLook: SubtitleLook.box,
          subtitleScale: 1.4,
        ),
      ),
    );
  });
}
