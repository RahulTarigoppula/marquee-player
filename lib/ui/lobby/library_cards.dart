// The device library's cards: a video as a grid card (desktop, tablet, landscape) or a list row
// (portrait phone), and a folder likewise. Each shows a frame (the one grabbed while it played,
// else the device's own thumbnail, else a title card), what is known about the file, and where
// you are in it when the play history knows. A folder's picture is made of its first four
// videos, two by two, or a small stack of sheets while it has fewer frames than that.
import 'dart:async';
import 'dart:io' show File;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../engine/models/media.dart';
import '../../state/library.dart';
import '../../state/open_flight.dart';
import '../../state/thumbnails.dart';
import '../../theme/house.dart';
import '../../theme/tokens.dart';
import '../components/primitives.dart';
import 'library_actions.dart';
import 'lobby_actions.dart';

/// Height of the two text lines under a library card's frame, at the reader's text size (the
/// grid needs it before it lays a card out).
double libraryCardTextHeight(BuildContext context) =>
    Tokens.space3 + MediaQuery.textScalerOf(context).scale(46) + Tokens.space2;

/// A list row's frame (portrait phone).
const Size kLibraryRowThumb = Size(128, 72);

/// The reader's text is set larger than this times the usual: the marks on a picture (drawn
/// at a fixed size, with the picture) are then also said in the line of text beside it.
const double kLargeTextAbove = 1.3;

/// Whether the text here is larger than [kLargeTextAbove].
bool isLargeText(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(100) > kLargeTextAbove * 100 + 0.5;

/// A frame takes this long to come up through the title card it replaces.
const Duration kFrameArrives = Tokens.durBase;

// ───────────────────────────── frames ─────────────────────────────

/// The title card of a video with no frame yet: the title on a warm ground, tinted per title.
class LibraryTitleCard extends StatelessWidget {
  final String title;
  final double fontSize;
  const LibraryTitleCard({super.key, required this.title, this.fontSize = Tokens.textLg});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final tints = [p.skyDusk, p.skyDawn, p.skyDay, p.accent2];
    // Not String.hashCode: the tint must be the same on every run (and in every screenshot).
    final tint = tints[title.codeUnits.fold(0, (a, b) => a + b) % tints.length];
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color.lerp(p.surface, tint, 0.45)!, p.bgElevated],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(Tokens.space3),
        child: Center(
          child: Text(
            title.toUpperCase(),
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: Txt.display(fontSize, p.ink.withValues(alpha: 0.8), weight: FontWeight.w700),
          ),
        ),
      ),
    );
  }
}

/// No frame to show and no room for a title (a folder, or a list row whose title is right
/// beside it): a quiet mark on the same warm ground.
class _MarkGround extends StatelessWidget {
  final String icon;
  final double size;
  const _MarkGround(this.icon, {this.size = 32});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p.surface2, p.bgElevated],
        ),
      ),
      child: Center(
        child: LucideIcon(icon, color: p.inkFaint, size: size),
      ),
    );
  }
}

/// A library video's picture. In order: the frame grabbed while the film played (it shows
/// where you are), the device-library frame, [fallback]. A missing device frame is asked for
/// once per card, quietly, and comes up through the fallback when it is ready.
class LibraryThumb extends ConsumerWidget {
  final LibraryItem item;
  final LobbyCard? card;
  final Widget fallback;

  /// How wide the picture is drawn, in logical pixels: it is decoded for that width on this
  /// screen and no wider. Without it the frame is decoded at a card's full size.
  final double? width;

