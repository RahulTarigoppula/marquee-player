// The film gate: the seek bar. At rest it is a thin lit line with a tungsten bulb at the
// position, so it sits lightly on the picture; under a pointer or a finger it opens into a
// strip of 35 mm film with its sprocket holes. Release snaps to a chapter within 6 px;
// dragging UP switches to FINE (1/8 gain).
// Played is solid tungsten, buffered and still-to-come are two strengths of ink; hovering (or
// dragging) shows the time under the pointer above the strip, with the chapter it falls in and,
// when the owner supplies one, a frame of the film there.
//
// The hover and drag state live HERE: a pointer moving over the strip rebuilds this widget
// and nothing above it.
import 'dart:math' as math;
import 'dart:ui' show ClipOp, lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../engine/detents.dart';
import '../../engine/timecode.dart';
import '../../theme/house.dart';
import '../../theme/tokens.dart';

class FilmGate extends StatefulWidget {
  final double position; // seconds
  final double duration;
  final double buffered;
  final List<double> detents;
  final bool buffering;
  final ValueChanged<double> onSeek;
  final ValueChanged<double>? onScrub; // live target while dragging (for the folio)

  /// Called with null when a drag ends — lets the parent drop its scrub readout.
  final VoidCallback? onScrubEnd;
  final double height;

  /// The A–B loop, in seconds (drawn as a band over the strip).
  final double? loopA, loopB;

  /// Chapter titles by start second, for the hover label.
  final Map<double, String> chapterTitles;

  /// The height that takes touches. The strip is drawn at its bottom, so a strip thinner than
  /// a fingertip is still a comfortable target on a phone. Null: the strip's own height.
  final double? hitHeight;

  /// The second under the pointer while it hovers or drags (never null: the owner aims its
  /// preview frame at it, and a pointer that has left needs no frame).
  final ValueChanged<double>? onPreview;

  /// A frame of the film at that second, drawn above the pointer with the time. Null shows
  /// the time alone.
  final Widget? preview;

  /// How thick the line is at rest. Null: 6 px where there is a mouse, 8 px on a touch screen.
  final double? restHeight;

  const FilmGate({
    super.key,
    required this.position,
    required this.duration,
    required this.detents,
    required this.onSeek,
    this.onScrub,
    this.onScrubEnd,
    this.buffered = 0,
    this.buffering = false,
    this.height = Tokens.gateHeight,
    this.loopA,
    this.loopB,
    this.chapterTitles = const {},
    this.hitHeight,
    this.onPreview,
    this.preview,
    this.restHeight,
  });

  @override
  State<FilmGate> createState() => _FilmGateState();
}

