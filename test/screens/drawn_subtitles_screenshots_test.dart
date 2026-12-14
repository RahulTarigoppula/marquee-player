// Screenshots of the subtitles Flutter draws on Android (system_subtitles.dart): plain,
// italic and bold, two lines, a line that asked for the top, the outline and the dark box,
// and the line stepping clear of the controls. Each is rendered twice: at one device pixel
// per logical pixel, and at three, which is what a phone has and where a true outline (and
// not a soft glow) shows. Tagged `screenshot` (see screenshots_test.dart).
@Tags(['screenshot'])
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/engine/models/models.dart';
import 'package:marquee/engine/sub_text.dart';
import 'package:marquee/ui/auditorium/controls/system_subtitles.dart';

import 'harness.dart';
import 'player_fakes.dart';

/// A small phone held sideways.
const _room = Size(640, 360);

const _plain = SubtitleCue([
  SubtitleLine([SubtitleRun('Where are you going at this hour?')]),
]);

const _styled = SubtitleCue([
  SubtitleLine([
    SubtitleRun('He said '),
    SubtitleRun('never', italic: true),
    SubtitleRun(', and he '),
    SubtitleRun('meant', bold: true),
    SubtitleRun(' it.'),
  ]),
]);

/// A sign at the top of the picture while someone speaks at the bottom.
const _withTop = SubtitleCue([
  SubtitleLine([SubtitleRun('VIENNA, 1949')], top: true),
  SubtitleLine([SubtitleRun('I never knew the old Vienna.')]),
]);

/// (file name, the line, how Settings draw it, the controls are showing, the film behind).
const _cases = <(String, SubtitleCue, Settings, bool, FilmScene)>[
  ('plain', _plain, Settings(), false, FilmScene.office),
  ('plain_dark', _plain, Settings(), false, FilmScene.nightStreet),
  ('italic_bold', _styled, Settings(), false, FilmScene.valley),
  ('two_lines', kFakeCue, Settings(), false, FilmScene.beach),
  ('top', _withTop, Settings(), false, FilmScene.cityDay),
  ('box', kFakeCue, Settings(subtitleLook: SubtitleLook.box), false, FilmScene.office),
  (
    'yellow_large',
    _styled,
    Settings(subtitleTint: SubtitleTint.yellow, subtitleScale: 1.4),
    false,
    FilmScene.seaDusk,
  ),
  (
    'higher',
    _plain,
    Settings(subtitlePlacement: SubtitlePlacement.lowerThird),
    false,
    FilmScene.forest,
  ),
  (
    'placed_top',
    _withTop,
    Settings(subtitlePlacement: SubtitlePlacement.top),
    false,
    FilmScene.neon,
  ),
  ('lifted', kFakeCue, Settings(), true, FilmScene.lamplit),
];

Widget _frame(Widget picture, SubtitleCue cue, Settings settings, {required bool lifted}) => Stack(
  fit: StackFit.expand,
  children: [
    picture,
    SubtitleCueView.of(settings, cue: cue, lifted: lifted, filmAspect: 16 / 9),
  ],
);

/// As `shoot`, on a screen with [ratio] device pixels to the logical pixel, and the picture
/// taken at that density (a golden of a finder is always one pixel per logical pixel).
Future<void> _shootDense(WidgetTester t, String name, Widget child, {double ratio = 3}) async {
  await loadAppFonts();
  t.view.physicalSize = _room * ratio;
  t.view.devicePixelRatio = ratio;
  addTearDown(t.view.reset);
  const shot = ValueKey('dense-shot');
  await t.pumpWidget(
    ProviderScope(
      overrides: screenOverrides(),
      child: RepaintBoundary(key: shot, child: roomFor(child)),
    ),
  );
  await settleShot(t);
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(shot));
  final image = await t.runAsync(() => boundary.toImage(pixelRatio: ratio));
  addTearDown(image!.dispose);
  await expectLater(image, matchesGoldenFile('goldens/$name.png'));
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  for (final (name, cue, settings, lifted, scene) in _cases) {
    testWidgets('drawn subtitles, $name', (t) async {
      final picture = await fakeFilmPicture(t, scene: scene);
      await shoot(
        t,
        'subtitles_drawn_${name}_phone',
        _frame(picture, cue, settings, lifted: lifted),
        size: _room,
        platform: TargetPlatform.android,
        overrides: screenOverrides(),
      );
    });

    testWidgets('drawn subtitles, $name, three device pixels to one', (t) async {
      final picture = await fakeFilmPicture(t, scene: scene, width: 1920, height: 1080);
      await _shootDense(
        t,
        'subtitles_drawn_${name}_phone_3x',
        _frame(picture, cue, settings, lifted: lifted),
      );
    });
  }

  // Android's picture-in-picture window: the line as the player draws it there (the small
  // room's floor and margin), on a picture a quarter of the phone's width.
  testWidgets('drawn subtitles, the picture-in-picture window', (t) async {
    final picture = await fakeFilmPicture(t, scene: FilmScene.office);
    await shoot(
      t,
      'subtitles_drawn_two_lines_pip',
      Stack(
        fit: StackFit.expand,
        children: [
          picture,
          SubtitleCueView.of(
            const Settings(),
            cue: kFakeCue,
            filmAspect: 16 / 9,
            minSize: kSubtitleSmallRoomMinSize,
            sideMargin: kSubtitleSmallRoomSideMargin,
          ),
        ],
      ),
      size: const Size(240, 135),
      platform: TargetPlatform.android,
      overrides: screenOverrides(),
    );
  });

  // A phone held upright: the line is in the film, not at the foot of the screen.
  testWidgets('drawn subtitles, a phone held upright', (t) async {
    final picture = await fakeFilmPicture(t, scene: FilmScene.valley);
    await shoot(
      t,
      'subtitles_drawn_two_lines_phone_portrait',
      Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0xFF000000)),
          Center(
            child: AspectRatio(aspectRatio: 16 / 9, child: picture),
          ),
          SubtitleCueView.of(const Settings(), cue: kFakeCue, filmAspect: 16 / 9),
        ],
      ),
      size: kPhone,
      platform: TargetPlatform.android,
      overrides: screenOverrides(),
    );
  });
}