  /// Lays the floor shadow over a real frame (the marks on it need it). Off where nothing is
  /// written on the picture (one cell of a folder's four).
  final bool floor;
  const LibraryThumb({
    super.key,
    required this.item,
    required this.fallback,
    this.card,
    this.width,
    this.floor = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final w = width;
    final pixels = w == null ? null : w * MediaQuery.devicePixelRatioOf(context);
    final device = _DeviceFrame(item: item, fallback: fallback, pixels: pixels, floor: floor);
    final c = card;
    if (c == null) return device;
    // No disk access here: the index knows which films left a frame behind.
    final played = ref.watch(thumbnailIndexProvider.select((ids) => ids.contains(c.id)));
    final dir = ref.watch(thumbnailDirProvider).value;
    if (!played || dir == null) return device;
    ref.watch(thumbnailEpochProvider); // a fresh grab replaces the frame (same file name)
    return _ArrivingFrame(
      key: ValueKey('played-${c.id}'),
      image: thumbnailImage(File(thumbnailPath(dir, c.id)), width: pixels),
      fallback: device,
      floor: floor,
    );
  }
}

/// The file [LibraryThumb] draws for [item] right now, or null while it shows no frame: what
/// the opening flight carries from the card to the film.
File? libraryPictureFile(WidgetRef ref, LibraryItem item, LobbyCard? card) {
  if (card != null && ref.read(thumbnailIndexProvider).contains(card.id)) {
    final dir = ref.read(thumbnailDirProvider).value;
    if (dir != null) return File(thumbnailPath(dir, card.id));
  }
  final key = ref.read(libraryThumbsProvider).frameKey(item);
  final dir = ref.read(libraryThumbDirProvider).value;
  return key == null || dir == null ? null : File(libraryThumbPath(dir, key));
}

class _DeviceFrame extends ConsumerStatefulWidget {
  final LibraryItem item;
  final Widget fallback;

  /// The drawn width in physical pixels, when the card knows it.
  final double? pixels;
  final bool floor;
  const _DeviceFrame({
    required this.item,
    required this.fallback,
    required this.pixels,
    required this.floor,
  });

  @override
  ConsumerState<_DeviceFrame> createState() => _DeviceFrameState();
}

class _DeviceFrameState extends ConsumerState<_DeviceFrame> {
  bool _asked = false;

  /// Kept so dispose can withdraw the request (`ref` must not be used while unmounting).
  LibraryThumbRequests? _queue;

  @override
  void didUpdateWidget(_DeviceFrame old) {
    super.didUpdateWidget(old);
    if (!old.item.sameFileAs(widget.item)) {
      _queue?.cancel(old.item);
      _asked = false;
    }
  }

  @override
  void dispose() {
    // Scrolled away: the frames of what is on screen now come first.
    _queue?.cancel(widget.item);
    super.dispose();
  }