class _FilmGateState extends State<FilmGate> with TickerProviderStateMixin {
  double? _dragSeconds;
  double _dragStartDy = 0;
  bool _fine = false;
  bool _detentFlash = false;
  double? _hoverDx;
  bool _pressed = false;
  bool _open = false;
  late final AnimationController _flicker = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 500),
  );

  /// 0 = the thin line at rest, 1 = the open strip. Opens quickly under the pointer and
  /// closes at half the speed, so a pointer passing over it does not make it flap.
  late final AnimationController _opening = AnimationController(
    vsync: this,
    duration: Tokens.durFast,
    reverseDuration: Tokens.durBase,
  );
  late final CurvedAnimation _opened = CurvedAnimation(
    parent: _opening,
    curve: Tokens.easeOut,
    reverseCurve: Tokens.easeOut.flipped,
  );
  late final Listenable _repaint = Listenable.merge([_flicker, _opened]);

  /// Opens the strip while a pointer is over it, a finger is on it or a drag is under way.
  void _syncOpen() {
    final open = _hoverDx != null || _dragSeconds != null || _pressed;
    if (!mounted || open == _open) return;
    _open = open;
    if (House.of(context).reducedMotion) {
      _opening.value = open ? 1 : 0;
    } else if (open) {
      _opening.forward();
    } else {
      _opening.reverse();
    }
  }

  void _press(bool down) {
    if (!mounted || _pressed == down) return;
    setState(() => _pressed = down);
    _syncOpen();
  }

  double get _restHeight =>
      widget.restHeight ??
      switch (defaultTargetPlatform) {
        TargetPlatform.android || TargetPlatform.iOS || TargetPlatform.fuchsia => 8,
        _ => 6,
      };

  @override
  void didUpdateWidget(FilmGate old) {
    super.didUpdateWidget(old);
    if (widget.buffering && !_flicker.isAnimating && !House.of(context).reducedMotion) {
      _flicker.repeat();
    } else if (!widget.buffering && _flicker.isAnimating) {
      _flicker.stop();
    }
  }

  @override
  void dispose() {
    _opened.dispose();
    _opening.dispose();
    _flicker.dispose();
    super.dispose();
  }

  double _secondsAt(double dx, double width) =>
      widget.duration <= 0 ? 0 : (dx / width).clamp(0.0, 1.0) * widget.duration;

  void _update(double target) {
    final prev = _dragSeconds ?? widget.position;
    final crossed = !_fine && crossesDetent(prev, target, widget.detents);
    if (crossed) HapticFeedback.selectionClick();
    setState(() {
      _dragSeconds = target;
      _detentFlash = crossed;
    });
    _syncOpen();
    widget.onScrub?.call(target);
    widget.onPreview?.call(target);
  }

  String? _chapterAt(double seconds) {
    String? title;
    for (final e in widget.chapterTitles.entries) {
      if (e.key <= seconds) title = e.value;
    }
    return title == null || title.trim().isEmpty ? null : title;
  }

  String _labelText(double seconds) =>
      _fine ? 'FINE ${fmtTimecode(seconds.floor())}' : fmtTimecode(seconds.floor());

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final dur = widget.duration <= 0 ? 1.0 : widget.duration;
    final shown = _dragSeconds ?? widget.position;
    return Semantics(
      slider: true,
      label: 'Position in the video',
      value: fmtTimecode(shown.floor()),
      increasedValue: fmtTimecode((shown + 5).floor()),
      decreasedValue: fmtTimecode((shown - 5).floor()),
      onIncrease: () => widget.onSeek((widget.position + 5).clamp(0, dur)),
      onDecrease: () => widget.onSeek((widget.position - 5).clamp(0, dur)),
      child: LayoutBuilder(
        builder: (context, c) {
          final w = c.maxWidth;
          final hit = math.max(widget.hitHeight ?? widget.height, widget.height);
          final picture = widget.preview;
          final labelWidth = picture == null ? 160.0 : SeekPreviewBubble.width;
          // The label follows the drag, else the hover.
          final labelSeconds = _dragSeconds ?? (_hoverDx == null ? null : _secondsAt(_hoverDx!, w));
          final chapter = labelSeconds == null ? null : _chapterAt(labelSeconds);
          return MouseRegion(
            cursor: SystemMouseCursors.click,
            onHover: (e) {
              setState(() => _hoverDx = e.localPosition.dx);
              _syncOpen();
              if (widget.duration > 0) widget.onPreview?.call(_secondsAt(e.localPosition.dx, w));
            },
            onExit: (_) {
              setState(() => _hoverDx = null);
              _syncOpen();
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (d) {
                _dragStartDy = d.localPosition.dy;
                _fine = false;
                _update(_secondsAt(d.localPosition.dx, w));
              },
              onHorizontalDragUpdate: (d) {
                final wasFine = _fine;
                _fine = d.localPosition.dy < _dragStartDy - widget.height;
                if (_fine && wasFine) {
                  _update(
                    fineSeek(
                      startSeconds: _dragSeconds ?? widget.position,
                      dragPx: d.delta.dx,
                      gateWidthPx: w,
                      durationSeconds: dur,
                    ),
                  );
                } else {
                  _update(_secondsAt(d.localPosition.dx, w));
                }
              },
              onHorizontalDragEnd: (_) {
                final target = _dragSeconds ?? widget.position;
                final snap = _fine
                    ? SnapResult(target, snapped: false)
                    : snapTarget(
                        releasePx: target / dur * w,
                        gateWidthPx: w,
                        durationSeconds: dur,
                        detents: widget.detents,
                      );
                if (snap.snapped) HapticFeedback.lightImpact();
                widget.onSeek(snap.seconds);
                widget.onScrubEnd?.call();
                setState(() {
                  _dragSeconds = null;
                  _fine = false;
                  _detentFlash = false;
                });
                _syncOpen();
              },
              onTapDown: (_) => _press(true),
              onTapCancel: () => _press(false),
              onTapUp: (d) {
                _press(false);
                widget.onSeek(_secondsAt(d.localPosition.dx, w));
              },
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // Full width: a childless CustomPaint in a loose parent is 0 px wide. The box
                  // is the whole touch area; the strip sits at its bottom.
                  SizedBox(
                    width: w.isFinite ? w : null,
                    height: hit,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: SizedBox(
                        width: w.isFinite ? w : null,
                        height: widget.height,
                        child: AnimatedBuilder(
                          animation: _repaint,
                          builder: (context, _) => CustomPaint(
                            painter: _GatePainter(
                              fraction: (shown / dur).clamp(0.0, 1.0),
                              buffered: (widget.buffered / dur).clamp(0.0, 1.0),
                              detents: [for (final d in widget.detents) d / dur],
                              loopA: widget.loopA == null ? null : widget.loopA! / dur,
                              loopB: widget.loopB == null ? null : widget.loopB! / dur,
                              palette: p,
                              edgeLit: _detentFlash,
                              headLit: !widget.buffering || _flicker.value < 0.5,
                              open: _opened.value,
                              restHeight: math.min(_restHeight, widget.height),
                              dragging: _dragSeconds != null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (labelSeconds != null && w.isFinite && widget.duration > 0)
                    Positioned(
                      left: ((labelSeconds / dur) * w - labelWidth / 2).clamp(
                        0.0,
                        (w - labelWidth).clamp(0.0, w),
                      ),
                      bottom: widget.height + Tokens.space2,
                      width: labelWidth,
                      child: IgnorePointer(
                        child: Center(
                          child: picture == null
                              ? _TimeLabel(text: _labelText(labelSeconds), chapter: chapter)
                              : SeekPreviewBubble(
                                  picture: picture,
                                  time: _labelText(labelSeconds),
                                  chapter: chapter,
                                ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _TimeLabel extends StatelessWidget {
  final String text;
  final String? chapter;
  const _TimeLabel({required this.text, this.chapter});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Tokens.space2, vertical: Tokens.space1),
      decoration: BoxDecoration(
        color: p.surface2,
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
        border: Border.all(color: p.borderStrong),
        boxShadow: Tokens.shadow1,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (chapter != null)
            Text(
              chapter!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Txt.body(Tokens.textXs, p.inkMuted),
            ),
          Text(text, style: Txt.mono(Tokens.textSm, p.ink)),
        ],
      ),
    );
  }
}

/// The seek preview: a small frame of the film at the second under the pointer, with the
/// chapter it falls in and the time. [picture] is any widget (the live `Video` of the preview
/// player; a stand-in in the screenshot tests), letterboxed in a 16:9 window.
class SeekPreviewBubble extends StatelessWidget {
  static const double width = 192;

  final Widget picture;
  final String time;
  final String? chapter;
  const SeekPreviewBubble({super.key, required this.picture, required this.time, this.chapter});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: p.surface2,
        borderRadius: BorderRadius.circular(Tokens.radiusMd),
        border: Border.all(color: p.borderStrong),
        boxShadow: Tokens.shadow3,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The frame in the gate: the film's picture in a lit 16:9 window with a tungsten edge.
          Padding(
            padding: const EdgeInsets.fromLTRB(3, 3, 3, 0),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Tokens.radiusSm + 1),
                  border: Border.all(color: p.accent, width: 1.5),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Tokens.radiusSm + 1),
                  child: ColoredBox(color: Tokens.pictureBg, child: picture),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Tokens.space2, vertical: Tokens.space1),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (chapter != null)
                  Text(
                    chapter!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Txt.body(Tokens.textXs, p.inkMuted),
                  ),
                Text(time, style: Txt.mono(Tokens.textSm, p.ink)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The disc that marks the position: 14 px at rest, 16 px on the open strip (it has to stand
/// clear of a thicker line), 18 px under a dragging finger.
const double _headRest = 14, _headOpen = 16, _headDragging = 18;

/// How much of the open strip's height the line takes: the rest is the film's margins, where
/// the sprocket holes are.
const double _openLine = 0.3;

class _GatePainter extends CustomPainter {
  final double fraction, buffered;
  final double? loopA, loopB;
  final List<double> detents;
  final HousePalette palette;

  /// A chapter was just crossed: the head flashes.
  final bool edgeLit;

  /// False on the dark half of the buffering blink.
  final bool headLit;

  /// 0 = the thin line, 1 = the open strip of film.
  final double open;
  final double restHeight;
  final bool dragging;
  _GatePainter({
    required this.fraction,
    required this.buffered,
    required this.detents,
    required this.palette,
    required this.edgeLit,
    required this.headLit,
    required this.open,
    required this.restHeight,
    required this.dragging,
    this.loopA,
    this.loopB,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    final w = size.width;
    final h = size.height;
    final cy = h / 2;
    // Whole pixels whenever the bar is standing still, so its edges are crisp and the played
    // part is the accent colour to the last row; in between, the growth is smooth.
    final still = open == 0 || open == 1;
    Rect band(double height) {
      final r = Rect.fromLTWH(0, cy - height / 2, w, height);
      return still ? Rect.fromLTRB(0, r.top.roundToDouble(), w, r.bottom.roundToDouble()) : r;
    }

    final body = band(lerpDouble(restHeight, math.max(restHeight, h * _openLine), open)!);

    if (open > 0) {
      // The strip the line opens into: its dark base, then the sprocket holes 5 px in from
      // each edge, uncovered as the base grows over them.
      final strip = RRect.fromRectAndRadius(
        band(lerpDouble(body.height, h, open)!),
        const Radius.circular(Tokens.radiusSm),
      );
      canvas.drawRRect(strip, Paint()..color = p.bgElevated.withValues(alpha: 0.92 * open));
      canvas.save();
      canvas.clipRRect(strip);
      final hole = Paint()..color = p.surface2.withValues(alpha: open);
      for (var x = 7.0; x < w - 3; x += 17) {
        canvas.drawRect(Rect.fromLTWH(x, 5, 3, 4), hole);
        canvas.drawRect(Rect.fromLTWH(x, h - 9, 3, 4), hole);
      }
      canvas.restore();
    }

    // The line itself: three parts side by side, none painted over another, so each is
    // exactly its own colour. Chapters are 2 px gaps cut out of it: what is behind (the
    // picture, or the strip's base) shows through.
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(body, const Radius.circular(3)));
    for (final d in detents) {
      if (d <= 0 || d >= 1) continue;
      final x = (d * w).roundToDouble();
      canvas.clipRect(
        Rect.fromLTRB(x - 1, body.top, x + 1, body.bottom),
        clipOp: ClipOp.difference,
        doAntiAlias: false,
      );
    }
    final playedTo = w * fraction;
    final bufferedTo = w * math.max(buffered, fraction);
    Paint flat(Color c) => Paint()
      ..color = c
      ..isAntiAlias = false; // neighbours share an edge: no seam between them
    canvas.drawRect(
      Rect.fromLTRB(bufferedTo, body.top, w, body.bottom),
      flat(p.ink.withValues(alpha: 0.22)),
    );
    if (bufferedTo > playedTo) {
      canvas.drawRect(
        Rect.fromLTRB(playedTo, body.top, bufferedTo, body.bottom),
        flat(p.ink.withValues(alpha: 0.38)),
      );
    }
    canvas.drawRect(Rect.fromLTRB(0, body.top, playedTo, body.bottom), flat(p.accent));
    canvas.restore();

    // The A–B loop: a crimson band riding just above the line.
    final a = loopA;
    if (a != null) {
      final b = loopB ?? a;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(a * w, body.top - 5, (b * w).clamp(a * w + 2, w), body.top - 2),
          const Radius.circular(1.5),
        ),
        Paint()..color = p.accent2Lit,
      );
    }

    // The head: a tungsten bulb exactly on the position. Not held inside the bar: at the very
    // start and the very end half of it hangs over, which is what "at the end" looks like.
    final centre = Offset(fraction * w, body.center.dy);
    final radius = lerpDouble(_headRest, dragging ? _headDragging : _headOpen, open)! / 2;
    final strength = headLit ? 1.0 : 0.35;
    canvas.drawCircle(
      centre,
      radius + 1,
      Paint()
        ..color = p.accent.withValues(alpha: (edgeLit ? 0.85 : 0.55) * strength)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    if (open > 0) {
      // On the open strip the line is nearly as thick as the head and the same colour: a thin
      // ring of the strip's own dark keeps the head a separate thing.
      canvas.drawCircle(
        centre,
        radius + 1.5,
        Paint()..color = p.bgElevated.withValues(alpha: 0.92 * open),
      );
    }
    canvas.drawCircle(
      centre,
      radius,
      Paint()..color = (edgeLit ? p.ink : p.accent).withValues(alpha: strength),
    );
  }

  @override
  bool shouldRepaint(_GatePainter o) =>
      o.fraction != fraction ||
      o.buffered != buffered ||
      o.edgeLit != edgeLit ||
      o.headLit != headLit ||
      o.open != open ||
      o.restHeight != restHeight ||
      o.dragging != dragging ||
      o.palette != palette ||
      o.loopA != loopA ||
      o.loopB != loopB ||
      !listEquals(o.detents, detents);
}
