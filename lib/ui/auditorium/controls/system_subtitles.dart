// Android: the subtitles Flutter draws instead of libass.
//
// mpv's surface on Android is the film's own size, so libass text on a 720p film is 720 lines
// of text stretched over the phone's screen, and libass sees one font (the bundled Noto Sans:
// Latin, Greek, Cyrillic). So plain text subtitles (what Marquee finds and downloads) and
// every subtitle in another script are hidden in mpv and drawn here: at the screen's own
// resolution, in any script the phone has a font for, and clear of the controls. Styled
// tracks (ASS) and pictures (PGS, VobSub) never come here: mpv keeps drawing them. So does a
// second subtitle (mpv `secondary-sid`), at the top of the picture.
//
// The engine says what to draw (`PlayerEngine.subtitleCue`): the primary subtitle's lines as
// runs that may be italic or bold, each line for the usual place or for the top of the
// picture. Settings say how (size, look, colour, place).
//
// The outline is a true one: the same text painted twice, a black stroke and then the fill.
// (It was five blurred shadows, which is a glow, and soft at any size.)
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../engine/models/settings.dart';
import '../../../engine/sub_text.dart';
import '../../../player/engine.dart';
import '../../../theme/tokens.dart';
import '../../booth/picture_inset.dart';

/// mpv's `#RRGGBB` as a Flutter colour (white if it is ever anything else).
Color _tintOf(SubtitleTint tint) {
  final rgb = int.tryParse(tint.mpvColor.replaceFirst('#', ''), radix: 16);
  return rgb == null ? const Color(0xFFFFFFFF) : Color(0xFF000000 | rgb);
}

/// The text is never smaller than this on a screen: a picture that is a narrow band (a phone
/// held upright, the picture beside the subtitle panel) would otherwise get a 12 px line.
const double kSubtitleMinSize = 15;

/// The floor in a room that is small all over (Android's picture-in-picture window, a
/// quarter of a phone's width): [kSubtitleMinSize] there is a line three words long, and two
/// lines of it are half the picture. Small, and still letters.
const double kSubtitleSmallRoomMinSize = 10;

/// The room each side of the text, and what is left of it in such a small room.
const double kSubtitleSideMargin = Tokens.space6;
const double kSubtitleSmallRoomSideMargin = Tokens.space2;

/// The outline's stroke, as a share of the text's size. Half of it lies outside the letter.
const double kSubtitleOutline = 0.12;

/// What the bottom bar takes of the room while the controls show.
const double kSubtitleBottomBar = 120;

/// What the top bar takes.
const double _kTopBar = 64;

/// The text size for a room of [box] at Settings' [scale]: a share of the height of a 16:9
/// picture in that room, so a wide film's subtitles are no smaller than any other's.
double subtitleSizeFor(Size box, double scale, {double minSize = kSubtitleMinSize}) {
  final picture = math.min(box.height, box.width * 9 / 16);
  return (picture * 0.052).clamp(minSize, 56.0) * scale;
}

/// Where a film of [aspect] (width / height) shown whole sits in [box]. The whole box when
/// the film's shape is not known yet.
Rect pictureRectIn(Size box, double? aspect) {
  if (aspect == null || aspect <= 0 || box.isEmpty) return Offset.zero & box;
  final w = math.min(box.width, box.height * aspect);
  final h = w / aspect;
  return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
}

/// One cue drawn in the room it is given, the way Settings say: the lines for the usual
/// place at [placement], the lines that asked for the top at the top of the picture.
///
/// Places are measured on the PICTURE ([filmAspect] says where it is in the room), as libass
/// measures them: on a phone held upright the line sits in the film, not at the foot of the
/// screen far below it. [lifted] (the controls are showing) moves a line that would lie
/// under a bar clear of it.
class SubtitleCueView extends StatelessWidget {
  final SubtitleCue cue;
  final double scale;
  final SubtitleLook look;
  final SubtitlePlacement placement;
  final SubtitleTint tint;
  final bool lifted;

