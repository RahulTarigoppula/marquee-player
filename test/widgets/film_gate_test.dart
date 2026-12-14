// The seek bar. Its look is checked in pixels (the played part is the accent colour itself, not
// a blend of it; the head sits exactly on the position, at the ends too), and its gestures in
// seconds: a tap, a drag, the snap to a chapter and the fine seek all land where they did
// before the bar was redrawn.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/theme/house.dart';
import 'package:marquee/theme/tokens.dart';
import 'package:marquee/ui/components/film_gate.dart';

const _shot = ValueKey('shot');

/// The bar is 400 × 40 with 40 px of black around it, so the picture is 480 × 120 and the
/// bar's own left edge is at x = 40, its centre line at y = 60.
const double _pad = 40, _width = 400, _height = 40;
const double _centreY = _pad + _height / 2;

Widget _room({
  double position = 0,
  double buffered = 0,
  List<double> detents = const [],
  ValueChanged<double>? onSeek,
  ValueChanged<double>? onScrub,
  VoidCallback? onScrubEnd,
  ValueChanged<double>? onPreview,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  home: House(
    palette: Tokens.auditorium,
    matinee: false,
    house: const AlwaysStoppedAnimation(0),
    reducedMotion: true, // the bar opens and closes at once: no frame is caught half-way
    child: Scaffold(
      backgroundColor: Tokens.pictureBg,
      body: Center(
        child: RepaintBoundary(
          key: _shot,
          child: ColoredBox(
            color: Tokens.pictureBg,
            child: Padding(
              padding: const EdgeInsets.all(_pad),
              child: SizedBox(
                width: _width,
                child: FilmGate(
                  position: position,
                  duration: 100,
                  buffered: buffered,
                  detents: detents,
                  height: _height,
                  restHeight: 6,
                  onSeek: onSeek ?? (_) {},
                  onScrub: onScrub,
                  onScrubEnd: onScrubEnd,
                  onPreview: onPreview,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

/// The picture of the padded bar, as straight RGBA bytes, one logical pixel per pixel.
class _Picture {
  final ByteData bytes;
  final int width, height;
  const _Picture(this.bytes, this.width, this.height);

  (int, int, int) at(int x, int y) {
    final i = (y * width + x) * 4;
    return (bytes.getUint8(i), bytes.getUint8(i + 1), bytes.getUint8(i + 2));
  }

  bool isAccent(int x, int y) => at(x, y) == _accent;
}

final (int, int, int) _accent = _rgb(Tokens.accent);

(int, int, int) _rgb(Color c) => ((c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round());

/// What [c] at [alpha] over the black picture comes out as.
(int, int, int) _over(Color c, double alpha) =>
    ((c.r * 255 * alpha).round(), (c.g * 255 * alpha).round(), (c.b * 255 * alpha).round());

bool _near((int, int, int) a, (int, int, int) b, [int by = 2]) =>
    (a.$1 - b.$1).abs() <= by && (a.$2 - b.$2).abs() <= by && (a.$3 - b.$3).abs() <= by;

Future<_Picture> _photograph(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_shot));
  final picture = await t.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    final shot = _Picture(bytes!, image.width, image.height);
    image.dispose();
    return shot;
  });
  return picture!;
}

/// Where the head's disc is, from its own pixels: on a row above the line (so the played part
/// is not counted), the middle of the run of accent-coloured pixels.
double? _headCentre(_Picture p) {
  final y = (_centreY - 5).round();
  int? first, last;
  for (var x = 0; x < p.width; x++) {
    if (!p.isAccent(x, y)) continue;
    first ??= x;
    last = x;
  }
  return first == null ? null : (first + last! + 1) / 2;
}

void main() {
  testWidgets('the played part is exactly the accent colour', (t) async {
    await t.pumpWidget(_room(position: 50, buffered: 75));
    final p = await _photograph(t);
    expect((p.width, p.height), (480, 120));

    // The line is 6 px tall on the centre line: rows 57 to 62. Played runs from x = 40 to
    // 240; sampled clear of its rounded end and of the head's glow.
    for (var y = 58; y <= 61; y++) {
      for (var x = 48; x <= 215; x++) {
        expect(p.at(x, y), _accent, reason: 'played at ($x, $y)');
      }
    }
    // Its first and last rows are its edge: the accent still, give or take the renderer's
    // rounding of an edge.
    for (final y in [57, 62]) {
      expect(_near(p.at(130, y), _accent), isTrue, reason: 'edge row $y is ${p.at(130, y)}');
    }
    // Buffered (to x = 340) and still to come are two strengths of ink, lighter then darker,
    // and neither is the accent.
    final buffered = p.at(300, 60), toCome = p.at(400, 60);
    expect(_near(buffered, _over(Tokens.ink, 0.38)), isTrue, reason: 'buffered is $buffered');
    expect(_near(toCome, _over(Tokens.ink, 0.22)), isTrue, reason: 'to come is $toCome');
    // Nothing is drawn around the line at rest: no box, no border, no sprocket holes.
    expect(p.at(140, 45), (0, 0, 0));
    expect(p.at(140, 75), (0, 0, 0));
    expect(p.at(400, 52), (0, 0, 0));
  });

  for (final (percent, x) in const [(0, 40.0), (50, 240.0), (100, 440.0)]) {
    testWidgets('the head is centred on the position at $percent %', (t) async {
      await t.pumpWidget(_room(position: percent.toDouble()));
      final p = await _photograph(t);
      final centre = _headCentre(p);
      expect(centre, isNotNull, reason: 'no head found');
      expect(centre, closeTo(x, 1));
      // 14 px across, so at the ends half of it hangs over: it is not pushed back inside.
      expect(p.isAccent(x.round() - 5, _centreY.round()), isTrue);
      expect(p.isAccent(x.round() + 4, _centreY.round()), isTrue);
      expect(p.isAccent(x.round() - 9, _centreY.round() - 5), isFalse);
      expect(p.isAccent(x.round() + 9, _centreY.round() - 5), isFalse);
    });
  }

  testWidgets('a chapter is a gap cut out of the line, played or not', (t) async {
    await t.pumpWidget(_room(position: 50, detents: const [0, 25, 75]));
    final p = await _photograph(t);
    // 25 s is x = 140 and 75 s is x = 340: two pixels of the picture show through at each.
    for (final x in [139, 140, 339, 340]) {
      expect(p.at(x, 60), (0, 0, 0), reason: 'gap at $x');
    }
    expect(p.at(137, 60), _accent);
    expect(p.at(142, 60), _accent);
  });

  testWidgets('opens into the strip under a pointer and closes when it leaves', (t) async {
    await t.pumpWidget(_room(position: 50));
    final origin = t.getTopLeft(find.byType(FilmGate));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    await mouse.moveTo(origin + const Offset(300, 20));
    await t.pump();
    var p = await _photograph(t);
    // The strip's base now fills the bar's whole height, and the line is 12 px tall (rows 54
    // to 65) with the base showing above and below it.
    final base = _over(Tokens.bgElevated, 0.92);
    expect(_near(p.at(60, 42), base), isTrue, reason: 'base is ${p.at(60, 42)}');
    expect(_near(p.at(100, 51), base), isTrue, reason: 'margin is ${p.at(100, 51)}');
    expect(p.at(100, 55), _accent);
    expect(p.at(100, 64), _accent);
    // The time under the pointer is shown above it.
    expect(find.text('00:01:15'), findsOneWidget);

    await mouse.moveTo(Offset.zero);
    await t.pump();
    p = await _photograph(t);
    expect(p.at(60, 42), (0, 0, 0));
    expect(p.at(100, 55), (0, 0, 0));
    expect(p.at(100, 60), _accent);
    expect(find.text('00:01:15'), findsNothing);
  });

  testWidgets('a tap seeks to the second under the finger', (t) async {
    final seeks = <double>[];
    await t.pumpWidget(_room(onSeek: seeks.add));
    final origin = t.getTopLeft(find.byType(FilmGate));
    await t.tapAt(origin + const Offset(100, 20));
    await t.pump();
    expect(seeks, [25]);
  });

  testWidgets('a drag reports each second it passes and seeks where it is let go', (t) async {
    final seeks = <double>[], scrubs = <double>[], previews = <double>[];
    var ended = 0;
    await t.pumpWidget(
      _room(
        onSeek: seeks.add,
        onScrub: scrubs.add,
        onPreview: previews.add,
        onScrubEnd: () => ended++,
      ),
    );
    final origin = t.getTopLeft(find.byType(FilmGate));
    final finger = await t.startGesture(origin + const Offset(40, 20));
    await finger.moveBy(const Offset(40, 0));
    await finger.moveTo(origin + const Offset(200, 20));
    await t.pump();
    expect(scrubs.last, 50);
    expect(previews.last, 50);
    expect(seeks, isEmpty);
    expect(find.text('00:00:50'), findsOneWidget);

    await finger.up();
    await t.pump();
    expect(seeks, [50]);
    expect(ended, 1);
    expect(find.text('00:00:50'), findsNothing);
  });

  testWidgets('let go within 6 px of a chapter, it lands on the chapter', (t) async {
    final seeks = <double>[];
    await t.pumpWidget(_room(detents: const [0, 60], onSeek: seeks.add));
    final origin = t.getTopLeft(find.byType(FilmGate));
    // 60 s is 240 px along; let go at 236.
    var finger = await t.startGesture(origin + const Offset(100, 20));
    await finger.moveBy(const Offset(40, 0));
    await finger.moveTo(origin + const Offset(236, 20));
    await finger.up();
    expect(seeks, [60]);

    // And 10 px away it stays where it was let go.
    finger = await t.startGesture(origin + const Offset(100, 20));
    await finger.moveBy(const Offset(40, 0));
    await finger.moveTo(origin + const Offset(250, 20));
    await finger.up();
    await t.pump();
    expect(seeks, [60, 62.5]);
  });

  testWidgets('dragging up above the bar turns on the fine seek: an eighth of the travel', (
    t,
  ) async {
    final seeks = <double>[], scrubs = <double>[];
    await t.pumpWidget(_room(detents: const [0, 52], onSeek: seeks.add, onScrub: scrubs.add));
    final origin = t.getTopLeft(find.byType(FilmGate));
    final finger = await t.startGesture(origin + const Offset(100, 30));
    await finger.moveBy(const Offset(40, 0));
    await finger.moveTo(origin + const Offset(200, 30));
    expect(scrubs.last, 50);
    // More than the bar's own height above where the drag began.
    await finger.moveTo(origin + const Offset(200, -40));
    expect(scrubs.last, 50);
    await finger.moveBy(const Offset(80, 0)); // 80 px of finger = 10 px of bar = 2.5 s
    await t.pump();
    expect(scrubs.last, 52.5);
    expect(find.text('FINE 00:00:52'), findsOneWidget);

    // Fine seeking does not snap, though the chapter at 52 s is 2 px away.
    await finger.up();
    await t.pump();
    expect(seeks, [52.5]);
  });

  testWidgets('is a slider for a screen reader, stepping five seconds', (t) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(_room(position: 50));
    final node = t.getSemantics(find.bySemanticsLabel('Position in the video'));
    expect(node.getSemanticsData().value, '00:00:50');
    expect(node.getSemanticsData().increasedValue, '00:00:55');
    handle.dispose();
  });
}
