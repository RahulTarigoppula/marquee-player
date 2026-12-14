// Subtitle options (the "Booth" in the code): everything about subtitles, and the sound's
// timing, in one panel BESIDE the picture, never over the line it is changing. A room with a
// side to spare (a window, a tablet, a phone held sideways) gets a column down its right
// edge; an upright phone gets a sheet under the picture, which moves to the top of the room.
// The player gives the picture what is left (picture_inset.dart), so the whole frame and its
// subtitle stay in sight while the look and the timing are changed. How subtitles look is a
// Setting: it persists and applies to every video, so this panel shows the very controls
// Settings › Subtitles does.
//
// Once the video has started, the subtitle search lives HERE, not over the picture: what was
// found by name (pick one), why a search stalled and what to try next, and the progress of a
// search or download asked for from this panel. It sits right under the list of subtitles,
// because it is what the panel is opened for when a search needs an answer.
//
// On Android the panel is solid: a blur over a playing picture is redrawn for every frame of
// the film, the most expensive thing the app could ask of a phone while it plays.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../engine/models/models.dart';
import '../../engine/sentences.dart';
import '../../state/providers.dart';
import '../../state/session.dart';
import '../../theme/house.dart';
import '../../theme/tokens.dart';
import '../components/appear.dart';
import '../components/kit.dart';
import '../components/primitives.dart';
import '../components/sync_rule.dart';
import '../components/ticket_strip.dart';
import '../threading/subtitle_choice.dart';
import '../ticket_office/subtitles_section.dart' show SubtitleLookControls;
import 'picture_inset.dart';

/// The panel's name, the same words as the menu row that opens it.
const String kSubtitleOptions = 'Subtitle options';

/// The panel's two headings a menu row can open it at.
const String kFindSubtitlesHeading = 'Find different subtitles';
const String kSubtitleTimingHeading = 'Subtitles too early or late?';

/// The panel itself, wherever it stands (a test asks where that is).
const Key kBoothPanelKey = ValueKey('subtitle-panel');

/// Where the panel opens: at its top (the list of subtitles), at the search, or at the
/// timing and the look.
enum BoothSection { top, search, timing }

/// Asked for by the menu row that opens the panel ("Find subtitles online…" opens it at the
/// search); taken by the panel as it opens, and back to [BoothSection.top] for the next time.
class BoothStartNotifier extends Notifier<BoothSection> {
  @override
  BoothSection build() => BoothSection.top;
  void set(BoothSection section) => state = section;
}

final boothStartProvider = NotifierProvider<BoothStartNotifier, BoothSection>(
  BoothStartNotifier.new,
);

/// A column from the right edge: slides in its own width, solid, and back the way it came.
const AppearStyle _sideStyle = AppearStyle(
  enter: Tokens.durBase,
  exit: Duration(milliseconds: 200),
  enterCurve: Tokens.easeOut,
  exitCurve: Tokens.easeInOut,
  from: Offset(1, 0),
  fractional: true,
  fade: false,
  exitMoves: true,
);

/// The subtitle panel's place in the player: always mounted there (directly in the screen's
/// Stack), it shows the panel while [boothOpenProvider] says so, brings it in and sees it out,
/// and tells [pictureInsetProvider] what the picture must give up meanwhile.
class BoothHost extends ConsumerWidget {
  const BoothHost({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      const Positioned.fill(child: _BoothStage(always: false));
}

/// The panel, open, where it belongs in the room it is given (a picture of it for a test or
/// a preview). The player mounts [BoothHost] instead.
class BoothSheet extends StatelessWidget {
  const BoothSheet({super.key});

  @override
  Widget build(BuildContext context) => const _BoothStage(always: true);
}

class _BoothStage extends ConsumerStatefulWidget {
  /// Open whatever [boothOpenProvider] says.
  final bool always;
  const _BoothStage({required this.always});

  @override
  ConsumerState<_BoothStage> createState() => _BoothStageState();
}

class _BoothStageState extends ConsumerState<_BoothStage> {
  late final PictureInsetNotifier _insets;
  EdgeInsets _told = EdgeInsets.zero;

  @override
  void initState() {
    super.initState();
    // Held from the start: it is needed one last time when this goes, and nothing is looked
    // up then.
    _insets = ref.read(pictureInsetProvider.notifier);
  }

  @override
  void dispose() {
    // After the frame that takes this away: a provider is not written while widgets build.
    final insets = _insets;
    scheduleMicrotask(() => insets.setPanel(EdgeInsets.zero));
    super.dispose();
  }

  /// The picture hears of the panel on the frame it starts to move, and moves with it.
  void _tell(EdgeInsets inset) {
    if (inset == _told) return;
    _told = inset;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _insets.setPanel(_told);
    });
  }

