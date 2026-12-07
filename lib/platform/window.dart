// Windows chrome: a frameless window whose drag region is the title strip, the three caption
// buttons Windows users know by shape, and geometry that persists between runs
// (app_state.window_bounds).
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../db/database.dart';
import '../theme/house.dart';
import '../theme/tokens.dart';

bool get _desktop => Platform.isWindows;

/// Restores the saved bounds and shows the window. The database opens (on its own isolate)
/// while the window manager starts up: the two waits overlap instead of adding up.
Future<void> initWindow(MarqueeDatabase db) async {
  if (!_desktop) return;
  final bounds = db.readState('window_bounds').then<Object?>((b) => b, onError: (Object _) => null);
  await windowManager.ensureInitialized();
  final b = await bounds;
  const opts = WindowOptions(
    title: 'Marquee',
    minimumSize: Size(720, 480),
    size: Size(1280, 800),
    center: true,
    backgroundColor: Tokens.bg,
    titleBarStyle: TitleBarStyle.hidden,
  );
  // waitUntilReadyToShow calls its callback without waiting for it: the Completer is what
  // makes "the first frame is held until the window is in place" true.
  final placed = Completer<void>();
  var maximized = false;
  await windowManager.waitUntilReadyToShow(opts, () async {
    try {
      if (b is Map) {
        final x = (b['x'] as num?)?.toDouble();
        final y = (b['y'] as num?)?.toDouble();
        final w = (b['w'] as num?)?.toDouble();
        final h = (b['h'] as num?)?.toDouble();
        if (x != null && y != null && w != null && h != null && w >= 720 && h >= 480) {
          final saved = Rect.fromLTWH(x, y, w, h);
          // A window last used on a monitor that is gone stays at the centred default.
          if (boundsReachable(saved, _displaySizes())) {
            await windowManager.setBounds(saved);
          } else {
            await windowManager.setSize(saved.size);
            await windowManager.center();
          }
        }
        maximized = b['maximized'] == true;
        if (maximized) await windowManager.maximize();
      }
      await windowManager.show();
      await windowManager.focus();
    } on Object {
      // A window at its default size is better than no window.
    } finally {
      placed.complete();
    }
  });
  await placed.future;
  if (maximized) {
    // The runner shows the window again on the first frame (SW_SHOWNORMAL), which undoes a
    // maximise made before it. Put it back once that frame is out.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Timer(const Duration(milliseconds: 200), () async {
        try {
          if (!await windowManager.isMaximized()) await windowManager.maximize();
        } on Object {
          // It stays a normal window.
        }
      });
    });
  }
  windowManager.addListener(_BoundsSaver(db));
  // Closing the window saves the resume point first (see [onWindowClosing]).
  await windowManager.setPreventClose(true);
  windowManager.addListener(_CloseGuard());
}

/// The connected displays, in logical pixels. Flutter knows their sizes, not where they sit.
List<Size> _displaySizes() => [
  for (final d in PlatformDispatcher.instance.displays)
    if (d.devicePixelRatio > 0) d.size / d.devicePixelRatio,
];

/// Whether a window at [bounds] could be reached with the mouse: enough of its title strip
/// must lie on a display. With ONE display that is exact (it sits at the origin). With
/// several, their arrangement is unknown here, so only bounds no arrangement of them could
/// contain are refused. No display list at all (an embedder that sends none) refuses nothing.
bool boundsReachable(Rect bounds, List<Size> displays) {
  if (displays.isEmpty) return true;
  const grip = Size(160, 40); // this much of the title strip must be on screen
  final Rect desk;
  if (displays.length == 1) {
    desk = Offset.zero & displays.single;
  } else {
    var w = 0.0, h = 0.0;
    for (final d in displays) {
      w += d.width;
      h += d.height;
    }
    desk = Rect.fromLTRB(-w, -h, w, h);
  }
  final strip = Rect.fromLTWH(bounds.left, bounds.top, bounds.width, grip.height);
  final seen = strip.intersect(desk);
  // Half the strip's height is enough: a window snapped to the top edge sits a few pixels
  // above it.
  return seen.width >= grip.width && seen.height >= grip.height / 2;
}

/// Runs before the window closes (the resume point, the session); the window is destroyed
/// when it completes, or after two seconds whatever happens.
Future<void> Function()? onWindowClosing;

class _CloseGuard with WindowListener {
  bool _closing = false;

  @override
  void onWindowClose() async {
    if (_closing) return;
    _closing = true;
    try {
      await onWindowClosing?.call().timeout(const Duration(seconds: 2));
    } on Object {
      // Never keep a window the user closed.
    }
    await windowManager.destroy();
  }
}