  /// The film's width / height, when known.
  final double? filmAspect;

  /// While [lifted]: how much of the foot of THIS room the bottom bar covers. Less than the
  /// whole bar when the room ends above the screen's bottom edge (the picture over the
  /// subtitle sheet), where the bar is partly or wholly somewhere else.
  final double bottomBar;

  /// See [kSubtitleMinSize]. A small still (the Settings preview) passes 0 to keep the
  /// text in proportion to its frame.
  final double minSize;

  /// The room kept free each side of the text.
  final double sideMargin;

  const SubtitleCueView({
    super.key,
    required this.cue,
    this.scale = 1,
    this.look = SubtitleLook.outline,
    this.placement = SubtitlePlacement.bottom,
    this.tint = SubtitleTint.white,
    this.lifted = false,
    this.filmAspect,
    this.bottomBar = kSubtitleBottomBar,
    this.minSize = kSubtitleMinSize,
    this.sideMargin = kSubtitleSideMargin,
  });

  /// As [settings] say.
  SubtitleCueView.of(
    Settings settings, {
    super.key,
    required this.cue,
    this.lifted = false,
    this.filmAspect,
    this.bottomBar = kSubtitleBottomBar,
    this.minSize = kSubtitleMinSize,
    this.sideMargin = kSubtitleSideMargin,
  }) : scale = settings.subtitleScale,
       look = settings.subtitleLook,
       placement = settings.subtitlePlacement,
       tint = settings.subtitleTint;

  /// [lines] as one paragraph: a line break between lines, a span for every run that is
  /// italic or bold.
  static TextSpan spanOf(List<SubtitleLine> lines) => TextSpan(
    children: [
      for (final (i, line) in lines.indexed) ...[
        if (i > 0) const TextSpan(text: '\n'),
        for (final run in line.runs)
          TextSpan(
            text: run.text,
            style: run.italic || run.bold
                ? TextStyle(
                    fontStyle: run.italic ? FontStyle.italic : null,
                    fontWeight: run.bold ? FontWeight.w700 : null,
                  )
                : null,
          ),
      ],
    ],
  );

  Widget _block(List<SubtitleLine> lines, double size) {
    final span = spanOf(lines);
    final base = TextStyle(
      fontFamily: Tokens.fontSubtitle,
      fontSize: size,
      height: 1.25,
      fontWeight: FontWeight.w500,
    );
    final fill = Text.rich(
      span,
      textAlign: TextAlign.center,
      style: base.copyWith(color: _tintOf(tint)),
    );
    if (look == SubtitleLook.box) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xC0000000),
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: size * 0.4, vertical: size * 0.12),
          child: fill,
        ),
      );
    }
    // Both are laid out alike (a stroke does not change where a letter goes), so the fill
    // lands exactly on its outline. Round joins: a mitre grows spikes on M, W and 4.
    final stroke = Text.rich(
      span,
      textAlign: TextAlign.center,
      style: base.copyWith(
        foreground: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = size * kSubtitleOutline
          ..strokeJoin = StrokeJoin.round
          ..color = const Color(0xFF000000),
      ),
    );
    return Stack(
      alignment: Alignment.center,
      children: [
        ExcludeSemantics(child: stroke),
        fill,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (cue.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, c) {
        final box = Size(c.maxWidth, c.maxHeight);
        if (!box.isFinite || box.isEmpty) return const SizedBox.shrink();
        final film = pictureRectIn(box, filmAspect);
        final size = subtitleSizeFor(box, scale, minSize: minSize);
        final atTop = placement == SubtitlePlacement.top;
        final above = [...cue.top, if (atTop) ...cue.bottom];
        final below = atTop ? const <SubtitleLine>[] : cue.bottom;

        // From the room's top edge to the top lines, and from its bottom edge to the others.
        var top = film.top + film.height * 0.06;
        var bottom =
            box.height -
            film.bottom +
            film.height * (placement == SubtitlePlacement.lowerThird ? 0.2 : 0.05);
        if (lifted) {
          top = math.max(top, _kTopBar);
          if (bottomBar > 0) bottom = math.max(bottom, bottomBar + size);
        }
        final sides = EdgeInsets.symmetric(horizontal: sideMargin);
        return IgnorePointer(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (above.isNotEmpty)
                AnimatedPadding(
                  duration: Tokens.durBase,
                  curve: Tokens.easeOut,
                  padding: sides.copyWith(top: top),
                  child: Align(alignment: Alignment.topCenter, child: _block(above, size)),
                ),
              if (below.isNotEmpty)
                AnimatedPadding(
                  duration: Tokens.durBase,
                  curve: Tokens.easeOut,
                  padding: sides.copyWith(bottom: bottom),
                  child: Align(alignment: Alignment.bottomCenter, child: _block(below, size)),
                ),
            ],
          ),
        );
      },
    );
  }
}