  void _close() => ref.read(boothOpenProvider.notifier).set(false);

  @override
  Widget build(BuildContext context) {
    final hasFilm = ref.watch(sessionProvider.select((s) => s != null));
    final open = hasFilm && (widget.always || ref.watch(boothOpenProvider));
    final room = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    // The on-screen keyboard (Android) must never cover the search field.
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final layout = boothLayout(room, padTop: pad.top, keyboard: keyboard);
    _tell(open ? layout.inset : EdgeInsets.zero);
    final panel = open ? _BoothPanel(layout: layout, onClose: _close) : null;
    return Stack(
      fit: StackFit.expand,
      children: [
        // A tap on the picture puts the panel away.
        // (Keyed: when this goes, the panel after it must stay the widget it was, to leave.)
        if (open)
          Positioned.fill(
            key: const ValueKey('away'),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _close,
              child: const SizedBox.expand(),
            ),
          ),
        if (layout.side)
          Positioned(
            key: const ValueKey('column'),
            top: layout.top,
            right: 0,
            bottom: 0,
            width: layout.width,
            child: Appear(show: open, style: _sideStyle, child: panel),
          )
        else
          Positioned(
            key: const ValueKey('sheet'),
            left: 0,
            right: 0,
            bottom: keyboard,
            child: Center(
              heightFactor: 1,
              child: Appear(show: open, style: AppearStyle.sheet, child: panel),
            ),
          ),
      ],
    );
  }
}

class _BoothPanel extends ConsumerStatefulWidget {
  final BoothLayout layout;
  final VoidCallback onClose;
  const _BoothPanel({required this.layout, required this.onClose});

  @override
  ConsumerState<_BoothPanel> createState() => _BoothPanelState();
}

class _BoothPanelState extends ConsumerState<_BoothPanel> {
  final _search = TextEditingController();
  final _searchKey = GlobalKey();
  final _timingKey = GlobalKey();
  double _drag = 0;

