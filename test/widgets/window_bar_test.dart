// The Windows title bar (lib/platform/window.dart): three caption buttons told apart by shape
// and by name, Close red under the pointer, and the maximise glyph following the window. The
// app only builds the bar on Windows; here it is built directly.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/platform/window.dart';
import 'package:marquee/theme/tokens.dart';
import 'package:window_manager/window_manager.dart';

import 'shell_fakes.dart';

Widget _bar(WindowBar bar) => shellRoom(
  Column(
    children: [
      bar,
      const Expanded(child: SizedBox.expand()),
    ],
  ),
);

List<CaptionGlyphPainter> _glyphs(WidgetTester t) => [
  for (final paint in t.widgetList<CustomPaint>(
    find.descendant(of: find.byType(WindowBar), matching: find.byType(CustomPaint)),
  ))
    if (paint.painter case final CaptionGlyphPainter painter) painter,
];

List<String> _names(WidgetTester t) => [
  for (final s in t.widgetList<Semantics>(
    find.descendant(of: find.byType(WindowBar), matching: find.byType(Semantics)),
  ))
    if (s.properties.button == true) ?s.properties.label,
];

Color? _ground(WidgetTester t, String button) {
  final box = t.widget<AnimatedContainer>(
    find.descendant(of: find.byTooltip(button), matching: find.byType(AnimatedContainer)),
  );
  return (box.decoration as BoxDecoration?)?.color;
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 2));
}

void main() {
  testWidgets('three buttons, three names, three shapes', (t) async {
    await t.pumpWidget(_bar(const WindowBar(maximized: false)));
    expect(_names(t), ['Minimise', 'Maximise', 'Close']);
    expect(find.byTooltip('Minimise'), findsOneWidget);
    expect(find.byTooltip('Maximise'), findsOneWidget);
    expect(find.byTooltip('Close'), findsOneWidget);
    final glyphs = _glyphs(t);
    expect(glyphs.map((g) => g.glyph), [
      CaptionGlyph.minimise,
      CaptionGlyph.maximise,
      CaptionGlyph.close,
    ]);
    // At rest all three are drawn in the same quiet ink.
    expect(glyphs.map((g) => g.color).toSet(), {Tokens.auditorium.inkMuted});
    await _close(t);
  });

  testWidgets('each button is 46 x 32 and they sit flush in the top-right corner', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(_bar(const WindowBar(maximized: false)));
    expect(t.getSize(find.byType(WindowBar)).height, WindowBar.height);
    expect(t.getRect(find.byTooltip('Close')), const Rect.fromLTWH(1280 - 46, 0, 46, 32));
    expect(t.getRect(find.byTooltip('Maximise')), const Rect.fromLTWH(1280 - 92, 0, 46, 32));
    expect(t.getRect(find.byTooltip('Minimise')), const Rect.fromLTWH(1280 - 138, 0, 46, 32));
    await _close(t);
  });

  testWidgets('a maximised window offers Restore, drawn as two windows', (t) async {
    await t.pumpWidget(_bar(const WindowBar(maximized: true)));
    expect(_names(t), ['Minimise', 'Restore', 'Close']);
    expect(_glyphs(t).map((g) => g.glyph), [
      CaptionGlyph.minimise,
      CaptionGlyph.restore,
      CaptionGlyph.close,
    ]);
    await _close(t);
  });

  testWidgets('the middle button follows the real window', (t) async {
    // No `maximized` given: the bar listens to the window, as it does in the app.
    await t.pumpWidget(_bar(const WindowBar()));
    await t.pump();
    expect(_glyphs(t)[1].glyph, CaptionGlyph.maximise);

    for (final listener in windowManager.listeners) {
      listener.onWindowMaximize();
    }
    await t.pump();
    expect(_glyphs(t)[1].glyph, CaptionGlyph.restore);
    expect(find.byTooltip('Restore'), findsOneWidget);

    for (final listener in windowManager.listeners) {
      listener.onWindowUnmaximize();
    }
    await t.pump();
    expect(_glyphs(t)[1].glyph, CaptionGlyph.maximise);

    await _close(t);
    expect(windowManager.hasListeners, isFalse, reason: 'the bar let go of the window');
  });

  testWidgets('Close turns red under the pointer, the others take a faint wash', (t) async {
    await t.pumpWidget(_bar(const WindowBar(maximized: false)));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(10, 300));
    addTearDown(mouse.removePointer);

    await mouse.moveTo(t.getCenter(find.byTooltip('Close')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    expect(_ground(t, 'Close'), const Color(0xFFC42B1C));
    expect(_glyphs(t).last.color, const Color(0xFFFFFFFF));
    expect(_ground(t, 'Minimise')?.a, 0);

    await mouse.moveTo(t.getCenter(find.byTooltip('Minimise')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    expect(_ground(t, 'Close')?.a, 0);
    expect(_glyphs(t).last.color, Tokens.auditorium.inkMuted);
    final wash = _ground(t, 'Minimise')!;
    expect(wash.a, closeTo(0.08, 0.005));
    expect(wash.withValues(alpha: 1), Tokens.auditorium.ink.withValues(alpha: 1));

    await mouse.moveTo(const Offset(10, 300));
    await t.pump();
    await _close(t);
  });

  testWidgets('the strip is bare at Home and names the video in the player', (t) async {
    await t.pumpWidget(_bar(const WindowBar(maximized: false)));
    expect(find.text('MARQUEE'), findsNothing);
    expect(find.descendant(of: find.byType(WindowBar), matching: find.byType(Text)), findsNothing);

    await t.pumpWidget(_bar(const WindowBar(title: 'The Third Man', maximized: false)));
    final title = t.widget<Text>(find.text('The Third Man'));
    expect(title.style?.color, Tokens.auditorium.inkFaint);
    expect(title.maxLines, 1);
    await _close(t);
  });

  testWidgets('pressing a button with no window behind it is harmless', (t) async {
    await t.pumpWidget(_bar(const WindowBar(maximized: false)));
    await t.tap(find.byTooltip('Maximise'));
    await t.tap(find.byTooltip('Minimise'));
    await t.pump(const Duration(milliseconds: 100));
    expect(t.takeException(), isNull);
    await _close(t);
  });
}
