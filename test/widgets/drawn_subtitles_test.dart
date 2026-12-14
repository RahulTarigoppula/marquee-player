// The subtitles Flutter draws on Android (system_subtitles.dart): what the engine's cue says
// is what is drawn (italic and bold runs, a line for the top of the picture), the outline is
// a stroke and not a glow, the line is placed on the picture and steps clear of the controls,
// and it stays in the picture's room while the subtitle panel is open.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/engine/models/models.dart';
import 'package:marquee/engine/sub_text.dart';
import 'package:marquee/player/engine.dart' show PlaybackState;
import 'package:marquee/ui/auditorium/controls/system_subtitles.dart';
import 'package:marquee/ui/booth/picture_inset.dart';

import '../screens/harness.dart';
import '../screens/player_fakes.dart';

const _room = Size(640, 360);

/// What mpv hands over for `<i>glamour</i>` in a SubRip file.
final _subrip = parseSubTextAss(r'before the war, with its {\i1}glamour{\i0}');

const _withTop = SubtitleCue([
  SubtitleLine([SubtitleRun('VIENNA, 1949')], top: true),
  SubtitleLine([SubtitleRun('I never knew the old Vienna.')]),
]);

/// Every span drawn for [text], the nested ones included.
List<TextSpan> _spans(WidgetTester t) {
  final out = <TextSpan>[];
  for (final rich in t.widgetList<RichText>(find.byType(RichText))) {
    rich.text.visitChildren((span) {
      if (span is TextSpan) out.add(span);
      return true;
    });
  }
  return out;
}

/// The widget the player mounts, over nothing, in a room of [_room].
Future<(FakePlayerEngine, ProviderContainer)> _mount(
  WidgetTester t, {
  required SubtitleCue cue,
  Settings settings = const Settings(),
  bool lifted = false,
  PlaybackState playback = const PlaybackState(width: 1920, height: 1080),
}) async {
  t.view.physicalSize = _room;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final engine = FakePlayerEngine(playback: playback, cue: cue);
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: roomFor(SystemFontSubtitles(engine: engine, settings: settings, lifted: lifted)),
    ),
  );
  await t.pump(const Duration(milliseconds: 300));
  return (engine, container);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 1));
}

/// The fill (the upper of the two paintings of an outlined line).
Finder _words(String part) => find.textContaining(part, findRichText: true).last;