/// Brings the window forward (after a drop, or a file forwarded by a second launch).
Future<void> focusWindow() async {
  if (!_desktop) return;
  try {
    if (await windowManager.isMinimized()) await windowManager.restore();
    await windowManager.show();
    await windowManager.focus();
  } on Object {
    // Not worth a word.
  }
}

class _BoundsSaver with WindowListener {
  final MarqueeDatabase db;
  Timer? _debounce;
  _BoundsSaver(this.db);

  void _save() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      try {
        // Fullscreen bounds are the monitor's: restoring them would trap the next launch.
        if (await windowManager.isFullScreen()) return;
        if (await windowManager.isMaximized()) {
          // Only the flag: the saved rectangle stays the NORMAL window's, so un-maximising
          // after the next launch goes back to a window, not to a screen-sized one.
          final old = await db.readState('window_bounds');
          await db.writeState('window_bounds', {
            if (old is Map) ...old.cast<String, Object?>(),
            'maximized': true,
          });
          return;
        }
        // A minimised window reports a parking position far off screen.
        if (await windowManager.isMinimized()) return;
        final r = await windowManager.getBounds();
        await db.writeState('window_bounds', {
          'x': r.left,
          'y': r.top,
          'w': r.width,
          'h': r.height,
          'maximized': false,
        });
      } on Object {
        // The window is closing: the last saved place stands.
      }
    });
  }

  @override
  void onWindowMoved() => _save();
  @override
  void onWindowResized() => _save();
  @override
  void onWindowMaximize() => _save();
  @override
  void onWindowUnmaximize() => _save();
}

Future<void> setFullscreen(bool full) async {
  if (_desktop) {
    await windowManager.setFullScreen(full);
  } else if (Platform.isAndroid) {
    await SystemChrome.setEnabledSystemUIMode(
      full ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
  }
}

/// Windows: the film stays above every other window (a film in the corner while you work).
/// Nothing to do elsewhere: Android has picture in picture for that.
Future<void> setAlwaysOnTop(bool on) async {
  if (!_desktop) return;
  try {
    await windowManager.setAlwaysOnTop(on);
  } on Object {
    // The window is going away, or the plugin is missing: it simply stays as it was.
  }
}

/// "Keep on top". The session turns it off when the film closes, so the Lobby never floats.
class PinnedNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool on) {
    if (on == state) return;
    state = on;
    unawaited(setAlwaysOnTop(on));
  }

  void toggle() => set(!state);
}

final pinnedProvider = NotifierProvider<PinnedNotifier, bool>(PinnedNotifier.new);

/// The title bar: a thin strip that drags the window (a double click maximises it), with
/// Minimise, Maximise / Restore and Close flush to the top-right corner, where every Windows
/// app has them. The strip carries no name of its own: Home's bar says MARQUEE just below it.
class WindowBar extends StatefulWidget {
  /// Shown faintly in the strip: the open video's title, while the player has the room.
  final String? title;

  /// Whether the window is maximised. Null (the app) follows the real window. A test or a
  /// screenshot has no window to ask, and says so itself.
  final bool? maximized;

  const WindowBar({super.key, this.title, this.maximized});

  static const double height = 32;

  @override
  State<WindowBar> createState() => _WindowBarState();
}

class _WindowBarState extends State<WindowBar> with WindowListener {
  bool _maximized = false;
  bool _listening = false;

  /// How many times the window has been minimised (see [onWindowMinimize]).
  int _minimised = 0;

  @override
  void initState() {
    super.initState();
    if (widget.maximized != null) return;
    windowManager.addListener(this);
    _listening = true;
    // Started maximised (restored from the last run): the event came before this strip did.
    unawaited(windowManager.isMaximized().then<void>(_setMaximized, onError: (Object _) {}));
  }

  @override
  void dispose() {
    if (_listening) windowManager.removeListener(this);
    super.dispose();
  }

  void _setMaximized(bool maximized) {
    if (mounted && maximized != _maximized) setState(() => _maximized = maximized);
  }

  @override
  void onWindowMaximize() => _setMaximized(true);

  @override
  void onWindowUnmaximize() => _setMaximized(false);

  // A window minimised from its own button goes away under the pointer, and may never be
  // told the pointer left: the buttons start afresh, or Minimise would come back still lit.
  @override
  void onWindowMinimize() {
    if (mounted) setState(() => _minimised++);
  }

  Future<void> _toggleMaximized() async {
    try {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    } on Object {
      // The window is closing, or there is none (a test): it stays as it is.
    }
  }

