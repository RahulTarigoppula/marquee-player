// A film in the Lobby: a 16:9 frame from the film (or a title card until one is grabbed), the
// title, plain meta, the resume line and a tag or two in plain words. Hover lifts it; right
// click, long press or the ⋮ button opens its menu.
//
// Also here: the picture itself ([FilmPicture]), which Home's main picture draws too. It finds
// the frame (the one grabbed while the film played, else the device library's), decodes it at
// the size it is drawn, and lets it arrive over the title card instead of cutting to it.
import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../engine/episode.dart';
import '../../engine/models/media.dart';
import '../../engine/sentences.dart';
import '../../state/library.dart';
import '../../state/thumbnails.dart';
import '../../theme/house.dart';
import '../../theme/tokens.dart';
import '../components/kit.dart';
import '../components/primitives.dart';
import 'lobby_actions.dart';

/// Height of everything under the 16:9 frame (title, meta, tags) at the usual text size. Rows
/// that lay cards out ask [cardTextHeight], which follows the reader's text size.
const double kCardTextHeight = 86;

/// Height of everything under a card's 16:9 frame at the reader's text size, so a row can size
/// itself before it lays a card out: the title, the meta line and the tag strip all grow with
/// the text, and none of them is cut.
double cardTextHeight(BuildContext context) {
  final t = MediaQuery.textScalerOf(context);
  return 10 + t.scale(24) + 2 + t.scale(16) + Tokens.space2 + _tagHeight(t) + 4;
}

double _tagHeight(TextScaler t) => t.scale(18) + 4;

/// One card width for each shape of Home, for both of its rows.
double homeCardWidth({required bool wide}) => wide ? 280 : 236;

/// A frame arrives over the title card in this long.
const Duration kFrameArrives = Tokens.durBase;

/// The file of the picture Home draws for a film right now: the frame grabbed while [card]
/// played, else the device library's frame of [item], else null. Read once (a tap), never
/// watched: [FilmPicture] is what draws it.
File? filmFrameFile(WidgetRef ref, {LobbyCard? card, LibraryItem? item}) {
  if (card != null && ref.read(thumbnailIndexProvider).contains(card.id)) {
    final dir = ref.read(thumbnailDirProvider).value;
    if (dir != null) return File(thumbnailPath(dir, card.id));
  }
  if (item != null) {
    final key = ref.read(libraryThumbsProvider).frameKey(item);
    final dir = ref.read(libraryThumbDirProvider).value;
    if (key != null && dir != null) return File(libraryThumbPath(dir, key));
  }
  return null;
}

/// A film's picture: the frame grabbed while [card] played, else the device library's frame
/// of [item], else [fallback]. Give at least one of the two.
///
/// [width] is how wide it is drawn, in logical pixels: the frame is decoded for that width on
/// this screen and no wider. [hero] lifts the cap from a card's 640 px to Home's main
/// picture's 1920. The frame fades in over what was there ([loading], else [fallback]) unless
/// it was already decoded, when it is simply there.
class FilmPicture extends ConsumerStatefulWidget {
  final LobbyCard? card;
  final LibraryItem? item;
  final Widget fallback;

  /// Shown while a frame that exists is being decoded. Null: [fallback].
  final Widget? loading;
  final BoxFit fit;
  final Alignment alignment;
  final double? width;
  final bool hero;
  final bool fade;
  const FilmPicture({
    super.key,
    this.card,
    this.item,
    required this.fallback,
    this.loading,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.width,
    this.hero = false,
    this.fade = true,
  }) : assert(card != null || item != null, 'a picture of nothing');

  @override
  ConsumerState<FilmPicture> createState() => _FilmPictureState();
}

class _FilmPictureState extends ConsumerState<FilmPicture> {
  bool _asked = false;

  /// Kept so dispose can withdraw the request (`ref` must not be used while unmounting).
  LibraryThumbRequests? _queue;

