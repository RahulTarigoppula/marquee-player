// Appear: the one way anything arrives on screen and leaves it. What is promised here is what
// the player and Home build on: a thing that is leaving is still drawn, cannot be touched,
// and is gone when its exit ends; with reduced motion it only ever fades, briefly.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/theme/house.dart';
import 'package:marquee/theme/tokens.dart';
import 'package:marquee/ui/components/appear.dart';

const _menu = ValueKey('menu');

/// A 200 × 100 "menu" in the top-left corner of the room, shown or not.
Widget _room({
  required bool show,
  AppearStyle style = AppearStyle.popover,
  bool reducedMotion = false,
  bool child = true,
  Duration delay = Duration.zero,
  bool appearOnMount = true,
  VoidCallback? onTap,
  VoidCallback? onHidden,
}) => MaterialApp(
  home: House(
    palette: Tokens.auditorium,
    matinee: false,
    house: const AlwaysStoppedAnimation(1),
    reducedMotion: reducedMotion,
    child: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: Appear(
          show: show,
          style: style,
          delay: delay,
          appearOnMount: appearOnMount,
          onHidden: onHidden,
          child: child
              ? GestureDetector(
                  onTap: onTap,
                  child: Container(
                    key: _menu,
                    width: 200,
                    height: 100,
                    color: Tokens.surface2,
                    child: const Text('Speed'),
                  ),
                )
              : null,
        ),
      ),
    ),
  ),
);

double _opacity(WidgetTester t) => t
    .widget<Opacity>(find.descendant(of: find.byType(Appear), matching: find.byType(Opacity)).first)
    .opacity;

/// Starts whatever the last `pumpWidget` set in motion, then lets [ms] pass. (A ticker counts
/// from its first frame, so that frame has to be pumped before any time can go by.)
Future<void> _after(WidgetTester t, int ms) async {
  await t.pump();
  await t.pump(Duration(milliseconds: ms));
}