  Future<void> _ask(Future<void> Function() what) async {
    try {
      await what();
    } on Object {
      // As above.
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final maximized = widget.maximized ?? _maximized;
    final title = widget.title;
    return SizedBox(
      height: WindowBar.height,
      child: Row(
        children: [
          Expanded(
            child: DragToMoveArea(
              child: title == null || title.isEmpty
                  ? const SizedBox.expand()
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Tokens.space4),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Txt.body(Tokens.textSm, p.inkFaint),
                        ),
                      ),
                    ),
            ),
          ),
          _CaptionButton(
            key: ValueKey('minimise-$_minimised'),
            label: 'Minimise',
            glyph: CaptionGlyph.minimise,
            onTap: () => unawaited(_ask(windowManager.minimize)),
          ),
          _CaptionButton(
            key: ValueKey('maximise-$_minimised'),
            label: maximized ? 'Restore' : 'Maximise',
            glyph: maximized ? CaptionGlyph.restore : CaptionGlyph.maximise,
            onTap: () => unawaited(_toggleMaximized()),
          ),
          _CaptionButton(
            key: ValueKey('close-$_minimised'),
            label: 'Close',
            glyph: CaptionGlyph.close,
            onTap: () => unawaited(_ask(windowManager.close)),
          ),
        ],
      ),
    );
  }
}

/// The four shapes a Windows caption button can carry.
enum CaptionGlyph { minimise, maximise, restore, close }

// Windows' own colours for a hovered Close button, the same in every app and in both of the
// system's themes. They are the system's, not this room's, so they are not in the palette.
const Color _closeRed = Color(0xFFC42B1C);
const Color _closeRedPressed = Color(0xFFB3271A);
const Color _closeInk = Color(0xFFFFFFFF);

/// One caption button: a 46 x 32 target (Windows' own size) around a 10 px glyph. Hovering
/// washes it with the ink at 8 %; Close turns red under the pointer, as it does everywhere.
class _CaptionButton extends StatefulWidget {
  final String label;
  final CaptionGlyph glyph;
  final VoidCallback onTap;
  const _CaptionButton({super.key, required this.label, required this.glyph, required this.onTap});

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final close = widget.glyph == CaptionGlyph.close;
    final lit = _hover || _down;
    final Color ground = close
        ? (_down ? _closeRedPressed : _closeRed).withValues(alpha: lit ? 1 : 0)
        : p.ink.withValues(alpha: _down ? 0.12 : (_hover ? 0.08 : 0));
    final Color ink = close && lit ? _closeInk : p.inkMuted;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Tooltip(
        message: widget.label,
        child: Semantics(
          button: true,
          label: widget.label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => setState(() => _down = true),
            onTapUp: (_) => setState(() => _down = false),
            onTapCancel: () => setState(() => _down = false),
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: Tokens.durFast,
              width: 46,
              height: WindowBar.height,
              color: ground,
              child: TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: ink),
                duration: Tokens.durFast,
                builder: (context, color, _) => CustomPaint(
                  painter: CaptionGlyphPainter(glyph: widget.glyph, color: color ?? ink),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Draws one caption glyph, 10 px, centred, in hairlines that sit on whole pixels: a line, a
/// square, two offset squares (the window is maximised: this puts it back), a cross.
class CaptionGlyphPainter extends CustomPainter {
  final CaptionGlyph glyph;
  final Color color;
  const CaptionGlyphPainter({required this.glyph, required this.color});

  static const double extent = 10;

  @override
  void paint(Canvas canvas, Size size) {
    final left = ((size.width - extent) / 2).floorToDouble();
    final top = ((size.height - extent) / 2).floorToDouble();
    // A 1 px stroke is centred on its path: half a pixel in puts it on one row of pixels.
    Offset at(double x, double y) => Offset(left + x, top + y);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    switch (glyph) {
      case CaptionGlyph.minimise:
        canvas.drawLine(at(0, 5.5), at(extent, 5.5), line);
      case CaptionGlyph.maximise:
        canvas.drawRect(Rect.fromPoints(at(0.5, 0.5), at(9.5, 9.5)), line);
      case CaptionGlyph.restore:
        canvas.drawRect(Rect.fromPoints(at(0.5, 2.5), at(7.5, 9.5)), line);
        // The window behind: only the two edges that show past the one in front.
        final behind = Path()
          ..moveTo(left + 2.5, top + 2.5)
          ..lineTo(left + 2.5, top + 0.5)
          ..lineTo(left + 9.5, top + 0.5)
          ..lineTo(left + 9.5, top + 7.5)
          ..lineTo(left + 7.5, top + 7.5);
        canvas.drawPath(behind, line);
      case CaptionGlyph.close:
        canvas.drawLine(at(0.5, 0.5), at(9.5, 9.5), line);
        canvas.drawLine(at(9.5, 0.5), at(0.5, 9.5), line);
    }
  }

  @override
  bool shouldRepaint(CaptionGlyphPainter old) => old.glyph != glyph || old.color != color;
}