  @override
  void didUpdateWidget(FilmPicture old) {
    super.didUpdateWidget(old);
    final was = old.item, now = widget.item;
    if (was != null && (now == null || !was.sameFileAs(now))) {
      _queue?.cancel(was);
      _asked = false;
    }
  }

  @override
  void dispose() {
    final item = widget.item;
    if (item != null) _queue?.cancel(item);
    super.dispose();
  }

  /// Asks the device library for a frame it does not have. Never from inside build: the
  /// request reads other providers and starts work.
  void _ask(LibraryItem item) {
    if (_asked) return;
    _asked = true;
    scheduleMicrotask(() {
      if (!mounted) return;
      final queue = ref.read(libraryThumbQueueProvider);
      _queue = queue;
      queue.request(item);
    });
  }

  /// No disk access here (hover rebuilds this): the indexes know which frames exist.
  File? _file() {
    final card = widget.card;
    if (card != null) {
      final has = ref.watch(thumbnailIndexProvider.select((ids) => ids.contains(card.id)));
      ref.watch(thumbnailEpochProvider); // a fresh grab replaces the frame (same file name)
      final dir = ref.watch(thumbnailDirProvider).value;
      if (has && dir != null) return File(thumbnailPath(dir, card.id));
    }
    final item = widget.item;
    if (item == null) return null;
    final key = ref.watch(libraryThumbsProvider.select((t) => t.frameKey(item)));
    // Asked for even while an older, smaller frame is showing: the new one replaces it.
    if (ref.watch(libraryThumbsProvider.select((t) => t.wants(thumbKey(item))))) _ask(item);
    final dir = ref.watch(libraryThumbDirProvider).value;
    return key == null || dir == null ? null : File(libraryThumbPath(dir, key));
  }

  @override
  Widget build(BuildContext context) {
    final file = _file();
    if (file == null) return widget.fallback;
    final reduced = House.of(context).reducedMotion;
    final drawn = widget.width;
    final physical = drawn == null ? null : drawn * MediaQuery.devicePixelRatioOf(context);
    final under = widget.loading ?? widget.fallback;
    return Image(
      image: widget.hero && physical != null
          ? heroImage(file, physical)
          : thumbnailImage(file, width: physical),
      fit: widget.fit,
      alignment: widget.alignment,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      frameBuilder: (context, child, frame, sync) {
        if (sync || !widget.fade) return frame == null && !sync ? under : child;
        return _Arrive(
          arrived: frame != null,
          duration: reduced ? Duration.zero : kFrameArrives,
          under: under,
          child: child,
        );
      },
      errorBuilder: (context, error, stack) => widget.fallback,
    );
  }
}

/// [child] fading in over [under] once [arrived]; [under] is dropped when the fade is done, so
/// a card at rest paints one picture, not two.
class _Arrive extends StatefulWidget {
  final bool arrived;
  final Duration duration;
  final Widget under;
  final Widget child;
  const _Arrive({
    required this.arrived,
    required this.duration,
    required this.under,
    required this.child,
  });

  @override
  State<_Arrive> createState() => _ArriveState();
}

class _ArriveState extends State<_Arrive> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: widget.arrived ? 1 : 0,
  )..addStatusListener(_onStatus);
  late final Animation<double> _fade = CurvedAnimation(parent: _c, curve: Tokens.easeOut);

  void _onStatus(AnimationStatus s) {
    if (s == AnimationStatus.completed && mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_Arrive old) {
    super.didUpdateWidget(old);
    if (widget.arrived && !old.arrived) {
      if (widget.duration == Duration.zero) {
        _c.value = 1;
      } else {
        _c.forward();
      }
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_c.isCompleted) return widget.child;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.under,
        FadeTransition(opacity: _fade, child: widget.child),
      ],
    );
  }
}

/// The frame grabbed from the film, or [fallback] while there is none (never played long
/// enough, a stream, the folder still loading, or a decode error). [width] is the width it is
/// drawn at (logical pixels), so it is decoded no larger than it is shown.
class FilmFrame extends StatelessWidget {
  final LobbyCard card;
  final Widget fallback;
  final BoxFit fit;
  final double? width;