  /// Never from inside build: the request reads other providers and starts work.
  void _ask() {
    if (_asked) return;
    _asked = true;
    final item = widget.item;
    scheduleMicrotask(() {
      if (!mounted) return;
      final queue = ref.read(libraryThumbQueueProvider);
      _queue = queue;
      queue.request(item);
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    // No disk access here: the index knows which frames exist. The frame drawn may be the
    // one from before 2.3; the new one is still asked for, and takes its place when made.
    final key = ref.watch(libraryThumbsProvider.select((t) => t.frameKey(item)));
    final dir = ref.watch(libraryThumbDirProvider).value;
    if (ref.watch(libraryThumbsProvider.select((t) => t.wants(thumbKey(item))))) _ask();
    if (key == null || dir == null) return widget.fallback;
    return _ArrivingFrame(
      key: ValueKey('device-${item.locator}'),
      image: thumbnailImage(File(libraryThumbPath(dir, key)), width: widget.pixels),
      fallback: widget.fallback,
      floor: widget.floor,
    );
  }
}

/// A frame that comes up through [fallback] in [kFrameArrives] when it has been decoded. One
/// that is already in memory is simply there (scrolling back never fades anything in), and a
/// newer frame of the same video takes the older one's place without the title card between.
class _ArrivingFrame extends StatefulWidget {
  final ImageProvider image;
  final Widget fallback;
  final bool floor;
  const _ArrivingFrame({
    super.key,
    required this.image,
    required this.fallback,
    required this.floor,
  });

  @override
  State<_ArrivingFrame> createState() => _ArrivingFrameState();
}

class _ArrivingFrameState extends State<_ArrivingFrame> {
  /// A frame has been on screen: from then on the picture stays while another one loads.
  bool _shown = false;

  @override
  Widget build(BuildContext context) {
    final reduced = House.of(context).reducedMotion;
    return Image(
      image: widget.image,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      frameBuilder: (context, child, frame, sync) {
        if (frame != null || sync) _shown = true;
        final picture = widget.floor
            ? Stack(fit: StackFit.expand, children: [child, _floor])
            : child;
        return AnimatedSwitcher(
          duration: reduced ? Duration.zero : kFrameArrives,
          switchInCurve: Tokens.easeOut,
          switchOutCurve: Tokens.easeOut,
          layoutBuilder: (current, previous) =>
              Stack(fit: StackFit.expand, children: [...previous, ?current]),
          child: KeyedSubtree(key: ValueKey(_shown), child: _shown ? picture : widget.fallback),
        );
      },
      errorBuilder: (context, error, stack) => widget.fallback,
    );
  }
}

/// The lit, rounded 16:9 frame every library card draws its picture in.
class _Frame extends StatelessWidget {
  final PressState state;
  final double radius;
  final List<Widget> children;
  const _Frame({required this.state, required this.children, this.radius = Tokens.radiusLg});

  @override
  Widget build(BuildContext context) {
    final h = House.of(context);
    final p = h.palette;
    return AnimatedContainer(
      duration: h.reducedMotion ? Duration.zero : Tokens.durBase,
      curve: Tokens.easeOut,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: state.lit ? p.accent.withValues(alpha: 0.7) : p.border,
          width: state.lit ? 1.5 : 1,
        ),
        // By day too: a picture on a cream wall needs its shade to stand off it.
        boxShadow: state.lit ? h.shadow2 : h.shadow1,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius - 1),
        child: Stack(fit: StackFit.expand, children: children),
      ),
    );
  }
}

/// A floor shadow so the marks on a frame read on a bright picture. Laid by [LibraryThumb]
/// over real frames only.
const _floor = DecoratedBox(
  decoration: BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0x00000000), Color(0x99000000)],
      stops: [0.5, 1],
    ),
  ),
);

/// A small mark on a frame: `1:44:02`, `1080p`.
class _Chip extends StatelessWidget {
  final String text;
  final Color? color;
  final Color? ink;
  const _Chip(this.text, {this.color, this.ink});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: color ?? const Color(0xB8000000),
      borderRadius: BorderRadius.circular(Tokens.radiusSm),
    ),
    child: Text(
      text,
      maxLines: 1,
      softWrap: false,
      textScaler: TextScaler.noScaling, // a mark on a picture, sized with the picture
      style: Txt.mono(11, ink ?? const Color(0xFFF3E9DA), weight: FontWeight.w500),
    ),
  );
}

class _NewChip extends StatelessWidget {
  const _NewChip();

  @override
  Widget build(BuildContext context) =>
      _Chip('NEW', color: Tokens.auditorium.accent, ink: Tokens.auditorium.accentInk);
}

class _WatchedTick extends StatelessWidget {
  const _WatchedTick();

  @override
  Widget build(BuildContext context) => Container(
    width: 22,
    height: 22,
    decoration: const BoxDecoration(color: Color(0xB8000000), shape: BoxShape.circle),
    child: Center(child: LucideIcon('check', color: Tokens.auditorium.success, size: 14)),
  );
}

/// Where a video is in its film: a line along the very bottom edge of its frame, the whole
/// width. Under the marks, never between them and the edge, so a row of cards keeps its marks
/// in one line whether or not each has been started.
class _EdgeProgress extends StatelessWidget {
  final double fraction;
  const _EdgeProgress(this.fraction);

  static const double height = 3;