void main() {
  testWidgets('while hidden the child is not built at all', (t) async {
    await t.pumpWidget(_room(show: false));
    expect(find.byKey(_menu), findsNothing);
    expect(t.getSize(find.byType(Appear)), Size.zero);
  });

  testWidgets('a menu fades in while it rises 8 px to its place', (t) async {
    await t.pumpWidget(_room(show: false));
    await t.pumpWidget(_room(show: true));
    expect(find.byKey(_menu), findsOneWidget);
    expect(_opacity(t), 0);
    expect(t.getTopLeft(find.byKey(_menu)).dy, 8);

    await _after(t, 80); // half of 160 ms
    expect(_opacity(t), inExclusiveRange(0, 1));
    expect(t.getTopLeft(find.byKey(_menu)).dy, inExclusiveRange(0, 8));
    expect(t.getTopLeft(find.byKey(_menu)).dx, 0);

    await t.pump(const Duration(milliseconds: 100));
    expect(_opacity(t), 1);
    expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);
  });

  testWidgets('60 ms after it is closed a menu is still mounted and partly transparent', (t) async {
    await t.pumpWidget(_room(show: true, appearOnMount: false));
    expect(_opacity(t), 1);

    await t.pumpWidget(_room(show: false));
    await _after(t, 60); // half of the 120 ms exit
    expect(find.byKey(_menu), findsOneWidget);
    expect(_opacity(t), inExclusiveRange(0, 1));
    // A popover fades where it stands: it does not sink back.
    expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);

    await t.pump(const Duration(milliseconds: 80));
    expect(find.byKey(_menu), findsNothing);
  });

  testWidgets('what is leaving ignores pointers at once', (t) async {
    var taps = 0;
    await t.pumpWidget(_room(show: true, appearOnMount: false, onTap: () => taps++));
    await t.tapAt(const Offset(100, 50));
    expect(taps, 1);

    // The very frame it is told to go, with its exit not yet begun.
    await t.pumpWidget(_room(show: false, onTap: () => taps++));
    expect(find.byKey(_menu), findsOneWidget);
    await t.tapAt(const Offset(100, 50));
    await _after(t, 30);
    await t.tapAt(const Offset(100, 50));
    expect(taps, 1);
    await t.pump(const Duration(milliseconds: 200));
  });

  testWidgets('the last child is kept for the way out when its data has already gone', (t) async {
    await t.pumpWidget(_room(show: true, appearOnMount: false));
    await t.pumpWidget(_room(show: false, child: false));
    await _after(t, 60);
    expect(find.text('Speed'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 80));
    expect(find.text('Speed'), findsNothing);
  });

  testWidgets('tells its owner once the child has gone', (t) async {
    var hidden = 0;
    await t.pumpWidget(_room(show: true, appearOnMount: false, onHidden: () => hidden++));
    await t.pumpWidget(_room(show: false, onHidden: () => hidden++));
    await _after(t, 60);
    expect(hidden, 0);
    await t.pump(const Duration(milliseconds: 80));
    await t.pump(const Duration(milliseconds: 20));
    expect(hidden, 1);
  });

  testWidgets('called back half-way out, it returns from where it is without a jump', (t) async {
    await t.pumpWidget(_room(show: true, appearOnMount: false));
    await t.pumpWidget(_room(show: false));
    await _after(t, 60);
    final half = _opacity(t);

    await t.pumpWidget(_room(show: true));
    expect(_opacity(t), half);
    expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);
    await _after(t, 200);
    expect(_opacity(t), 1);
    expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);
  });

  testWidgets('a pill comes in from the right and fades out where it stands', (t) async {
    await t.pumpWidget(_room(show: false, style: AppearStyle.pill));
    await t.pumpWidget(_room(show: true, style: AppearStyle.pill));
    expect(t.getTopLeft(find.byKey(_menu)), const Offset(16, 0));
    await _after(t, 240);
    expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);

    await t.pumpWidget(_room(show: false, style: AppearStyle.pill));
    await _after(t, 80);
    expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);
    expect(_opacity(t), inExclusiveRange(0, 1));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.byKey(_menu), findsNothing);
  });

  testWidgets('a sheet rises its own height on the spring, solid, and never past its place', (
    t,
  ) async {
    await t.pumpWidget(_room(show: false, style: AppearStyle.sheet));
    await t.pumpWidget(_room(show: true, style: AppearStyle.sheet));
    expect(t.getTopLeft(find.byKey(_menu)).dy, 100); // one whole height below
    expect(_opacity(t), 1);

    await t.pump();
    var last = 100.0;
    for (var ms = 0; ms < 900; ms += 16) {
      await t.pump(const Duration(milliseconds: 16));
      final y = t.getTopLeft(find.byKey(_menu)).dy;
      expect(y, greaterThanOrEqualTo(0), reason: 'overshot at $ms ms');
      // The spring's second swing is a hundredth of a percent: far under a pixel.
      expect(y, lessThanOrEqualTo(last + 0.05), reason: 'went back down at $ms ms');
      last = y;
    }
    expect(last, 0);

    // And slides back down, still solid, in 200 ms.
    await t.pumpWidget(_room(show: false, style: AppearStyle.sheet));
    await _after(t, 100);
    expect(t.getTopLeft(find.byKey(_menu)).dy, inExclusiveRange(0, 100));
    expect(_opacity(t), 1);
    await t.pump(const Duration(milliseconds: 120));
    expect(find.byKey(_menu), findsNothing);
  });

  testWidgets('a delay holds the entrance back (the stagger of Home\'s cards)', (t) async {
    const wait = Duration(milliseconds: 80);
    await t.pumpWidget(_room(show: true, style: AppearStyle.card, delay: wait));
    await _after(t, 70);
    expect(_opacity(t), 0);
    await t.pump(const Duration(milliseconds: 130)); // 120 ms into its 240
    expect(_opacity(t), inExclusiveRange(0, 1));
    await t.pump(const Duration(milliseconds: 140));
    expect(_opacity(t), 1);
    expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);
  });

  testWidgets('something already on screen can be mounted without an entrance', (t) async {
    await t.pumpWidget(_room(show: true, appearOnMount: false));
    expect(_opacity(t), 1);
    expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);
  });

  group('with reduced motion', () {
    for (final (name, style) in const [
      ('popover', AppearStyle.popover),
      ('sheet', AppearStyle.sheet),
      ('submenu', AppearStyle.submenu),
      ('readout', AppearStyle.readout),
      ('pill', AppearStyle.pill),
      ('guide', AppearStyle.guide),
      ('card', AppearStyle.card),
    ]) {
      testWidgets('a $name is a fade of at most 120 ms and never moves', (t) async {
        await t.pumpWidget(_room(show: false, style: style, reducedMotion: true));
        await t.pumpWidget(
          _room(
            show: true,
            style: style,
            reducedMotion: true,
            delay: const Duration(milliseconds: 300),
          ),
        );
        expect(_opacity(t), 0);
        expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);
        await _after(t, 40);
        expect(_opacity(t), inExclusiveRange(0, 1.0001));
        expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);
        await t.pump(const Duration(milliseconds: 80));
        expect(_opacity(t), 1);

        await t.pumpWidget(_room(show: false, style: style, reducedMotion: true));
        await _after(t, 40);
        expect(find.byKey(_menu), findsOneWidget);
        expect(_opacity(t), lessThan(1));
        expect(t.getTopLeft(find.byKey(_menu)), Offset.zero);
        await t.pump(const Duration(milliseconds: 81));
        expect(find.byKey(_menu), findsNothing);
      });
    }
  });

  test('every preset stays inside the motion the design allows', () {
    for (final style in const [
      AppearStyle.popover,
      AppearStyle.sheet,
      AppearStyle.submenu,
      AppearStyle.readout,
      AppearStyle.pill,
      AppearStyle.guide,
      AppearStyle.card,
    ]) {
      expect(style.enter, lessThanOrEqualTo(Tokens.durSlow));
      expect(style.exit, lessThanOrEqualTo(Tokens.durBase));
      // Nothing bounces: no curve leaves 0..1 on the way.
      for (final curve in [style.enterCurve, style.exitCurve]) {
        for (var i = 0; i <= 20; i++) {
          expect(curve.transform(i / 20), inInclusiveRange(0, 1));
        }
      }
    }
    expect(AppearStyle.submenu.mirrored.from, const Offset(-12, 0));
    expect(AppearStyle.sheet.spring, isTrue);
    expect(kAppearReducedMotion, lessThanOrEqualTo(const Duration(milliseconds: 120)));
  });
}