  /// Whether the frame fades in over [fallback] (it does not when it was decoded already).
  final bool fade;
  const FilmFrame({
    super.key,
    required this.card,
    required this.fallback,
    this.fit = BoxFit.cover,
    this.width,
    this.fade = true,
  });

  @override
  Widget build(BuildContext context) =>
      FilmPicture(card: card, fallback: fallback, fit: fit, width: width, fade: fade);
}

/// The title card shown before a frame exists: a warm velvet ground tinted per film, and the
/// title set like a film's own opening card.
class TitleCard extends StatelessWidget {
  final LobbyCard card;
  final double fontSize;

  /// The words on it, when they are not the card's own title (a video that was never played
  /// has no card of its own: Home draws it over the film that came before it).
  final String? title;
  const TitleCard({super.key, required this.card, this.fontSize = Tokens.textXl, this.title});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final tints = [p.skyDusk, p.skyDawn, p.skyDay, p.accent2];
    final tint = tints[card.id.abs() % tints.length];
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(p.surface, tint, 0.45)!, p.bgElevated],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(Tokens.space4),
        child: Center(
          child: Text(
            (title ?? cardTitle(card)).toUpperCase(),
            maxLines: 3,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: Txt.display(fontSize, p.ink.withValues(alpha: 0.82), weight: FontWeight.w700),
          ),
        ),
      ),
    );
  }
}

/// `1949 · 1h 44m`, or `1h 02m left` for a film in progress. The file's format is not here:
/// nobody chooses a film by it, and it stays in Details.
String cardMeta(LobbyCard c) {
  final left = c.durationMs == null || !isInProgress(c)
      ? null
      : (c.durationMs! * (1 - c.resumeFraction)).round();
  return [
    if (left != null)
      '${runtimeText(left)} left'
    else ...[
      if (c.year != null) '${c.year}',
      if (c.durationMs != null) runtimeText(c.durationMs!),
    ],
  ].join(' · ');
}

/// What a screen reader says for a card.
String cardSpoken(LobbyCard c) {
  final parts = <String>[
    cardTitle(c),
    if (c.year != null) '${c.year}',
    if (isInProgress(c)) '${(c.resumeFraction * 100).round()} percent watched',
    if (c.finished) 'watched',
    if (c.subtitleLanguage != null) '${languageName(c.subtitleLanguage!)} subtitles',
  ];
  return parts.join(', ');
}

/// A card's small tag (`WATCHED`, `NEXT`, `Hindi subtitles ✓`). As tall as its words at the
/// reader's text size, so large text is never cut in half; in a tight spot the words shorten
/// with an ellipsis.
class CardTag extends StatelessWidget {
  final String text;
  final String? icon;
  final Color? color;

  /// Filled with its colour instead of washed with it: the one tag that is an offer (`NEXT`).
  final bool solid;
  const CardTag(this.text, {super.key, this.icon, this.color, this.solid = false});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final c = color ?? p.inkMuted;
    final ink = solid ? p.accentInk : c;
    final t = MediaQuery.textScalerOf(context);
    return Container(
      height: _tagHeight(t),
      padding: const EdgeInsets.symmetric(horizontal: Tokens.space2),
      decoration: BoxDecoration(
        color: solid ? c : c.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
        border: Border.all(color: solid ? c : c.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: Txt.body(
                Tokens.textXs,
                ink,
                weight: solid ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
          if (icon != null) ...[
            const SizedBox(width: 3),
            LucideIcon(icon!, color: ink, size: t.scale(12)),
          ],
        ],
      ),
    );
  }
}

/// The small tags under a card: WATCHED, and the subtitles it has, by the language's name with
/// a tick ("Hindi subtitles ✓": a code like HI also means "hearing impaired" elsewhere).
/// WATCHED comes first: on a narrow card only the first tag fits, and for a film that is over
/// that is the one worth reading.
List<Widget> cardTags(BuildContext context, LobbyCard c) {
  final p = House.paletteOf(context);
  return [
    if (c.finished) CardTag('WATCHED', color: p.inkMuted),
    if (c.subtitleLanguage != null)
      CardTag('${languageName(c.subtitleLanguage!)} subtitles', icon: 'check', color: p.success),
  ];
}

