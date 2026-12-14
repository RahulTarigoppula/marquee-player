// The Lobby's hero: the film played last, led by its own picture at full strength, with the
// title, where you are in it and one tungsten action (Resume, Play, or the next episode).
//
// Three shapes by night. A desktop window and a phone on its side: the picture fills the hero
// from the right edge, 16:9, the room's colour washes in from the left under the words, and
// the top bar lies over it. A phone upright: the picture is the full width under the bar and
// the tabs, and the title stands on its lower third. By day there is no wash at all: the
// picture hangs framed on the cream wall with the words beside it (or under it on a phone).
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../engine/episode.dart';
import '../../engine/models/media.dart';
import '../../engine/sentences.dart';
import '../../state/library.dart';
import '../../theme/house.dart';
import '../../theme/tokens.dart';
import '../components/kit.dart';
import '../components/primitives.dart';
import 'film_card.dart';
import 'lobby_actions.dart';

/// Where the hero's picture is in the tree (one hero at a time): tests and the opening flight
/// find it here.
const heroPictureKey = ValueKey('hero-picture');

/// The narrowest the hero's words are ever set beside its picture.
const double _kWordsMin = 280;

class LobbyHero extends StatelessWidget {
  /// The film played last.
  final LobbyCard card;

  /// Set when [card] is finished and its folder has more: the hero offers that video instead.
  final NextUp? next;
  final bool wide;

  /// A phone held sideways: small type, close gaps and the resume line sharing a row with the
  /// details, so Resume is on screen without scrolling.
  final bool short;
  final double minHeight;

  /// The top bar (and the tabs).
  final Widget top;

  /// The main button was pressed. The rectangle is where the picture is on screen, for the
  /// opening flight (null when it cannot be told).
  final ValueChanged<Rect?> onPlay;
  final ValueChanged<Offset> onMenu;

  /// The main button takes the keyboard when Home appears (desktop): Enter starts the film.
  final bool autofocus;
  const LobbyHero({
    super.key,
    required this.card,
    this.next,
    required this.wide,
    this.short = false,
    required this.minHeight,
    required this.top,
    required this.onPlay,
    required this.onMenu,
    this.autofocus = false,
  });

