// Appear: how anything that is not always on screen arrives and leaves (a menu, a readout, a
// pill, a sheet, the gesture guide). `if (open) Panel()` puts a thing on screen in one frame
// and takes it away in one frame; `Appear(show: open, child: Panel())` fades and moves it in,
// and keeps it on screen for the moment it takes to leave.
//
// Only opacity and a translation are animated: nothing is laid out again while it moves.
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import '../../theme/house.dart';
import '../../theme/tokens.dart';

/// With reduced motion every [Appear] is a fade of at most this long, and nothing moves.
const Duration kAppearReducedMotion = Tokens.durFast;

/// How an [Appear] arrives and leaves. Use a preset ([popover], [sheet], [submenu],
/// [readout], [pill], [guide], [card]) so the same kind of thing moves the same way
/// everywhere; build one only for something none of them fits.
@immutable
class AppearStyle {
  /// How long the way in takes. With [spring] the spring decides (about 420 ms) and this is
  /// not used.
  final Duration enter;

  /// How long the way out takes.
  final Duration exit;
  final Curve enterCurve;
  final Curve exitCurve;

  /// Where the child starts, measured from where it rests: logical pixels, or with
  /// [fractional] multiples of its own size (`Offset(0, 1)` is "from just below itself").
  /// `Offset.zero` is a plain fade.
  final Offset from;
  final bool fractional;

  /// Whether the child fades as it moves. False for a sheet, which is solid all the way up.
  final bool fade;

  /// Whether the child goes back to [from] as it leaves. False: it fades where it stands.
  final bool exitMoves;

  /// Arrive on [Tokens.spring] instead of [enter] and [enterCurve]. The spring is held at its
  /// resting place, so a sheet never rises past it and shows a gap underneath.
  final bool spring;

  const AppearStyle({
    this.enter = Tokens.durFast,
    this.exit = Tokens.durFast,
    this.enterCurve = Curves.linear,
    this.exitCurve = Curves.linear,
    this.from = Offset.zero,
    this.fractional = false,
    this.fade = true,
    this.exitMoves = false,
    this.spring = false,
  });

  /// A menu that opens beside the control that asked for it (desktop): rises 8 px as it
  /// fades in over 160 ms; fades out in 120 ms where it stands.
  static const popover = AppearStyle(
    enter: Duration(milliseconds: 160),
    exit: Duration(milliseconds: 120),
    enterCurve: Tokens.easeOut,
    exitCurve: Tokens.easeInOut,
    from: Offset(0, 8),
  );

  /// A sheet from the bottom edge (a phone's menu, the subtitle sheet): rises its own height
  /// on the spring, solid; slides back down in 200 ms.
  static const sheet = AppearStyle(
    enter: Duration(milliseconds: 420),
    exit: Duration(milliseconds: 200),
    exitCurve: Tokens.easeInOut,
    from: Offset(0, 1),
    fractional: true,
    fade: false,
    exitMoves: true,
    spring: true,
  );

  /// A page inside a menu (More → Picture): 120 ms, 12 px in from the right, and back the
  /// way it came. [mirrored] is the page it replaces, which leaves to the left.
  static const submenu = AppearStyle(
    enterCurve: Tokens.easeOut,
    exitCurve: Tokens.easeInOut,
    from: Offset(12, 0),
    exitMoves: true,
  );

  /// The volume, brightness and seek readouts: there in 80 ms, gone in 200 ms.
  static const readout = AppearStyle(
    enter: Duration(milliseconds: 80),
    exit: Duration(milliseconds: 200),
  );

  /// The skip pill and the "Up next" card: 16 px in from the right over 240 ms; a 160 ms fade
  /// out.
  static const pill = AppearStyle(
    enter: Tokens.durBase,
    exit: Duration(milliseconds: 160),
    enterCurve: Tokens.easeOut,
    from: Offset(16, 0),
  );

  /// The gesture guide and the shortcut sheet: a 180 ms fade in, 120 ms out.
  static const guide = AppearStyle(enter: Duration(milliseconds: 180));

  /// A card arriving on Home: rises 8 px as it fades in over 240 ms. Give each card a
  /// [Appear.delay] of 40 ms more than the one before for the stagger.
  static const card = AppearStyle(
    enter: Tokens.durBase,
    enterCurve: Tokens.easeOut,
    from: Offset(0, 8),
  );

  /// The same movement from the other side (left for right, above for below).
  AppearStyle get mirrored => AppearStyle(
    enter: enter,
    exit: exit,
    enterCurve: enterCurve,
    exitCurve: exitCurve,
    from: -from,
    fractional: fractional,
    fade: fade,
    exitMoves: exitMoves,
    spring: spring,
  );
}

/// Shows [child] while [show] is true, bringing it in and seeing it out as [style] says.
///
/// * While hidden, [child] is not built at all (as with `if (show) child`): it costs nothing
///   and its state starts fresh the next time.
/// * On the way out the child stays mounted until the exit ends, but stops taking pointers,
///   focus and screen-reader attention on the frame [show] turns false, so a tap meant for
///   what is underneath never lands on something that is leaving.
/// * [child] may be null while [show] is false: the last child shown is kept for the way out.
///   That is what lets `Appear(show: menu != null, child: menu == null ? null : Panel(menu))`
///   animate a panel whose data has just gone.
/// * With reduced motion ([House.reducedMotion], else the system's setting) it is a fade of at
///   most [kAppearReducedMotion], with no movement, no spring and no [delay].
///
/// It takes the size of its child while shown or leaving and no room when hidden. Put a
/// `Positioned` or `Align` outside it, not inside.
class Appear extends StatefulWidget {
  final bool show;
  final Widget? child;
  final AppearStyle style;