  @override
  void initState() {
    super.initState();
    final start = ref.read(boothStartProvider);
    if (start == BoothSection.top) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(boothStartProvider.notifier).set(BoothSection.top);
      final at = (start == BoothSection.search ? _searchKey : _timingKey).currentContext;
      // At once: the panel is still on its way in, and arrives showing the right part.
      if (at != null) unawaited(Scrollable.ensureVisible(at));
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _close() => widget.onClose();

  /// Through the session: it keeps Android from taking the picker for a trip Home (which
  /// would shrink the video into picture in picture behind it).
  Future<void> _loadFile() => ref.read(sessionProvider.notifier).pickAndLoadSubtitle();

  /// The search as it stands: a status line while it runs, the sentence it stalled on, the
  /// subtitles it found (a tap downloads that one: the only thing here that uses up a
  /// download) and the ways on from a stall.
  List<Widget> _searchRows(FilmSession s, HousePalette p) {
    final t = s.threading;
    final n = ref.read(sessionProvider.notifier);
    final stalled = t.event is Stalled ? t.event! as Stalled : null;
    final notice = t.event is Notice ? (t.event! as Notice).sentence : null;
    bool same(ScoredCandidate? a, ScoredCandidate b) =>
        a != null &&
        a.candidate.provider == b.candidate.provider &&
        a.candidate.id == b.candidate.id;
    return [
      if (s.subtitlesBusy)
        Padding(
          padding: const EdgeInsets.only(bottom: Tokens.space2),
          child: Semantics(
            liveRegion: true,
            child: Text(searchStatusLabel(t), style: Txt.label(p.accent)),
          ),
        ),
      if (stalled != null && stalled.sentence.isNotEmpty) ...[
        Sentence(stalled.sentence),
        const SizedBox(height: Tokens.space2),
      ],
      if (notice != null) ...[
        Sentence(notice, color: p.warning),
        const SizedBox(height: Tokens.space2),
      ],
      for (final c in t.candidates.take(8))
        SubtitleChoiceRow(
          scored: c,
          picked: same(t.picked, c),
          downloading: t.phase == LeaderPhase.downloading && !t.stalled && same(t.picked, c),
          onTap: () => unawaited(n.pick(c)),
        ),
      if (stalled != null)
        Wrap(
          children: [
            for (final a in stalled.next)
              ...switch (a) {
                FallbackAction.signIn => [
                  TextAction(
                    signInActionLabel(stalled.failure),
                    primary: true,
                    onTap: () {
                      _close();
                      ref.read(roomProvider.notifier).go(Room.ticketOffice);
                    },
                  ),
                ],
                FallbackAction.retry => [
                  TextAction(kTryAgain, onTap: () => unawaited(n.retrySubtitles())),
                ],
                FallbackAction.filenameSearch => [
                  TextAction(kSearchByFileName, onTap: () => unawaited(n.searchByFilename())),
                ],
                FallbackAction.subdl => [
                  TextAction(kTryBackupSite, onTap: () => unawaited(n.searchSubdl())),
                ],
                // The title field is just below; the video is already playing.
                FallbackAction.manualSearch || FallbackAction.skip => const <Widget>[],
              },
          ],
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(sessionProvider);
    if (s == null) return const SizedBox.shrink();
    final house = House.of(context);
    final p = house.palette;
    final pb = ref.watch(playbackProvider).value ?? s.engine.snapshot;
    final attached = s.threading.attached;
    final engine = s.engine;
    // Track choices go through the session, which remembers them for this video.
    final notifier = ref.read(sessionProvider.notifier);
    final attachedId = attached is ExternalSubtitle ? engine.externalIdFor(attached.path) : null;
    final layout = widget.layout;
    final side = layout.side;
    final pad = MediaQuery.paddingOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final h = MediaQuery.sizeOf(context).height;
    final solid = defaultTargetPlatform == TargetPlatform.android;

    final header = Padding(
      padding: EdgeInsets.only(
        left: Tokens.space5,
        right: Tokens.space2 + (side ? pad.right : 0),
        // A column that starts at the very top of a phone held sideways clears its cut-out.
        top: side ? (layout.top == 0 ? pad.top : 0) + Tokens.space2 : 0,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                kSubtitleOptions,
                style: Txt.body(Tokens.textLg, p.ink, weight: FontWeight.w600),
              ),
            ),
          ),
          IconMark(icon: 'x', label: 'Close', onTap: _close),
        ],
      ),
    );

