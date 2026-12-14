// Screenshots of the player's menus as menu_panel.dart builds them from an open video (not
// rows written out by hand): the Subtitles menu with what a search found one tap away, More
// with its way to Settings, and Picture with the hardware decoding switch. Tagged
// `screenshot` (see screenshots_test.dart).
//
// No Player (libmpv is not loaded in a test): the session is a fixed value and the film
// behind the menu is a drawn frame.
@Tags(['screenshot'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/engine/models/models.dart';
import 'package:marquee/player/engine.dart' show PlaybackState;
import 'package:marquee/state/session.dart';
import 'package:marquee/ui/auditorium/controls/controls_bar.dart';
import 'package:marquee/ui/auditorium/controls/widgets.dart';
import 'package:marquee/ui/auditorium/menu_panel.dart';
import 'package:media_kit/media_kit.dart' show SubtitleTrack;

import 'harness.dart';
import 'player_fakes.dart';

/// A small phone held sideways: the size the "above the fold" promise is made for.
const _smallPhoneLandscape = Size(640, 360);

/// Matched by the file's name only: the viewer picks.
final _byName = [
  foundSubtitle('201', 'en', downloads: 48210),
  foundSubtitle('202', 'en', downloads: 9120, hearingImpaired: true),
  foundSubtitle('203', 'hi', downloads: 312),
  foundSubtitle('204', 'en', provider: SubtitleProvider.subdl),
];

/// Nothing attached, nothing in the file: the search found subtitles by name.
final _found = ThreadingState(phase: LeaderPhase.done, phaseStartedAt: kNight, candidates: _byName);

const _subtitlePath = r'D:\Films\The.Third.Man.1949.1080p.BluRay.x264.en.srt';

/// The crowded case: a subtitle made for this file is on, the file brought two of its own,
/// and the search has others.
final _crowded = ThreadingState(
  phase: LeaderPhase.done,
  phaseStartedAt: kNight,
  attached: const ExternalSubtitle(
    path: _subtitlePath,
    language: 'en',
    provider: SubtitleProvider.openSubtitles,
    syncedByHash: true,
  ),
  candidates: [foundSubtitle('101', 'en', downloads: 12431, exact: true), ..._byName],
  picked: foundSubtitle('101', 'en', downloads: 12431, exact: true),
);

const _crowdedPlayback = PlaybackState(
  position: Duration(minutes: 45, seconds: 35),
  duration: Duration(minutes: 104),
  playing: true,
  subtitleTracks: [SubtitleTrack('1', null, 'eng'), SubtitleTrack('2', 'Forced', 'fre')],
  subtitleId: '4',
);

List<Override> _open(FilmSession film, {Settings settings = const Settings()}) => screenOverrides(
  settings: settings,
  extra: [
    sessionProvider.overrideWith(() => RecordingSession(film)),
    playbackProvider.overrideWith((ref) => Stream.value(film.engine.snapshot)),
  ],
);

/// [menu] where the player puts it (the same [MenuSlot]), over [picture].
Widget _menuOver(
  Widget picture,
  AuditoriumMenu menu, {
  required bool desktop,
  bool canGoBack = false,
}) => Stack(
  fit: StackFit.expand,
  children: [
    picture,
    MenuSlot(
      desktop: desktop,
      builder: (maxHeight, sheet) => MenuPanel(
        menu: menu,
        canGoBack: canGoBack,
        desktop: desktop,
        maxHeight: maxHeight,
        fill: sheet,
        onBack: () {},
        onClose: () {},
        onOpen: (_) {},
        onPickSubtitle: () {},
        onBooth: () {},
        onCueSheet: () {},
        onDetails: () {},
        onSync: () {},
        onGestures: desktop ? null : () {},
        onRotate: desktop ? null : () {},
      ),
    ),
  ],
);

/// Scrolls the open menu until the row that says [label] is in it. (A list only builds the
/// rows near what it shows, so a row far down is not there to be asked for at first.)
Future<void> _scrollTo(WidgetTester t, String label) => t.dragUntilVisible(
  find.text(label),
  find.byType(ListView),
  const Offset(0, -80),
  maxIteration: 20,
);

/// (file suffix, size, platform, desktop).
const _rooms = [
  ('phone', _smallPhoneLandscape, TargetPlatform.android, false),
  ('phone_landscape', kPhoneLandscape, TargetPlatform.android, false),
  ('phone_portrait', kPhone, TargetPlatform.android, false),
  ('desktop', kDesktop, TargetPlatform.windows, true),
];

void main() {
  for (final (room, size, platform, desktop) in _rooms) {
    testWidgets('subtitles menu, found online, $room', (t) async {
      final picture = await fakeFilmPicture(t, scene: FilmScene.nightStreet);
      await shoot(
        t,
        'auditorium_menu_subtitles_found_$room',
        _menuOver(picture, AuditoriumMenu.subtitles, desktop: desktop),
        size: size,
        platform: platform,
        overrides: _open(fakeFilm(threading: _found)),
      );
    });

    testWidgets('more menu, the way to Settings, $room', (t) async {
      final picture = await fakeFilmPicture(t, scene: FilmScene.valley);
      await shoot(
        t,
        'auditorium_menu_more_settings_$room',
        _menuOver(picture, AuditoriumMenu.more, desktop: desktop),
        size: size,
        platform: platform,
        overrides: _open(fakeFilm()),
        act: (t) => _scrollTo(t, 'Settings'),
      );
    });

    testWidgets('picture menu, hardware decoding, $room', (t) async {
      final picture = await fakeFilmPicture(t, scene: FilmScene.office);
      await shoot(
        t,
        'auditorium_menu_picture_hwdec_$room',
        _menuOver(picture, AuditoriumMenu.picture, desktop: desktop, canGoBack: true),
        size: size,
        platform: platform,
        overrides: _open(fakeFilm()),
        act: (t) => _scrollTo(t, 'Hardware decoding'),
      );
    });
  }

  testWidgets('subtitles menu, found online under a full list of tracks, phone', (t) async {
    final picture = await fakeFilmPicture(t, scene: FilmScene.lamplit);
    await shoot(
      t,
      'auditorium_menu_subtitles_found_tracks_phone',
      _menuOver(picture, AuditoriumMenu.subtitles, desktop: false),
      size: _smallPhoneLandscape,
      platform: TargetPlatform.android,
      overrides: _open(
        fakeFilm(
          threading: _crowded,
          playback: _crowdedPlayback,
          external: const {_subtitlePath: '4'},
          delayMs: 150,
        ),
      ),
    );
  });

  testWidgets('picture menu, hardware decoding switched off, phone landscape', (t) async {
    final picture = await fakeFilmPicture(t, scene: FilmScene.canyon);
    await shoot(
      t,
      'auditorium_menu_picture_hwdec_off_phone_landscape',
      _menuOver(picture, AuditoriumMenu.picture, desktop: false, canGoBack: true),
      size: kPhoneLandscape,
      platform: TargetPlatform.android,
      overrides: _open(fakeFilm(), settings: const Settings(hwdec: 'no')),
      act: (t) => _scrollTo(t, 'Hardware decoding'),
    );
  });
}