class SystemFontSubtitles extends StatefulWidget {
  final PlayerEngine engine;
  final Settings settings;

  /// Lift the text while the transport bar is showing, so it never sits under the controls.
  final bool lifted;

  /// See [SubtitleCueView.minSize] and [SubtitleCueView.sideMargin]: the full-screen player
  /// leaves both alone, the picture-in-picture window asks for the small room's.
  final double minSize;
  final double sideMargin;
  const SystemFontSubtitles({
    super.key,
    required this.engine,
    required this.settings,
    this.lifted = false,
    this.minSize = kSubtitleMinSize,
    this.sideMargin = kSubtitleSideMargin,
  });

  @override
  State<SystemFontSubtitles> createState() => _SystemFontSubtitlesState();
}

class _SystemFontSubtitlesState extends State<SystemFontSubtitles> {
  StreamSubscription<SubtitleCue>? _sub;
  SubtitleCue _cue = SubtitleCue.empty;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(SystemFontSubtitles old) {
    super.didUpdateWidget(old);
    // The next film has its own player: the last line of the old one must not stay up.
    if (old.engine != widget.engine) _listen();
  }

  void _listen() {
    unawaited(_sub?.cancel());
    final e = widget.engine;
    _cue = e.subtitleCue;
    _sub = e.subtitleCues.listen((cue) {
      if (mounted) setState(() => _cue = cue);
    });
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_cue.isEmpty) return const SizedBox.shrink();
    final film = widget.engine.snapshot;
    final aspect = film.width > 0 && film.height > 0 ? film.width / film.height : null;
    final cue = _cue;
    // The picture gives up part of the room while the subtitle panel or the timing rule is
    // open, and the line belongs to the picture. Whoever mounts this may already have laid
    // it out in what is left: only the part of the inset it has NOT been given is taken
    // here, so the line is in the picture's room either way.
    return Consumer(
      builder: (context, ref, _) {
        final inset = ref.watch(pictureInsetProvider);
        final room = MediaQuery.sizeOf(context);
        return LayoutBuilder(
          builder: (context, c) {
            final givenRight = math.max(room.width - c.maxWidth, 0.0);
            final givenBottom = math.max(room.height - c.maxHeight, 0.0);
            return AnimatedPadding(
              duration: Tokens.durBase,
              curve: Tokens.easeOut,
              padding: EdgeInsets.only(
                right: math.max(inset.right - givenRight, 0),
                bottom: math.max(inset.bottom - givenBottom, 0),
              ),
              child: SubtitleCueView.of(
                widget.settings,
                cue: cue,
                lifted: widget.lifted,
                filmAspect: aspect,
                minSize: widget.minSize,
                sideMargin: widget.sideMargin,
                // A room that ends above the foot of the screen is that much clear of the bar.
                bottomBar: math.max(kSubtitleBottomBar - math.max(inset.bottom, givenBottom), 0),
              ),
            );
          },
        );
      },
    );
  }
}