    final body = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        Tokens.space5,
        0,
        Tokens.space5 + (side ? pad.right : 0),
        // A column runs to the bottom of the room, behind the keyboard: its last rows can
        // still be scrolled above it.
        Tokens.space5 + pad.bottom + (side ? keyboard : 0),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _TrackRow(
            title: 'Off',
            selected: !pb.hasSubtitle,
            onTap: () => unawaited(notifier.subtitlesOff()),
          ),
          if (attached is ExternalSubtitle)
            _attachedRow(
              attached,
              p,
              selected: attachedId != null && pb.subtitleId == attachedId,
              onTap: () => unawaited(notifier.useAttachedSubtitle()),
            ),
          for (final t in pb.subtitleTracks.where((t) => t.id != attachedId))
            _TrackRow(
              title: subtitleTrackTitle(
                id: t.id,
                language: t.language,
                title: t.title,
                external: engine.isExternal(t.id),
              ),
              selected: pb.subtitleId == t.id,
              onTap: () => unawaited(notifier.selectSubtitle(t.id)),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextAction('Load subtitle file…', onTap: () => unawaited(_loadFile())),
          ),
          _Heading(kFindSubtitlesHeading, key: _searchKey),
          ..._searchRows(s, p),
          TextField(
            controller: _search,
            style: Txt.body(Tokens.textBase, p.ink),
            scrollPadding: const EdgeInsets.only(bottom: 120),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              // Short enough to show whole on a 360 px phone.
              hintText: 'Title, or leave empty for the file name',
              hintStyle: Txt.body(Tokens.textBase, p.inkFaint),
              enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: p.borderStrong)),
              focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: p.accent)),
            ),
            onSubmitted: (q) => unawaited(notifier.findAnother(q)),
          ),
          const SizedBox(height: Tokens.space3),
          Align(
            alignment: Alignment.centerLeft,
            child: HouseButton(
              label: 'Search',
              icon: 'search',
              onPressed: () => unawaited(notifier.findAnother(_search.text)),
            ),
          ),
          const SizedBox(height: Tokens.space3),
          TicketStripView(
            strip: ref.watch(ticketStripProvider),
            count: ref.watch(quotaProvider).remaining,
          ),
          _Heading(kSubtitleTimingHeading, key: _timingKey),
          Padding(
            padding: const EdgeInsets.only(bottom: Tokens.space2),
            child: Text(
              'Make them show earlier if the words come after the '
              'voice, later if they come before it.',
              style: Txt.body(Tokens.textSm, p.inkMuted),
            ),
          ),
          SyncRule(delayMs: s.delayMs, onChanged: (v) => unawaited(notifier.setDelay(v))),
          const _Heading('How subtitles look'),
          const SubtitleLookControls(),
          const _Heading('Sound too early or late?'),
          _SoundTiming(ms: s.audioDelayMs, onChanged: (v) => unawaited(notifier.setAudioDelay(v))),
        ],
      ),
    );

    final Widget glass = Container(
      decoration: BoxDecoration(
        color: p.bgElevated.withValues(alpha: solid ? 0.96 : 0.86),
        border: side
            ? Border(
                left: BorderSide(color: p.border),
                top: BorderSide(color: p.border),
              )
            : Border(top: BorderSide(color: p.border)),
      ),
      child: Column(
        mainAxisSize: side ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!side)
            _Handle(
              onDrag: (dy) => setState(() => _drag = (_drag + dy).clamp(0, h)),
              onRelease: (v) {
                if (v > 300 || _drag > 120) {
                  // Left where the finger let go: it goes on down from there.
                  _close();
                } else {
                  setState(() => _drag = 0);
                }
              },
            ),
          header,
          Flexible(fit: side ? FlexFit.tight : FlexFit.loose, child: body),
        ],
      ),
    );
    final radius = side
        ? const BorderRadius.only(topLeft: Radius.circular(Tokens.radiusLg))
        : const BorderRadius.vertical(top: Radius.circular(Tokens.radiusLg));
    return Transform.translate(
      offset: Offset(0, side ? 0 : _drag),
      child: ConstrainedBox(
        key: kBoothPanelKey,
        constraints: side
            ? const BoxConstraints.expand()
            : BoxConstraints(maxHeight: layout.maxHeight, maxWidth: layout.width),
        // The shadow is drawn outside the clip, so the panel still stands off the picture.
        child: DecoratedBox(
          decoration: BoxDecoration(borderRadius: radius, boxShadow: house.shadow3),
          child: ClipRRect(
            borderRadius: radius,
            child: solid
                ? glass
                : BackdropFilter(filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24), child: glass),
          ),
        ),
      ),
    );
  }

  /// The subtitle Marquee attached by itself: one it downloaded, or a file it found beside
  /// the video. Says in words whether its timing was checked against this exact file.
  Widget _attachedRow(
    ExternalSubtitle a,
    HousePalette p, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    final language = languageLabel(a.language);
    final sidecar = a.provider == SubtitleProvider.sidecar;
    return _TrackRow(
      title: sidecar ? language : '$language — found by Marquee',
      status: a.syncedByHash
          ? 'In sync'
          : sidecar
          ? 'Next to the video'
          : 'Timing may be off',
      statusIcon: a.syncedByHash ? 'check' : null,
      statusColor: a.syncedByHash
          ? p.success
          : sidecar
          ? p.inkMuted
          : p.warning,
      // A file found beside the video already says where it is.
      detail: sidecar
          ? null
          : a.besideFile
          ? 'Saved next to the video'
          : 'Kept inside Marquee',
      selected: selected,
      onTap: onTap,
    );
  }
}