  @override
  Widget build(BuildContext context) => Positioned(
    left: 0,
    right: 0,
    bottom: 0,
    height: height,
    child: ExcludeSemantics(
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0x52FFFFFF)),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: fraction.clamp(0.0, 1.0),
            child: ColoredBox(color: Tokens.auditorium.accent),
          ),
        ],
      ),
    ),
  );
}

/// The marks of a card's frame sit this far above its bottom edge, with or without a
/// progress line under them.
const double kChipBaseline = 12;

// ───────────────────────────── a video ─────────────────────────────

/// What a screen reader says for a library video.
String itemSpoken(LibraryItem item, LobbyCard? card, {required bool fresh}) => [
  libraryTitle(item.name),
  if (fresh) 'new',
  if (card != null && card.inProgress) '${(card.resumeFraction * 100).round()} percent watched',
  if (card != null && card.finished) 'watched',
  ?resolutionBadge(item.width, item.height),
].join(', ');

/// `42m left · 1.4 GB`, or `1.4 GB · Holiday clips` in a list across folders. [showBadge]
/// adds the picture size (`1080p`) for rows, whose small frame has no room for the badge.
/// [showLength] says how long the video is (`1h 44m`, or `42m left of 1h 44m`): for a reader
/// with large text, to whom the small mark on the frame is no use ([isLargeText]).
String itemMeta(
  LibraryItem item,
  LobbyCard? card, {
  bool showFolder = false,
  bool showBadge = false,
  bool showLength = false,
}) {
  final duration = item.durationMs ?? card?.durationMs;
  final left = card == null || duration == null || !card.inProgress
      ? null
      : (duration * (1 - card.resumeFraction)).round();
  final length = showLength && duration != null && duration > 0 ? runtimeText(duration) : null;
  return [
    if (left != null)
      length == null ? '${runtimeText(left)} left' : '${runtimeText(left)} left of $length'
    else
      ?length,
    if (showBadge) ?resolutionBadge(item.width, item.height),
    if (item.sizeBytes > 0) sizeText(item.sizeBytes),
    if (showFolder && item.folderName.isNotEmpty) item.folderName,
  ].join(' · ');
}

/// One video of the library, as a card or (with [list]) a row. Joins the play history by
/// locator: resume line, watched tick, the frame from where you stopped.
class LibraryVideoTile extends ConsumerStatefulWidget {
  final LibraryItem item;
  final bool list;

  /// Name the folder in the meta line (lists that cross folders).
  final bool showFolder;
  const LibraryVideoTile({
    super.key,
    required this.item,
    this.list = false,
    this.showFolder = false,
  });

  @override
  ConsumerState<LibraryVideoTile> createState() => _LibraryVideoTileState();
}

class _LibraryVideoTileState extends ConsumerState<LibraryVideoTile> {
  /// On the frame itself: where the opening flight starts from.
  final _picture = GlobalKey();

  /// A tap on the card: its picture flies to where the film will be, and the film opens.
  void _open(LobbyCard? card) {
    final item = widget.item;
    final box = _picture.currentContext?.findRenderObject();
    if (box is RenderBox && box.attached && box.hasSize) {
      final w = item.width, h = item.height;
      ref
          .read(openFlightProvider.notifier)
          .start(
            from: MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size),
            frame: libraryPictureFile(ref, item, card),
            aspect: w != null && h != null && w > 0 && h > 0 ? w / h : 16 / 9,
          );
    }
    unawaited(openLibraryItem(ref, item));
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final known = ref.watch(libraryHistoryProvider.select((m) => m[historyKey(item.locator)]));
    // "Remove from history" hides the history at once (its Undo window is still open).
    final leaving =
        known != null && ref.watch(pendingRemovalsProvider.select((s) => s.contains(known.id)));
    final card = leaving ? null : known;
    final fresh = isNewItem(item, now: clock.now(), played: card != null);
    void open() => _open(card);
    void menu(Offset at) => unawaited(showItemMenu(context, ref, item, at));
    return widget.list
        ? _VideoRow(
            item: item,
            card: card,
            fresh: fresh,
            showFolder: widget.showFolder,
            pictureKey: _picture,
            onOpen: open,
            onMenu: menu,
          )
        : _VideoCard(
            item: item,
            card: card,
            fresh: fresh,
            showFolder: widget.showFolder,
            pictureKey: _picture,
            onOpen: open,
            onMenu: menu,
          );
  }
}