  /// Waits this long before a timed entrance starts (a stagger). Not used by a spring.
  final Duration delay;

  /// Whether a child that is already shown when this widget is first built animates in.
  /// False for something that was on screen before (a list rebuilt, a returning room).
  final bool appearOnMount;

  /// Called once the child has finished leaving and is gone.
  final VoidCallback? onHidden;

  const Appear({
    super.key,
    required this.show,
    required this.child,
    this.style = AppearStyle.popover,
    this.delay = Duration.zero,
    this.appearOnMount = true,
    this.onHidden,
  });

  @override
  State<Appear> createState() => _AppearState();
}

class _AppearState extends State<Appear> with SingleTickerProviderStateMixin {
  /// 0 = gone, 1 = at rest.
  late final AnimationController _c;
  Widget? _last;
  bool _started = false;

  // How far from rest the child stands (1 = at `style.from`, 0 = at rest) is a straight line
  // in the controller's value from where the current move began (_v0, _a0) to where it ends
  // (_vEnd, _a1). Re-aimed on every change of direction, so the child never jumps: not when
  // it is called back half-way out, nor when it leaves "where it stands" half-way in.
  double _v0 = 0, _a0 = 1, _vEnd = 1, _a1 = 0;

  double get _away {
    final span = _vEnd - _v0;
    return span == 0 ? _a1 : _a0 + (_a1 - _a0) * ((_c.value - _v0) / span);
  }

  void _aim({required double restAt, required double end}) {
    final now = _away;
    _v0 = _c.value;
    _a0 = now;
    _a1 = restAt;
    _vEnd = end;
  }

  bool get _reduced =>
      context.dependOnInheritedWidgetOfExactType<House>()?.reducedMotion ??
      MediaQuery.maybeDisableAnimationsOf(context) ??
      false;

  @override
  void initState() {
    super.initState();
    _last = widget.child;
    final there = widget.show && !widget.appearOnMount;
    _c = AnimationController(vsync: this, value: there ? 1 : 0)..addStatusListener(_onStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The first entrance waits for here: the room's motion setting cannot be read earlier.
    if (_started) return;
    _started = true;
    if (widget.show && widget.appearOnMount) _enter();
  }

  @override
  void didUpdateWidget(Appear old) {
    super.didUpdateWidget(old);
    if (widget.child != null) _last = widget.child;
    if (widget.show == old.show) return;
    if (widget.show) {
      _enter();
    } else {
      _leave();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  static Duration _atLeastOneMs(Duration d) =>
      d < const Duration(milliseconds: 1) ? const Duration(milliseconds: 1) : d;

  static Duration _shorter(Duration a, Duration b) => a < b ? a : b;

  void _enter() {
    final s = widget.style;
    _aim(restAt: 0, end: 1);
    final left = 1 - _c.value;
    if (_reduced) {
      _c.animateTo(1, duration: _atLeastOneMs(_shorter(s.enter, kAppearReducedMotion) * left));
      return;
    }
    if (s.spring) {
      // Snapped to its end when it settles: left a hair short, the child would sit a fraction
      // of a pixel off and a fading one would never be quite opaque.
      _c.animateWith(SpringSimulation(Tokens.spring, _c.value, 1, 0, snapToEnd: true));
      return;
    }
    final run = _atLeastOneMs(s.enter * left);
    // Only a child starting from nothing waits: one called back half-way out is already seen.
    final wait = _c.value == 0 ? widget.delay : Duration.zero;
    if (wait <= Duration.zero) {
      _c.animateTo(1, duration: run, curve: s.enterCurve);
      return;
    }
    final total = wait + run;
    _c.animateTo(
      1,
      duration: total,
      curve: Interval(wait.inMicroseconds / total.inMicroseconds, 1, curve: s.enterCurve),
    );
  }

  void _leave() {
    final s = widget.style;
    if (_c.value == 0) {
      // Hidden again before it was ever seen (still inside its delay): nothing to see out.
      _c.stop();
      if (widget.child == null) _last = null;
      return;
    }
    final reduced = _reduced;
    _aim(restAt: s.exitMoves ? 1 : _away, end: 0);
    _c.animateBack(
      0,
      duration: _atLeastOneMs(
        (reduced ? _shorter(s.exit, kAppearReducedMotion) : s.exit) * _c.value,
      ),
      curve: reduced ? Curves.linear : s.exitCurve,
    );
  }

  void _onStatus(AnimationStatus status) {
    if (status != AnimationStatus.dismissed || widget.show) return;
    if (widget.child == null) _last = null;
    widget.onHidden?.call();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.style;
    final reduced = _reduced;
    final child = widget.child ?? _last;
    return AnimatedBuilder(
      animation: _c,
      child: child,
      builder: (context, child) {
        final v = _c.value.clamp(0.0, 1.0);
        if (child == null || (!widget.show && v == 0)) return const SizedBox.shrink();
        final offset = reduced ? Offset.zero : s.from * _away;
        return IgnorePointer(
          ignoring: !widget.show,
          child: ExcludeFocus(
            excluding: !widget.show,
            child: ExcludeSemantics(
              excluding: !widget.show,
              child: s.fractional
                  ? FractionalTranslation(
                      translation: offset,
                      child: Opacity(opacity: s.fade || reduced ? v : 1, child: child),
                    )
                  : Transform.translate(
                      offset: offset,
                      child: Opacity(opacity: s.fade || reduced ? v : 1, child: child),
                    ),
            ),
          ),
        );
      },
    );
  }
}