class _Handle extends StatelessWidget {
  final ValueChanged<double> onDrag;
  final ValueChanged<double> onRelease;
  const _Handle({required this.onDrag, required this.onRelease});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    // A place to drag the sheet down by. The Close button under it is the one a screen
    // reader or a keyboard uses.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: (d) => onDrag(d.delta.dy),
      onVerticalDragEnd: (d) => onRelease(d.primaryVelocity ?? 0),
      child: ExcludeSemantics(
        child: SizedBox(
          height: 24,
          width: double.infinity,
          child: Center(child: Container(width: 40, height: 3, color: p.borderStrong)),
        ),
      ),
    );
  }
}

/// A section's heading inside the panel, written the way Settings writes a card's title: in
/// sentence case, often as the question the viewer has.
class _Heading extends StatelessWidget {
  final String text;
  const _Heading(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Tokens.space6, bottom: Tokens.space2),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: Txt.body(Tokens.textBase, House.paletteOf(context).ink, weight: FontWeight.w600),
      ),
    ),
  );
}

/// The sound earlier or later in 50 ms steps, for a video whose sound is out of step with
/// the picture: the state in a sentence, two buttons that say which way, and a way back.
class _SoundTiming extends StatelessWidget {
  final int ms;
  final ValueChanged<int> onChanged;
  const _SoundTiming({required this.ms, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            soundTimingSentence(ms),
            style: Txt.body(Tokens.textBase, ms == 0 ? p.inkMuted : p.accent),
          ),
        ),
        const SizedBox(height: Tokens.space2),
        Wrap(
          spacing: Tokens.space2,
          runSpacing: Tokens.space2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            HouseButton(
              label: 'Earlier',
              icon: 'minus',
              semanticLabel: 'Sound 0.05 seconds earlier',
              onPressed: () => onChanged(ms - 50),
            ),
            HouseButton(
              label: 'Later',
              icon: 'plus',
              semanticLabel: 'Sound 0.05 seconds later',
              onPressed: () => onChanged(ms + 50),
            ),
            if (ms != 0) TextAction('Reset', onTap: () => onChanged(0)),
          ],
        ),
      ],
    );
  }
}

/// One subtitle that can be shown: its name, and under it what is known about it.
class _TrackRow extends StatelessWidget {
  final String title;
  final String? status;
  final String? statusIcon;
  final Color? statusColor;
  final String? detail;
  final bool selected;
  final VoidCallback onTap;
  const _TrackRow({
    required this.title,
    required this.selected,
    required this.onTap,
    this.status,
    this.statusIcon,
    this.statusColor,
    this.detail,
  });

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final under = [?status, ?detail];
    return Pressable(
      label: [title, ...under].join(', '),
      selected: selected,
      inMutuallyExclusiveGroup: true,
      onTap: onTap,
      radius: Tokens.radiusSm,
      builder: (context, s) => AnimatedContainer(
        duration: Tokens.durFast,
        constraints: const BoxConstraints(minHeight: Tokens.targetMin),
        padding: const EdgeInsets.symmetric(horizontal: Tokens.space2, vertical: Tokens.space1),
        color: pressWash(p, s),
        child: ExcludeSemantics(
          child: Row(
            children: [
              Bulb(lit: selected, size: 7),
              const SizedBox(width: Tokens.space3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, style: Txt.body(Tokens.textBase, selected ? p.accent : p.ink)),
                    if (under.isNotEmpty)
                      Row(
                        children: [
                          if (statusIcon != null) ...[
                            LucideIcon(statusIcon!, size: 14, color: statusColor ?? p.inkMuted),
                            const SizedBox(width: Tokens.space1),
                          ],
                          Flexible(
                            child: Text.rich(
                              TextSpan(
                                children: [
                                  if (status != null)
                                    TextSpan(
                                      text: status,
                                      style: TextStyle(color: statusColor ?? p.inkMuted),
                                    ),
                                  if (status != null && detail != null) const TextSpan(text: ' · '),
                                  if (detail != null) TextSpan(text: detail),
                                ],
                              ),
                              style: Txt.body(Tokens.textSm, p.inkMuted),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