void main() {
  test('a cue becomes one paragraph: a break between lines, a span for a styled run', () {
    final span = SubtitleCueView.spanOf(kFakeCue.lines);
    expect(span.toPlainText(), 'I never knew the old Vienna\nbefore the war, with its glamour');
    final styled = [
      for (final s in span.children!.cast<TextSpan>())
        if (s.style != null) s,
    ];
    expect(styled.single.text, 'glamour');
    expect(styled.single.style!.fontStyle, FontStyle.italic);
    expect(styled.single.style!.fontWeight, isNull);
  });

  test('the text is sized on a 16:9 picture in the room, and never too small to read', () {
    expect(subtitleSizeFor(const Size(640, 360), 1), closeTo(360 * 0.052, 0.001));
    // A wide phone: the height counts, not the width.
    expect(subtitleSizeFor(const Size(915, 412), 1), closeTo(412 * 0.052, 0.001));
    // A phone held upright: the picture is a narrow band.
    expect(subtitleSizeFor(const Size(412, 915), 1), kSubtitleMinSize);
    expect(subtitleSizeFor(const Size(412, 915), 1.4), kSubtitleMinSize * 1.4);
    expect(subtitleSizeFor(const Size(3840, 2160), 1), 56);
    expect(subtitleSizeFor(const Size(300, 150), 1, minSize: 0), closeTo(150 * 0.052, 0.001));
  });

  test('where a film sits in a room', () {
    final upright = pictureRectIn(const Size(412, 915), 16 / 9);
    expect(upright.left, 0);
    expect(upright.width, 412);
    expect(upright.height, closeTo(231.75, 0.001));
    expect(upright.top, closeTo(341.625, 0.001));
    final narrow = pictureRectIn(const Size(640, 360), 4 / 3);
    expect(narrow.width, closeTo(480, 0.001));
    expect(narrow.left, closeTo(80, 0.001));
    expect(narrow.height, closeTo(360, 0.001));
    expect(pictureRectIn(const Size(640, 360), null), const Rect.fromLTWH(0, 0, 640, 360));
  });

  testWidgets('a subrip cue with an italic run is drawn with an italic span', (t) async {
    await _mount(t, cue: _subrip);
    final italic = [
      for (final s in _spans(t))
        if (s.style?.fontStyle == FontStyle.italic) s,
    ];
    expect(italic, isNotEmpty);
    expect(italic.every((s) => s.text == 'glamour'), isTrue);
    // The words around it are not.
    final upright = [
      for (final s in _spans(t))
        if (s.text == 'before the war, with its ') s,
    ];
    expect(upright, isNotEmpty);
    expect(upright.every((s) => s.style?.fontStyle == null), isTrue);
    await _close(t);
  });

  testWidgets('a bold run is drawn in the bold face', (t) async {
    await _mount(
      t,
      cue: const SubtitleCue([
        SubtitleLine([SubtitleRun('He '), SubtitleRun('meant', bold: true), SubtitleRun(' it.')]),
      ]),
    );
    final bold = [
      for (final s in _spans(t))
        if (s.text == 'meant') s,
    ];
    expect(bold, isNotEmpty);
    expect(bold.every((s) => s.style?.fontWeight == FontWeight.w700), isTrue);
    await _close(t);
  });

  testWidgets('the outline is the text painted twice: a black stroke, then the fill', (t) async {
    await _mount(t, cue: _subrip);
    final texts = t.widgetList<Text>(find.byType(Text)).toList();
    expect(texts, hasLength(2));
    final size = subtitleSizeFor(_room, 1);
    final stroke = texts.first.style!;
    expect(stroke.foreground!.style, PaintingStyle.stroke);
    expect(stroke.foreground!.strokeWidth, closeTo(size * 0.12, 0.001));
    expect(stroke.foreground!.color, const Color(0xFF000000));
    expect(stroke.fontSize, size);
    final fill = texts.last.style!;
    expect(fill.foreground, isNull);
    expect(fill.color, const Color(0xFFFFFFFF));
    expect(fill.fontSize, size);
    // No glow.
    expect(stroke.shadows, isNull);
    expect(fill.shadows, isNull);
    // The two lie exactly on each other.
    final boxes = find.byType(RichText);
    expect(t.getRect(boxes.first), t.getRect(boxes.last));
    await _close(t);
  });

  testWidgets('the dark box look is one painting on a box', (t) async {
    await _mount(
      t,
      cue: _subrip,
      settings: const Settings(subtitleLook: SubtitleLook.box),
    );
    expect(find.byType(Text), findsOneWidget);
    expect(t.widget<Text>(find.byType(Text)).style!.foreground, isNull);
    final box = t.widget<DecoratedBox>(
      find.ancestor(of: find.byType(Text), matching: find.byType(DecoratedBox)).first,
    );
    expect((box.decoration as BoxDecoration).color, const Color(0xC0000000));
    await _close(t);
  });

  testWidgets('a line for the top is at the top of the picture, the rest where Settings say', (
    t,
  ) async {
    await _mount(t, cue: _withTop);
    final sign = t.getRect(_words('VIENNA'));
    final speech = t.getRect(_words('old Vienna'));
    expect(sign.top, closeTo(360 * 0.06, 0.5));
    expect(speech.bottom, closeTo(360 - 360 * 0.05, 0.5));
    expect(sign.center.dx, closeTo(320, 0.5));
    expect(speech.center.dx, closeTo(320, 0.5));
    await _close(t);
  });

  testWidgets('"Higher" and "Top" move the line; a line for the top stays first', (t) async {
    await _mount(
      t,
      cue: _withTop,
      settings: const Settings(subtitlePlacement: SubtitlePlacement.lowerThird),
    );
    expect(t.getRect(_words('old Vienna')).bottom, closeTo(360 - 360 * 0.2, 0.5));
    await _close(t);

    await _mount(
      t,
      cue: _withTop,
      settings: const Settings(subtitlePlacement: SubtitlePlacement.top),
    );
    // One block at the top: the sign's line, then the speech.
    final block = t.widget<Text>(find.byType(Text).last).textSpan!.toPlainText();
    expect(block, 'VIENNA, 1949\nI never knew the old Vienna.');
    expect(t.getRect(find.byType(RichText).last).top, closeTo(360 * 0.06, 0.5));
    await _close(t);
  });

  testWidgets('on a phone held upright the line is in the film, not at the foot of the screen', (
    t,
  ) async {
    t.view.physicalSize = const Size(412, 915);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: roomFor(
          SystemFontSubtitles(
            engine: FakePlayerEngine(
              playback: const PlaybackState(width: 1920, height: 1080),
              cue: _withTop,
            ),
            settings: const Settings(),
          ),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    final film = pictureRectIn(const Size(412, 915), 16 / 9);
    final speech = t.getRect(_words('old Vienna'));
    final sign = t.getRect(_words('VIENNA'));
    expect(speech.bottom, closeTo(film.bottom - film.height * 0.05, 0.5));
    expect(sign.top, closeTo(film.top + film.height * 0.06, 0.5));
    await _close(t);
  });

  testWidgets('with the controls showing, the line steps clear of both bars', (t) async {
    await _mount(t, cue: _withTop, lifted: true);
    expect(t.getRect(_words('old Vienna')).bottom, lessThanOrEqualTo(360 - 120.0));
    expect(t.getRect(_words('VIENNA')).top, greaterThanOrEqualTo(64.0));
    await _close(t);
  });

  testWidgets('the next cue replaces the line; between lines nothing is drawn', (t) async {
    final (engine, _) = await _mount(t, cue: _subrip);
    expect(find.textContaining('glamour', findRichText: true), findsWidgets);

    engine.show(SubtitleCue.empty);
    await t.pump();
    await t.pump();
    expect(find.byType(RichText), findsNothing);

    engine.show(_withTop);
    await t.pump();
    await t.pump();
    expect(find.textContaining('glamour', findRichText: true), findsNothing);
    expect(find.textContaining('old Vienna', findRichText: true), findsWidgets);
    await _close(t);
  });

  testWidgets('while the subtitle panel has the right of the room, the line keeps to the left', (
    t,
  ) async {
    final (_, container) = await _mount(t, cue: _withTop);
    expect(t.getRect(_words('old Vienna')).center.dx, closeTo(320, 0.5));

    container.read(pictureInsetProvider.notifier).setPanel(const EdgeInsets.only(right: 320));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    final speech = t.getRect(_words('old Vienna'));
    expect(speech.center.dx, closeTo(160, 0.5));
    expect(speech.right, lessThanOrEqualTo(320.0));

    container.read(pictureInsetProvider.notifier).setPanel(EdgeInsets.zero);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(t.getRect(_words('old Vienna')).center.dx, closeTo(320, 0.5));
    await _close(t);
  });

  testWidgets('laid out in the picture\'s room already, it takes nothing twice', (t) async {
    t.view.physicalSize = _room;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(pictureInsetProvider.notifier).setPanel(const EdgeInsets.only(right: 320));
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: roomFor(
          Padding(
            padding: const EdgeInsets.only(right: 320),
            child: SystemFontSubtitles(
              engine: FakePlayerEngine(
                playback: const PlaybackState(width: 1920, height: 1080),
                cue: _withTop,
              ),
              settings: const Settings(),
            ),
          ),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    expect(t.getRect(_words('old Vienna')).center.dx, closeTo(160, 0.5));
    await _close(t);
  });
}