/// A film that has been played, as a card.
class FilmCard extends StatelessWidget {
  final LobbyCard card;
  final double width;
  final VoidCallback onOpen;
  final ValueChanged<Offset> onMenu;

  /// Called instead of [onOpen] when given, with where the card's picture is on screen (for
  /// the opening flight; null when it cannot be told).
  final ValueChanged<Rect?>? onOpenFrom;
  const FilmCard({
    super.key,
    required this.card,
    required this.width,
    required this.onOpen,
    required this.onMenu,
    this.onOpenFrom,
  });

  double get height => width * 9 / 16 + kCardTextHeight;

  @override
  Widget build(BuildContext context) => _Card(
    width: width,
    spoken: cardSpoken(card),
    title: cardTitle(card),
    meta: cardMeta(card),
    tags: cardTags(context, card),
    progress: card.finished ? 1 : (isInProgress(card) ? card.resumeFraction : null),
    moreKey: ValueKey('card-more-${card.id}'),
    picture: FilmPicture(
      card: card,
      width: width,
      fallback: TitleCard(card: card, fontSize: width >= 240 ? Tokens.textXl : Tokens.textLg),
    ),
    onOpen: onOpenFrom ?? (_) => onOpen(),
    onMenu: onMenu,
  );
}

/// The video that follows one that was finished, as a card in Continue watching: the same
/// card, tagged NEXT, with the line "After S02E03" where a played film says how much is left.
class NextFilmCard extends StatelessWidget {
  final NextUp up;
  final double width;
  final ValueChanged<Rect?> onOpen;
  final ValueChanged<Offset> onMenu;
  const NextFilmCard({
    super.key,
    required this.up,
    required this.width,
    required this.onOpen,
    required this.onMenu,
  });

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final title = libraryTitle(up.next.name);
    final length = up.next.durationMs;
    return _Card(
      width: width,
      spoken: '$title, next after ${cardTitle(up.finished)}',
      title: title,
      meta: [
        'After ${nextAfterText(up)}',
        if (length != null && length > 0) runtimeText(length),
      ].join(' · '),
      tags: [CardTag('NEXT', color: p.accent, solid: true)],
      progress: null,
      moreKey: ValueKey('next-more-${up.next.locator}'),
      picture: FilmPicture(
        card: up.known,
        item: up.next,
        width: width,
        fallback: TitleCard(
          card: up.finished,
          title: title,
          fontSize: width >= 240 ? Tokens.textXl : Tokens.textLg,
        ),
      ),
      onOpen: onOpen,
      onMenu: onMenu,
    );
  }
}

/// What was finished, as briefly as it can be said: the episode (`S02E03`) when the file names
/// one, else the film's title.
String nextAfterText(NextUp up) => episodeTag(up.finished.displayName) ?? cardTitle(up.finished);

class _Card extends StatefulWidget {
  final double width;
  final String spoken;
  final String title;
  final String meta;
  final List<Widget> tags;

  /// The resume line on the picture (1 for a film that is over); null for none.
  final double? progress;
  final Key moreKey;
  final Widget picture;
  final ValueChanged<Rect?> onOpen;
  final ValueChanged<Offset> onMenu;
  const _Card({
    required this.width,
    required this.spoken,
    required this.title,
    required this.meta,
    required this.tags,
    required this.progress,
    required this.moreKey,
    required this.picture,
    required this.onOpen,
    required this.onMenu,
  });

  @override
  State<_Card> createState() => _CardState();
}

class _CardState extends State<_Card> {
  /// On the picture, so the opening flight can start from exactly where it is.
  final _frame = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final h = House.of(context);
    final p = h.palette;
    final width = widget.width;
    final thumbH = width * 9 / 16;
    final scaler = MediaQuery.textScalerOf(context);
    final quick = h.reducedMotion ? Duration.zero : Tokens.durBase;
    Offset centre() {
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return Offset.zero;
      return box.localToGlobal(Offset(box.size.width / 2, thumbH / 2));
    }