Offset _centreOf(BuildContext context) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return Offset.zero;
  return box.localToGlobal(box.size.center(Offset.zero));
}

class _MoreButton extends StatelessWidget {
  final String label;
  final ValueChanged<Offset> onMenu;
  const _MoreButton({super.key, required this.label, required this.onMenu});

  @override
  Widget build(BuildContext context) => IconMark(
    icon: 'ellipsis-vertical',
    label: label,
    showTooltip: false,
    onTap: () {
      final box = context.findRenderObject()! as RenderBox;
      onMenu(box.localToGlobal(box.size.bottomLeft(Offset.zero)));
    },
  );
}

class _VideoCard extends StatelessWidget {
  final LibraryItem item;
  final LobbyCard? card;
  final bool fresh;
  final bool showFolder;
  final Key pictureKey;
  final VoidCallback onOpen;
  final ValueChanged<Offset> onMenu;
  const _VideoCard({
    required this.item,
    required this.card,
    required this.fresh,
    required this.showFolder,
    required this.pictureKey,
    required this.onOpen,
    required this.onMenu,
  });

  @override
  Widget build(BuildContext context) {
    final h = House.of(context);
    final p = h.palette;
    final title = libraryTitle(item.name);
    final c = card;
    final duration = item.durationMs ?? c?.durationMs;
    final badge = resolutionBadge(item.width, item.height);
    final progress = c == null
        ? null
        : (c.finished ? 1.0 : (c.inProgress ? c.resumeFraction : null));
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final thumbH = width * 9 / 16;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Pressable(
              label: itemSpoken(item, c, fresh: fresh),
              hint: 'Plays the video',
              onTap: onOpen,
              onLongPress: () => onMenu(_centreOf(context)),
              onContextMenu: onMenu,
              radius: Tokens.radiusLg,
              builder: (context, s) => AnimatedScale(
                duration: h.reducedMotion ? Duration.zero : Tokens.durBase,
                curve: Tokens.easeOut,
                scale: s.pressed ? 0.98 : 1,
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        key: pictureKey,
                        height: thumbH,
                        child: _Frame(
                          state: s,
                          children: [
                            LibraryThumb(
                              item: item,
                              card: c,
                              width: width,
                              fallback: LibraryTitleCard(
                                title: title,
                                fontSize: width >= 240 ? Tokens.textXl : Tokens.textLg,
                              ),
                            ),
                            if (fresh)
                              const Positioned(
                                left: Tokens.space2,
                                top: Tokens.space2,
                                child: _NewChip(),
                              ),
                            if (c != null && c.finished)
                              const Positioned(
                                right: Tokens.space2,
                                top: Tokens.space2,
                                child: _WatchedTick(),
                              ),
                            Positioned(
                              left: Tokens.space2,
                              right: Tokens.space2,
                              bottom: kChipBaseline,
                              child: Row(
                                children: [
                                  if (badge != null) _Chip(badge),
                                  const Spacer(),
                                  if (duration != null && duration > 0) _Chip(clockText(duration)),
                                ],
                              ),
                            ),
                            if (progress != null) _EdgeProgress(progress),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      Padding(
                        padding: const EdgeInsets.only(right: 36),
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Txt.body(Tokens.textBase, p.ink, weight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Padding(
                        padding: const EdgeInsets.only(right: 36),
                        child: Text(
                          itemMeta(
                            item,
                            c,
                            showFolder: showFolder,
                            showLength: isLargeText(context),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Txt.mono(Tokens.textXs, p.inkMuted),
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
              child: _MoreButton(
                key: ValueKey('lib-more-${item.locator}'),
                label: 'More options for $title',
                onMenu: onMenu,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _VideoRow extends StatelessWidget {
  final LibraryItem item;
  final LobbyCard? card;
  final bool fresh;
  final bool showFolder;
  final Key pictureKey;
  final VoidCallback onOpen;
  final ValueChanged<Offset> onMenu;
  const _VideoRow({
    required this.item,
    required this.card,
    required this.fresh,
    required this.showFolder,
    required this.pictureKey,
    required this.onOpen,
    required this.onMenu,
  });

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final title = libraryTitle(item.name);
    final c = card;
    final duration = item.durationMs ?? c?.durationMs;
    final progress = c == null
        ? null
        : (c.finished ? 1.0 : (c.inProgress ? c.resumeFraction : null));
    return Stack(
      children: [
        Pressable(
          label: itemSpoken(item, c, fresh: fresh),
          hint: 'Plays the video',
          onTap: onOpen,
          onLongPress: () => onMenu(_centreOf(context)),
          onContextMenu: onMenu,
          radius: Tokens.radiusMd,
          builder: (context, s) => AnimatedContainer(
            duration: Tokens.durFast,
            padding: const EdgeInsets.all(Tokens.space2),
            decoration: BoxDecoration(
              color: pressWash(p, s),
              borderRadius: BorderRadius.circular(Tokens.radiusMd),
            ),
            child: ExcludeSemantics(
              child: Row(
                children: [
                  SizedBox.fromSize(
                    key: pictureKey,
                    size: kLibraryRowThumb,
                    child: _Frame(
                      state: s,
                      radius: Tokens.radiusMd,
                      children: [
                        LibraryThumb(
                          item: item,
                          card: c,
                          width: kLibraryRowThumb.width,
                          fallback: const _MarkGround('film', size: 24),
                        ),
                        if (fresh) const Positioned(left: 6, top: 6, child: _NewChip()),
                        if (duration != null && duration > 0)
                          Positioned(
                            right: 6,
                            bottom: Tokens.space2,
                            child: _Chip(clockText(duration)),
                          ),
                        if (progress != null) _EdgeProgress(progress),
                      ],
                    ),
                  ),
                  const SizedBox(width: Tokens.space3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Txt.body(
                            Tokens.textBase,
                            p.ink,
                            weight: FontWeight.w600,
                          ).copyWith(height: 1.3),
                        ),
                        const SizedBox(height: Tokens.space1),
                        Row(
                          children: [
                            if (c != null && c.finished) ...[
                              LucideIcon('check', color: p.success, size: 14),
                              const SizedBox(width: Tokens.space1),
                            ],
                            Expanded(
                              child: Text(
                                itemMeta(
                                  item,
                                  c,
                                  showFolder: showFolder,
                                  showBadge: true,
                                  showLength: isLargeText(context),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Txt.mono(Tokens.textXs, p.inkMuted),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  // Room for the more button, which sits above this surface.
                  const SizedBox(width: Tokens.targetMin - Tokens.space2),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          child: Center(
            child: _MoreButton(
              key: ValueKey('lib-more-${item.locator}'),
              label: 'More options for $title',
              onMenu: onMenu,
            ),
          ),
        ),
      ],
    );
  }
}

// ───────────────────────────── a folder ─────────────────────────────

/// `6 videos · 3 watched · 7.9 GB`.
String folderMeta(LibraryFolder f) =>
    [folderCountText(f.count, f.watched), if (f.totalBytes > 0) sizeText(f.totalBytes)].join(' · ');

/// The gap between the four frames of a folder's picture.
const double kMosaicGap = 2;

/// One of a folder's frames: the video's own picture, with nothing written on it.
class _FolderFrame extends ConsumerWidget {
  final LibraryItem item;
  final double width;
  final bool floor;
  const _FolderFrame({required this.item, required this.width, this.floor = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final card = ref.watch(libraryHistoryProvider.select((m) => m[historyKey(item.locator)]));
    return LibraryThumb(
      item: item,
      card: card,
      width: width,
      floor: floor,
      fallback: const _MarkGround('film', size: 20),
    );
  }
}

/// Four frames, two by two, with a hairline of the wall between them.
class _Mosaic extends StatelessWidget {
  final List<LibraryItem> frames;

  /// The whole picture's width (each frame is drawn half as wide).
  final double width;
  const _Mosaic({required this.frames, required this.width});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final cell = (width - kMosaicGap) / 2;
    Widget row(int from) => Expanded(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _FolderFrame(item: frames[from], width: cell),
          ),
          const SizedBox(width: kMosaicGap),
          Expanded(
            child: _FolderFrame(item: frames[from + 1], width: cell),
          ),
        ],
      ),
    );
    return ColoredBox(
      color: p.bg,
      child: Column(
        children: [
          row(0),
          const SizedBox(height: kMosaicGap),
          row(2),
        ],
      ),
    );
  }
}

/// Two sheets showing above [child]: a folder with fewer than four frames reads as a pile of
/// videos, not as one video.
class _Sheets extends StatelessWidget {
  final double step;
  final double radius;
  final Widget child;
  const _Sheets({required this.step, required this.radius, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    Widget sheet(int n, Color color) => Positioned(
      left: step * (2 - n) * 2,
      right: step * (2 - n) * 2,
      top: step * n,
      bottom: 0,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: p.border),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        sheet(0, p.surface),
        sheet(1, p.surface2),
        Positioned(left: 0, right: 0, top: step * 2, bottom: 0, child: child),
      ],
    );
  }
}

/// A folder of the library: a picture made of its first videos, its name and how much is in
/// it (and how much of that is watched). A tap opens it; a long press, a right click or the
/// more button opens its menu.
class LibraryFolderTile extends ConsumerStatefulWidget {
  final LibraryFolder folder;
  final bool list;
  final VoidCallback onOpen;
  const LibraryFolderTile({
    super.key,
    required this.folder,
    required this.onOpen,
    this.list = false,
  });

  @override
  ConsumerState<LibraryFolderTile> createState() => _LibraryFolderTileState();
}

class _LibraryFolderTileState extends ConsumerState<LibraryFolderTile> {
  /// The videos a frame was asked for from here, by locator: each is asked once.
  final _asked = <String, LibraryItem>{};

  /// Kept so dispose can withdraw the requests (`ref` must not be used while unmounting).
  LibraryThumbRequests? _queue;

  @override
  void dispose() {
    // Scrolled away: the frames of what is on screen now come first.
    final queue = _queue;
    if (queue != null) {
      for (final item in _asked.values) {
        queue.cancel(item);
      }
    }
    super.dispose();
  }

  /// Asks for the frames the picture still lacks. Never from inside build: the request reads
  /// other providers and starts work.
  void _ask(List<LibraryItem> wanted) {
    final fresh = [
      for (final i in wanted)
        if (!_asked.containsKey(i.locator)) i,
    ];
    if (fresh.isEmpty) return;
    for (final i in fresh) {
      _asked[i.locator] = i;
    }
    scheduleMicrotask(() {
      if (!mounted) return;
      final queue = ref.read(libraryThumbQueueProvider);
      _queue = queue;
      fresh.forEach(queue.request);
    });
  }

  void _menu(Offset at) => unawaited(showFolderMenu(context, ref, widget.folder, at));

  /// The folder's picture, [width] wide: four frames two by two, or the first one on a stack.
  Widget _picture(PressState s, {required double width, required double radius}) {
    final folder = widget.folder;
    final pictures = ref.watch(folderPicturesProvider(folder.path));
    _ask(pictures.wanted);
    final frames = pictures.frames;
    final count = Positioned(
      left: Tokens.space2,
      bottom: Tokens.space2,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: const Color(0xB8000000),
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const LucideIcon('folder', color: Color(0xFFF3E9DA), size: 13),
            const SizedBox(width: 5),
            Text(
              '${folder.count}',
              textScaler: TextScaler.noScaling,
              style: Txt.mono(11, const Color(0xFFF3E9DA), weight: FontWeight.w500),
            ),
          ],
        ),
      ),
    );
    if (frames.length >= kFolderPictures) {
      return _Frame(
        state: s,
        radius: radius,
        children: [
          _Mosaic(frames: frames, width: width),
          count,
        ],
      );
    }
    return _Sheets(
      step: widget.list ? 3 : 5,
      radius: radius,
      child: _Frame(
        state: s,
        radius: radius,
        children: [
          if (frames.isEmpty)
            const _MarkGround('folder')
          else
            _FolderFrame(item: frames.first, width: width, floor: true),
          count,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final h = House.of(context);
    final p = h.palette;
    final folder = widget.folder;
    final name = folder.name.isEmpty ? 'Videos' : folder.name;
    final spoken = 'Folder $name, ${folderMeta(folder)}';
    final more = _MoreButton(
      key: ValueKey('folder-more-${folder.path}'),
      label: 'More options for the folder $name',
      onMenu: _menu,
    );

    if (widget.list) {
      return Stack(
        children: [
          Pressable(
            label: spoken,
            hint: 'Opens the folder',
            onTap: widget.onOpen,
            onLongPress: () => _menu(_centreOf(context)),
            onContextMenu: _menu,
            radius: Tokens.radiusMd,
            builder: (context, s) => AnimatedContainer(
              duration: Tokens.durFast,
              padding: const EdgeInsets.all(Tokens.space2),
              decoration: BoxDecoration(
                color: pressWash(p, s),
                borderRadius: BorderRadius.circular(Tokens.radiusMd),
              ),
              child: ExcludeSemantics(
                child: Row(
                  children: [
                    SizedBox.fromSize(
                      size: kLibraryRowThumb,
                      child: _picture(s, width: kLibraryRowThumb.width, radius: Tokens.radiusMd),
                    ),
                    const SizedBox(width: Tokens.space3),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Txt.body(
                              Tokens.textBase,
                              p.ink,
                              weight: FontWeight.w600,
                            ).copyWith(height: 1.3),
                          ),
                          const SizedBox(height: Tokens.space1),
                          Text(
                            folderMeta(folder),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Txt.mono(Tokens.textXs, p.inkMuted),
                          ),
                        ],
                      ),
                    ),
                    // Room for the more button, which sits above this surface.
                    const SizedBox(width: Tokens.targetMin - Tokens.space2),
                  ],
                ),
              ),
            ),
          ),
          Positioned(right: 0, top: 0, bottom: 0, child: Center(child: more)),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        final thumbH = box.maxWidth * 9 / 16;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Pressable(
              label: spoken,
              hint: 'Opens the folder',
              onTap: widget.onOpen,
              onLongPress: () => _menu(_centreOf(context)),
              onContextMenu: _menu,
              radius: Tokens.radiusLg,
              builder: (context, s) => AnimatedScale(
                duration: h.reducedMotion ? Duration.zero : Tokens.durBase,
                curve: Tokens.easeOut,
                scale: s.pressed ? 0.98 : 1,
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: thumbH,
                        child: _picture(s, width: box.maxWidth, radius: Tokens.radiusLg),
                      ),
                      const SizedBox(height: 10),
                      Padding(
                        padding: const EdgeInsets.only(right: 36),
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Txt.body(Tokens.textBase, p.ink, weight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Padding(
                        padding: const EdgeInsets.only(right: 36),
                        child: Text(
                          folderMeta(folder),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Txt.mono(Tokens.textXs, p.inkMuted),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(right: -6, top: thumbH + 2, child: more),
          ],
        );
      },
    );
  }
}