  @override
  Widget build(BuildContext context) {
    final h = House.of(context);
    final side = wide ? Tokens.space8 : Tokens.marginPhone;
    final beside = wide || short;
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        if (h.matinee) return _framed(context, width, side, beside);
        return beside ? _washed(context, width, side) : _upright(context, width, side);
      },
    );
  }

  double get _titleSize => wide && !short ? Tokens.text4Xl : Tokens.text3Xl;

  /// The film (or the next video) as the picture draws it. [width] is its drawn width.
  Widget _picture(double width) {
    final up = next;
    return FilmPicture(
      card: up == null ? card : up.known,
      item: up?.next,
      width: width,
      hero: true,
      // While a frame that exists is decoded the room shows, not a title card that would
      // flash by; a film with no frame at all has its title card, at this size.
      loading: const SizedBox.expand(),
      fallback: TitleCard(
        card: card,
        title: up == null ? cardShowTitle(card) : _title,
        fontSize: _titleSize,
      ),
    );
  }

  String get _title {
    final up = next;
    if (up == null) return cardShowTitle(card);
    return withoutEpisodeTag(libraryTitle(up.next.name), episodeTag(up.next.name));
  }

  /// `S02E03 · CONTINUE WATCHING`: the episode (unless the title already says it) and what the
  /// button under it will do, in two or three words.
  String get _label {
    final up = next;
    final name = up == null ? card.displayName : up.next.name;
    final tag = episodeTag(name);
    final what = up != null
        ? (tag == null ? 'UP NEXT' : 'NEXT EPISODE')
        : (isInProgress(card) ? 'CONTINUE WATCHING' : (card.finished ? 'WATCHED' : 'LAST PLAYED'));
    return [if (tag != null && !_title.toUpperCase().contains(tag)) tag, what].join(' · ');
  }

  // ───────────────────────────── night ─────────────────────────────

  /// Desktop and a phone on its side: the picture from the right edge, the words bottom-left.
  Widget _washed(BuildContext context, double width, double side) {
    final p = House.paletteOf(context);
    // The words keep to the part of the hero where the wash is still strong: 35 % of the
    // width, or what a button needs when that is less.
    final wordsMax = math.max(_kWordsMin, width * 0.35 - side);
    final solid = ((side + wordsMax) / width).clamp(0.35, 0.6);
    return Stack(
      children: [
        Positioned.fill(
          child: LayoutBuilder(
            builder: (context, box) {
              final height = box.maxHeight;
              final stillW = math.min(width, height * 16 / 9);
              return Stack(
                fit: StackFit.expand,
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: SizedBox(
                      key: heroPictureKey,
                      width: stillW,
                      height: height,
                      child: ExcludeSemantics(child: _picture(stillW)),
                    ),
                  ),
                  IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [p.bg, p.bg.withValues(alpha: 0.7), p.bg.withValues(alpha: 0)],
                          stops: [0, solid, solid + 0.25],
                        ),
                      ),
                    ),
                  ),
                  // Under the top bar, so its words and buttons read on a bright picture.
                  Align(
                    alignment: Alignment.topCenter,
                    child: IgnorePointer(
                      child: SizedBox(
                        height: math.min(height, short ? 104 : 184),
                        width: double.infinity,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                p.bg.withValues(alpha: 0.9),
                                p.bg.withValues(alpha: 0.6),
                                p.bg.withValues(alpha: 0),
                              ],
                              stops: const [0, 0.55, 1],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Into the room below. The last rows are the room's own colour, so a hero
                  // that ends between two rows of pixels shows no edge.
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: IgnorePointer(
                      child: SizedBox(
                        height: math.min(height, short ? 64 : 96),
                        width: double.infinity,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [p.bg.withValues(alpha: 0), p.bg],
                              stops: const [0, 0.96],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              top,
              Padding(
                padding: EdgeInsets.fromLTRB(
                  side,
                  short ? Tokens.space2 : Tokens.space6,
                  side,
                  short ? Tokens.space4 : Tokens.space7,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: wordsMax),
                    child: _words(context),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// A phone upright: the bar, then the picture edge to edge, the title on its lower third.
  Widget _upright(BuildContext context, double width, double side) {
    final p = House.paletteOf(context);
    final stillH = (width * 9 / 16).roundToDouble();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        top,
        Stack(
          children: [
            Positioned(
              key: heroPictureKey,
              left: 0,
              top: 0,
              right: 0,
              height: stillH,
              child: ExcludeSemantics(child: _picture(width)),
            ),
            // From clear at a third of the way down to the room's colour at the foot: strong
            // already where the words begin.
            Positioned(
              left: 0,
              top: 0,
              right: 0,
              height: stillH + 1,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [p.bg.withValues(alpha: 0), p.bg.withValues(alpha: 0.8), p.bg],
                      stops: const [0.34, 0.66, 0.97],
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                side,
                (stillH * 0.66).roundToDouble(),
                side,
                Tokens.space5,
              ),
              child: _words(context, fill: true),
            ),
          ],
        ),
      ],
    );
  }

  // ───────────────────────────── day ─────────────────────────────

  /// By day: a framed picture on the wall. No wash, no fade.
  Widget _framed(BuildContext context, double width, double side, bool beside) {
    final h = House.of(context);
    Widget frame(double w) => Container(
      key: heroPictureKey,
      width: w,
      height: (w * 9 / 16).roundToDouble(),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Tokens.radiusLg),
        border: Border.all(color: h.palette.border),
        boxShadow: h.shadow2,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(Tokens.radiusLg - 1),
        child: ExcludeSemantics(child: _picture(w)),
      ),
    );
    if (!beside) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          top,
          Padding(
            padding: EdgeInsets.fromLTRB(side, Tokens.space2, side, Tokens.space5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                frame(width - side * 2),
                const SizedBox(height: Tokens.space4),
                _words(context, fill: true),
              ],
            ),
          ),
        ],
      );
    }
    final gap = short ? Tokens.space6 : Tokens.space8;
    // As tall as the hero allows under the bar, as wide as leaves the words their room.
    final tallest = (minHeight - (short ? 80 : 180)).clamp(140.0, 520.0);
    final widest = math.max(160.0, width - side * 2 - gap - (short ? _kWordsMin : 300));
    final pictureW = math.min(tallest * 16 / 9, widest).roundToDouble();
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          top,
          Padding(
            padding: EdgeInsets.fromLTRB(
              side,
              short ? Tokens.space2 : Tokens.space4,
              side,
              short ? Tokens.space4 : Tokens.space7,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: _words(context)),
                SizedBox(width: gap),
                frame(pictureW),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────── the words ─────────────────────────────

  /// The label, the title, what is known, the resume line and the buttons. [fill]: the main
  /// button takes the full width (a phone upright).
  Widget _words(BuildContext context, {bool fill = false}) {
    final p = House.paletteOf(context);
    final up = next;
    final film = up == null ? card : up.known;
    final resume = film == null ? null : resumeMs(film);
    final length = up == null ? card.durationMs : (up.next.durationMs ?? up.known?.durationMs);
    final subtitles = up == null ? card.subtitleLanguage : up.known?.subtitleLanguage;
    // What helps choose tonight's film, in words. The file's format and a remembered subtitle
    // offset are in Details.
    final details = [
      if (up == null && card.year != null) '${card.year}',
      if (length != null && length > 0) runtimeText(length),
      if (subtitles != null) '${languageName(subtitles)} subtitles',
    ].join('  ·  ');
    final left = length == null || resume == null ? null : length - resume;
    final gap = short ? Tokens.space2 : Tokens.space3;
    final fullTitle = up == null ? cardTitle(card) : libraryTitle(up.next.name);
    final nextTag = up == null ? null : episodeTag(up.next.name);

    final detailsLine = details.isEmpty
        ? null
        : Text(details, style: Txt.body(Tokens.textSm, p.inkMuted, weight: FontWeight.w500));
    final resumeLine = resume == null || film == null
        ? null
        : ConstrainedBox(
            constraints: BoxConstraints(maxWidth: short ? 260 : 360),
            child: Row(
              children: [
                Expanded(child: ProgressLine(fraction: film.resumeFraction)),
                if (left != null) ...[
                  const SizedBox(width: Tokens.space3),
                  Text('${runtimeText(left)} left', style: Txt.mono(Tokens.textXs, p.inkMuted)),
                ],
              ],
            ),
          );
    final play = Builder(
      builder: (context) => HouseButton(
        key: const ValueKey('hero-play'),
        label: resume != null
            ? 'Resume ${clockText(resume)}'
            : up != null
            ? (nextTag == null ? 'Play next' : 'Play $nextTag')
            : (card.finished ? 'Play again' : 'Play'),
        semanticLabel: resume != null
            ? 'Resume $fullTitle from ${clockText(resume)}'
            : 'Play $fullTitle',
        icon: 'play',
        kind: ButtonKind.primary,
        large: true,
        // Always able to shorten its words: beside the picture it is as wide as they are
        // (see below), and no wider than the room it has.
        expand: true,
        autofocus: autofocus,
        onPressed: () => onPlay(_pictureRect(context)),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          label: '$fullTitle, ${_label.toLowerCase()}',
          excludeSemantics: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_label, style: Txt.label(p.accent)),
              const SizedBox(height: Tokens.space1),
              Text(
                _title.toUpperCase(),
                key: const ValueKey('hero-title'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Txt.display(_titleSize, p.ink),
              ),
            ],
          ),
        ),
        if (up != null) ...[
          SizedBox(height: gap),
          Text(
            'You finished ${nextAfterText(up)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Txt.body(Tokens.textSm, p.ink, weight: FontWeight.w500),
          ),
        ],
        if (short) ...[
          if (detailsLine != null || resumeLine != null) ...[
            SizedBox(height: gap),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: Tokens.space4,
              runSpacing: Tokens.space2,
              children: [?detailsLine, ?resumeLine],
            ),
          ],
        ] else ...[
          if (detailsLine != null) ...[SizedBox(height: gap), detailsLine],
          if (resumeLine != null) ...[SizedBox(height: gap), resumeLine],
        ],
        SizedBox(height: short ? Tokens.space3 : Tokens.space5),
        Row(
          mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
          children: [
            if (fill) Expanded(child: play) else Flexible(child: IntrinsicWidth(child: play)),
            const SizedBox(width: Tokens.space3),
            Builder(
              builder: (context) => _MoreButton(
                label: 'More options for $fullTitle',
                onTap: () {
                  final box = context.findRenderObject()! as RenderBox;
                  onMenu(box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                },
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Where this hero's picture is on screen: found from the button, so no key has to be owned.
Rect? _pictureRect(BuildContext from) {
  Rect? found;
  void look(Element e) {
    if (found != null) return;
    if (e.widget.key == heroPictureKey) {
      final box = e.renderObject;
      if (box is RenderBox && box.attached && box.hasSize) {
        found = box.localToGlobal(Offset.zero) & box.size;
      }
      return;
    }
    e.visitChildElements(look);
  }

  from.visitAncestorElements((e) {
    if (e.widget is! LobbyHero) return true;
    e.visitChildElements(look);
    return false;
  });
  return found;
}

/// A square secondary button for the hero's ⋮ — the same height as the large Resume.
class _MoreButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _MoreButton({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    return Pressable(
      label: label,
      tooltip: 'More',
      onTap: onTap,
      builder: (context, s) => AnimatedContainer(
        duration: Tokens.durFast,
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: s.pressed
              ? p.ink.withValues(alpha: 0.16)
              : p.ink.withValues(alpha: s.hovered ? 0.11 : 0.06),
          borderRadius: BorderRadius.circular(Tokens.radiusMd),
          border: Border.all(color: s.hovered ? p.inkFaint : p.borderStrong),
        ),
        child: Center(child: LucideIcon('ellipsis-vertical', color: p.ink, size: 20)),
      ),
    );
  }
}