    return SizedBox(
      width: width,
      height: thumbH + cardTextHeight(context),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Pressable(
            label: widget.spoken,
            hint: 'Plays the video',
            onTap: () => widget.onOpen(globalRectOf(_frame)),
            onLongPress: () => widget.onMenu(centre()),
            onContextMenu: widget.onMenu,
            radius: Tokens.radiusLg,
            builder: (context, s) => AnimatedScale(
              duration: quick,
              curve: Tokens.easeOut,
              scale: s.pressed ? 0.98 : 1,
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AnimatedContainer(
                      key: _frame,
                      duration: quick,
                      curve: Tokens.easeOut,
                      height: thumbH,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(Tokens.radiusLg),
                        border: Border.all(
                          color: s.lit ? p.accent.withValues(alpha: 0.7) : p.border,
                          width: s.lit ? 1.5 : 1,
                        ),
                        // A card casts a shadow in either light; only the dark room adds the
                        // lamp's glow to the one under the pointer.
                        boxShadow: s.lit
                            ? [
                                ...h.shadow2,
                                if (!h.matinee)
                                  BoxShadow(
                                    color: p.accent.withValues(alpha: 0.16),
                                    blurRadius: 24,
                                  ),
                              ]
                            : h.shadow1,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(Tokens.radiusLg - 1),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            AnimatedScale(
                              duration: h.reducedMotion ? Duration.zero : Tokens.durSlow,
                              curve: Tokens.easeOut,
                              scale: s.hovered ? 1.05 : 1,
                              child: widget.picture,
                            ),
                            // A floor shadow so the resume line reads on bright frames.
                            const DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [Color(0x00000000), Color(0x8C000000)],
                                  stops: [0.55, 1],
                                ),
                              ),
                            ),
                            AnimatedOpacity(
                              duration: Tokens.durFast,
                              opacity: s.lit ? 1 : 0,
                              child: Center(
                                child: Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: Tokens.auditorium.accent,
                                    boxShadow: [
                                      BoxShadow(
                                        color: Tokens.auditorium.accent.withValues(alpha: 0.45),
                                        blurRadius: 18,
                                      ),
                                    ],
                                  ),
                                  child: Center(
                                    child: LucideIcon(
                                      'play',
                                      color: Tokens.auditorium.accentInk,
                                      size: 20,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (widget.progress != null)
                              Positioned(
                                left: Tokens.space3,
                                right: Tokens.space3,
                                bottom: Tokens.space3,
                                child: ProgressLine(
                                  fraction: widget.progress!,
                                  color: Tokens.auditorium.accent,
                                  track: const Color(0x52FFFFFF),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    // Each line has the height the row reserved for it ([cardTextHeight]), at
                    // whatever size the reader's text is.
                    SizedBox(
                      height: scaler.scale(24),
                      child: Padding(
                        padding: const EdgeInsets.only(right: 40),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Txt.body(Tokens.textBase, p.ink, weight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    SizedBox(
                      height: scaler.scale(16),
                      child: Padding(
                        padding: const EdgeInsets.only(right: 40),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            widget.meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Txt.mono(Tokens.textXs, p.inkMuted),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: Tokens.space2),
                    SizedBox(
                      height: _tagHeight(scaler),
                      child: ClipRect(
                        child: Wrap(spacing: 6, runSpacing: 8, children: widget.tags),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            right: -6,
            top: thumbH + 2,
            child: Builder(
              builder: (context) => IconMark(
                key: widget.moreKey,
                icon: 'ellipsis-vertical',
                label: 'More options for ${widget.title}',
                showTooltip: false,
                onTap: () {
                  final box = context.findRenderObject()! as RenderBox;
                  widget.onMenu(box.localToGlobal(box.size.bottomLeft(Offset.zero)));
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
