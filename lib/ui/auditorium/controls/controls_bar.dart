// The overlay controls: a top gradient (back, title, match) and a bottom gradient (the film
// gate, transport, volume, tracks, speed, picture, more, fullscreen) drawn ON the picture.
// Pure presentation: everything arrives in [ControlsData] and leaves through
// [ControlsActions], so the screenshot test renders it without a Player.
import 'package:flutter/material.dart';

import '../../../engine/playback.dart';
import '../../../engine/sync_rule.dart';
import '../../../theme/house.dart';
import '../../../theme/tokens.dart';
import '../../components/film_gate.dart';
import '../../components/primitives.dart';
import 'widgets.dart';

/// The menus the bar opens, and the lists those open in turn.
enum AuditoriumMenu {
  subtitles,
  audio,
  speed,
  picture,
  more,
  chapters,
  sleep,
  secondSubtitle,
  sound,
  adjust,
  repeat,
}

@immutable
class ControlsData {
  final String title;
  final double position, duration, buffered;
  final bool buffering, playing;
  final double volume;
  final bool muted;
  final double rate;
  final int delayMs;
  final bool hasSubtitle, matched;

  /// A subtitle search or download is running behind the film: the captions button turns a
  /// small ring.
  final bool subtitlesBusy;

  /// Subtitles found online and not taken yet. Counted on the captions button while no
  /// subtitle is showing (with one showing there is nothing to chase).
  final int subtitleOffers;
  final List<double> detents;
  final Map<double, String> chapterTitles;
  final double? loopA, loopB;
  final bool hasPrevious, hasNext;
  final bool fullscreen;

  /// Desktop (mouse + keyboard) or phone (touch) layout.
  final bool desktop;
  final bool showPip;
  final bool sleeping;
  final PictureFit fit;

  /// Rotated, zoomed, deinterlaced or with a slider off centre: the picture button lights.
  final bool pictureAdjusted;

  /// The window is kept above the others (Windows).
  final bool pinned;

  /// Seconds the back / forward buttons jump (Settings).
  final int seekStep;

  /// The clock counts down to the end instead of showing the film's length.
  final bool showRemaining;

  /// How the screen is turned for this film (phones: the rotate button says and cycles it).
  final FilmOrientation orientation;
  final AuditoriumMenu? openMenu;
  final bool syncOpen;

  const ControlsData({
    required this.title,
    required this.position,
    required this.duration,
    this.buffered = 0,
    this.buffering = false,
    this.playing = false,
    this.volume = 100,
    this.muted = false,
    this.rate = 1,
    this.delayMs = 0,
    this.hasSubtitle = false,
    this.matched = false,
    this.subtitlesBusy = false,
    this.subtitleOffers = 0,
    this.detents = const [],
    this.chapterTitles = const {},
    this.loopA,
    this.loopB,
    this.hasPrevious = false,
    this.hasNext = false,
    this.fullscreen = false,
    this.desktop = true,
    this.showPip = false,
    this.sleeping = false,
    this.fit = PictureFit.fit,
    this.pictureAdjusted = false,
    this.pinned = false,
    this.seekStep = 10,
    this.showRemaining = false,
    this.orientation = FilmOrientation.auto,
    this.openMenu,
    this.syncOpen = false,
  });

  /// `45:35 / 1:44:00`, or with [showRemaining] `45:35 / -58:25`.
  String get clock {
    if (duration <= 0) return clockOf(position);
    final end = showRemaining ? '-${clockOf(duration - position)}' : clockOf(duration);
    return '${clockOf(position)} / $end';
  }

  /// The right-hand end of a phone's seek bar: the film's length, or with [showRemaining]
  /// what is left of it (`-58:25`).
  String get clockEnd => showRemaining ? '-${clockOf(duration - position)}' : clockOf(duration);

  /// What the captions button shows on its corner: nothing while a subtitle is on screen.
  int get subtitleBadge => hasSubtitle ? 0 : subtitleOffers;
}

class ControlsActions {
  final VoidCallback onBack, onPlayPause, onMute, onFullscreen, onToggleSync;
  final VoidCallback? onPrevious, onNext, onPip, onCueSheet;

  /// A tap on the time readout: total length or time remaining.
  final VoidCallback? onToggleClock;

  /// Phones: lock the screen against touches, and turn it (auto, landscape, portrait). The
  /// buttons only draw where these are set (and "turn" only where the bar is wide enough: a
  /// phone held upright finds it in the More menu).
  final VoidCallback? onLock, onRotate;

  /// The second under the pointer on the seek bar, while it hovers or drags there.
  final ValueChanged<double>? onSeekHover;
  final ValueChanged<Duration> onSeekBy;
  final ValueChanged<double> onSeek, onScrub, onVolume;
  final VoidCallback onScrubEnd;
  final ValueChanged<AuditoriumMenu> onMenu;
  const ControlsActions({
    required this.onBack,
    required this.onPlayPause,
    required this.onMute,
    required this.onFullscreen,
    required this.onToggleSync,
    required this.onSeekBy,
    required this.onSeek,
    required this.onScrub,
    required this.onScrubEnd,
    required this.onVolume,
    required this.onMenu,
    this.onPrevious,
    this.onNext,
    this.onPip,
    this.onCueSheet,
    this.onToggleClock,
    this.onLock,
    this.onRotate,
    this.onSeekHover,
  });

  /// For previews and tests.
  static ControlsActions none() => ControlsActions(
    onBack: () {},
    onPlayPause: () {},
    onMute: () {},
    onFullscreen: () {},
    onToggleSync: () {},
    onSeekBy: (_) {},
    onSeek: (_) {},
    onScrub: (_) {},
    onScrubEnd: () {},
    onVolume: (_) {},
    onMenu: (_) {},
  );
}

String clockOf(double seconds) => shortClock(Duration(milliseconds: (seconds * 1000).round()));

class AuditoriumControls extends StatelessWidget {
  final ControlsData data;
  final ControlsActions actions;

  /// Extra content under the gate (the sync rule while it is open).
  final Widget? syncRule;

  /// The frame the seek bar shows above the pointer (the preview player's picture), when
  /// there is one; without it the bar shows the time alone.
  final Widget? seekPreview;
  const AuditoriumControls({
    super.key,
    required this.data,
    required this.actions,
    this.syncRule,
    this.seekPreview,
  });

  @override
  Widget build(BuildContext context) {
    final d = data;
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 720;
    // The play button in the middle steps aside for whatever would be drawn over it: an open
    // menu (a tap outside the menu only closes it, so the button could not be pressed
    // anyway) and, in a short room, the subtitle timing panel, which reaches that high.
    final centre =
        (!d.desktop || compact) && d.openMenu == null && !(d.syncOpen && size.height < kShortRoom);
    return Stack(
      fit: StackFit.expand,
      children: [
        Align(
          alignment: Alignment.topCenter,
          child: _TopBar(data: d, actions: actions),
        ),
        if (centre)
          Center(
            child: _CentreTransport(data: d, actions: actions),
          ),
        Align(
          alignment: Alignment.bottomCenter,
          child: _BottomBar(
            data: d,
            actions: actions,
            compact: compact,
            syncRule: syncRule,
            seekPreview: seekPreview,
          ),
        ),
      ],
    );
  }
}

class _Scrim extends StatelessWidget {
  final bool top;
  final Widget child;
  const _Scrim({required this.top, required this.child});

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: top ? Alignment.topCenter : Alignment.bottomCenter,
        end: top ? Alignment.bottomCenter : Alignment.topCenter,
        colors: const [Color(0xCC000000), Color(0x66000000), Color(0x00000000)],
        stops: const [0, 0.55, 1],
      ),
    ),
    child: child,
  );
}

class _TopBar extends StatelessWidget {
  final ControlsData data;
  final ControlsActions actions;
  const _TopBar({required this.data, required this.actions});

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final d = data;
    // A narrow phone (held upright) gives the title two lines and the words "Subtitles
    // matched" their room; "Turn the screen" is in the More menu there.
    final narrow = MediaQuery.sizeOf(context).width < 480;
    return _Scrim(
      top: true,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            Tokens.space2,
            Tokens.space2,
            Tokens.space2,
            Tokens.space8,
          ),
          child: Row(
            children: [
              CtlButton(
                icon: 'arrow-left',
                label: d.desktop ? 'Back to Home (Esc)' : 'Back to Home',
                onTap: actions.onBack,
              ),
              const SizedBox(width: Tokens.space2),
              Expanded(
                child: Text(
                  d.title,
                  maxLines: narrow ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: Txt.body(
                    narrow ? Tokens.textBase : Tokens.textLg,
                    p.ink,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              if (d.matched) ...[
                Tooltip(
                  message: 'These subtitles were made for this exact file',
                  child: Bulb(color: p.success, size: 7),
                ),
                const SizedBox(width: Tokens.space2),
                // A narrow phone keeps the bulb and gives the words' room to the title.
                if (!narrow) ...[
                  Text(
                    'Subtitles matched',
                    softWrap: false,
                    style: Txt.body(Tokens.textSm, p.success, weight: FontWeight.w500),
                  ),
                  const SizedBox(width: Tokens.space3),
                ],
              ],
              if (d.sleeping) ...[
                LucideIcon('timer', size: 18, color: p.accent),
                const SizedBox(width: Tokens.space3),
              ],
              if (d.pinned) ...[
                LucideIcon('pin', size: 18, color: p.accent),
                const SizedBox(width: Tokens.space3),
              ],
              if (actions.onRotate != null && !narrow)
                CtlButton(
                  icon: 'rotate-ccw-square',
                  label: 'Turn the screen (now: ${d.orientation.label.toLowerCase()})',
                  active: d.orientation != FilmOrientation.auto,
                  onTap: actions.onRotate,
                ),
              if (actions.onLock != null)
                CtlButton(icon: 'lock', label: 'Lock the screen', onTap: actions.onLock),
              if (d.showPip && actions.onPip != null)
                CtlButton(
                  icon: 'picture-in-picture-2',
                  label: 'Picture in picture',
                  onTap: actions.onPip,
                ),
              if (d.desktop && actions.onCueSheet != null)
                CtlText(text: '?', label: 'Keyboard shortcuts (?)', onTap: actions.onCueSheet),
            ],
          ),
        ),
      ),
    );
  }
}

/// Phones (and narrow windows): back, play, forward in the middle of the picture, with the
/// previous / next film either side when the folder (or the device library) has one. With
/// either present the row is 348 px (it fits a 360 px phone): a film with only a next one, or
/// only a previous one, keeps the other side's room empty, so the play button stays in the
/// middle of the picture.
class _CentreTransport extends StatelessWidget {
  final ControlsData data;
  final ControlsActions actions;
  const _CentreTransport({required this.data, required this.actions});

  @override
  Widget build(BuildContext context) {
    final previous = actions.onPrevious != null && data.hasPrevious;
    final next = actions.onNext != null && data.hasNext;
    const none = SizedBox(width: Tokens.targetMin, height: Tokens.targetMin);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (previous)
          CtlButton(icon: 'skip-back', label: 'Previous file', onTap: actions.onPrevious)
        else if (next)
          none,
        const SizedBox(width: Tokens.space4),
        _Jump(
          back: true,
          seconds: data.seekStep,
          onTap: () => actions.onSeekBy(Duration(seconds: -data.seekStep)),
          size: 56,
        ),
        const SizedBox(width: Tokens.space6),
        PlayButton(playing: data.playing, onTap: actions.onPlayPause, size: 68),
        const SizedBox(width: Tokens.space6),
        _Jump(
          back: false,
          seconds: data.seekStep,
          onTap: () => actions.onSeekBy(Duration(seconds: data.seekStep)),
          size: 56,
        ),
        const SizedBox(width: Tokens.space4),
        if (next)
          CtlButton(icon: 'skip-forward', label: 'Next file', onTap: actions.onNext)
        else if (previous)
          none,
      ],
    );
  }
}

/// Back / forward by the seek step: a circular arrow with the number inside (plain digits:
/// every font has them).
class _Jump extends StatelessWidget {
  final bool back;
  final int seconds;
  final VoidCallback onTap;
  final double size;
  const _Jump({
    required this.back,
    required this.seconds,
    required this.onTap,
    this.size = Tokens.targetMin,
  });

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    return Pressable(
      label: back ? 'Back $seconds seconds' : 'Forward $seconds seconds',
      tooltip: back ? 'Back $seconds s' : 'Forward $seconds s',
      onTap: onTap,
      radius: size / 2,
      builder: (context, s) => AnimatedContainer(
        duration: Tokens.durFast,
        width: size,
        height: size,
        decoration: BoxDecoration(shape: BoxShape.circle, color: pressWash(p, s)),
        child: Stack(
          alignment: Alignment.center,
          children: [
            LucideIcon(back ? 'rotate-ccw' : 'rotate-cw', size: size * 0.6, color: p.ink),
            Padding(
              padding: EdgeInsets.only(top: size * 0.04),
              child: Text('$seconds', style: Txt.mono(size * 0.2, p.ink, weight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  final ControlsData data;
  final ControlsActions actions;
  final bool compact;
  final Widget? syncRule, seekPreview;
  const _BottomBar({
    required this.data,
    required this.actions,
    required this.compact,
    this.syncRule,
    this.seekPreview,
  });

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    final d = data;
    final a = actions;
    // A phone carries the two times on the ends of the seek bar's own row (below), which
    // leaves this row to the buttons; a film whose length is not known yet has no bar to
    // stand beside, and keeps its one time here.
    final timesOnBar = !d.desktop && d.duration > 0;
    final clock = Text(d.clock, softWrap: false, style: Txt.mono(Tokens.textSm, p.ink));
    // A tap swaps the film's length for the time left (remembered in Settings).
    final time = a.onToggleClock == null || d.duration <= 0
        ? clock
        : Pressable(
            label: d.showRemaining ? 'Show the total length' : 'Show the time remaining',
            tooltip: d.showRemaining ? 'Show the total length' : 'Show the time remaining',
            onTap: a.onToggleClock,
            radius: Tokens.radiusFull,
            builder: (context, s) => AnimatedContainer(
              duration: Tokens.durFast,
              constraints: const BoxConstraints(minHeight: Tokens.targetMin),
              padding: const EdgeInsets.symmetric(horizontal: Tokens.space2),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Tokens.radiusFull),
                color: pressWash(p, s),
              ),
              child: Center(widthFactor: 1, child: clock),
            ),
          );
    final transport = <Widget>[
      if (!compact && d.desktop) ...[
        PlayButton(playing: d.playing, onTap: a.onPlayPause),
        const SizedBox(width: Tokens.space1),
        _Jump(
          back: true,
          seconds: d.seekStep,
          onTap: () => a.onSeekBy(Duration(seconds: -d.seekStep)),
        ),
        _Jump(
          back: false,
          seconds: d.seekStep,
          onTap: () => a.onSeekBy(Duration(seconds: d.seekStep)),
        ),
        if (a.onPrevious != null)
          CtlButton(
            icon: 'skip-back',
            label: 'Previous file (P)',
            onTap: d.hasPrevious ? a.onPrevious : null,
          ),
        if (a.onNext != null)
          CtlButton(
            icon: 'skip-forward',
            label: 'Next file (N)',
            onTap: d.hasNext ? a.onNext : null,
          ),
      ],
      if (d.desktop)
        VolumeControl(
          volume: d.volume,
          muted: d.muted,
          onChanged: a.onVolume,
          onMute: a.onMute,
          width: compact ? 72 : 104,
        )
      else
        CtlButton(
          icon: VolumeControl.iconFor(d.volume, muted: d.muted),
          label: d.muted ? 'Unmute' : 'Mute',
          onTap: a.onMute,
        ),
      if (!timesOnBar) ...[
        // The pressable clock brings its own side padding.
        if (identical(time, clock)) const SizedBox(width: Tokens.space2),
        time,
      ],
    ];
    final tools = <Widget>[
      // Only when there is something to say: subtitles in time need no chip (Subtitles ›
      // "Subtitles too early or late?" opens the rule), moved ones show by how much.
      if (d.delayMs != 0 || d.syncOpen)
        CtlText(
          // Without the unit where the row is a phone's width: with a loop chip beside it,
          // the tools must still fit one line.
          text: 'Subs ${formatDelay(d.delayMs)}${compact ? '' : ' s'}',
          label: 'Subtitle timing: ${spokenDelay(d.delayMs)}${d.desktop ? ' (J / K)' : ''}',
          active: d.syncOpen,
          onTap: a.onToggleSync,
        ),
      if (d.loopA != null)
        CtlText(
          text: d.loopB == null ? 'A-' : 'A-B',
          label: d.loopB == null ? 'Loop start set (L)' : 'Looping (L to clear)',
          active: true,
          onTap: () => a.onMenu(AuditoriumMenu.more),
        ),
      CtlBadge(
        busy: d.subtitlesBusy,
        count: d.subtitleBadge,
        child: CtlButton(
          icon: 'captions',
          // The mark on the corner is a picture: the label says what it means.
          label: d.subtitlesBusy
              ? 'Subtitles (S): looking for subtitles'
              : d.subtitleBadge > 0
              ? 'Subtitles (S): ${d.subtitleBadge} found online'
              : 'Subtitles (S)',
          active:
              d.hasSubtitle ||
              d.openMenu == AuditoriumMenu.subtitles ||
              d.openMenu == AuditoriumMenu.secondSubtitle,
          onTap: () => a.onMenu(AuditoriumMenu.subtitles),
        ),
      ),
      CtlButton(
        icon: 'audio-lines',
        label: 'Audio track (A)',
        active: d.openMenu == AuditoriumMenu.audio || d.openMenu == AuditoriumMenu.sound,
        onTap: () => a.onMenu(AuditoriumMenu.audio),
      ),
      CtlText(
        text: speedLabel(d.rate),
        label: 'Speed ([ / ])',
        active: d.rate != 1 || d.openMenu == AuditoriumMenu.speed,
        onTap: () => a.onMenu(AuditoriumMenu.speed),
      ),
      if (!compact)
        CtlButton(
          icon: 'scan',
          label: 'Picture: ${d.fit.label}',
          active:
              d.fit != PictureFit.fit ||
              d.pictureAdjusted ||
              d.openMenu == AuditoriumMenu.picture ||
              d.openMenu == AuditoriumMenu.adjust,
          onTap: () => a.onMenu(AuditoriumMenu.picture),
        ),
      CtlButton(
        icon: 'ellipsis-vertical',
        label: 'More',
        active: d.openMenu == AuditoriumMenu.more,
        onTap: () => a.onMenu(AuditoriumMenu.more),
      ),
      if (d.desktop)
        CtlButton(
          icon: d.fullscreen ? 'minimize-2' : 'maximize-2',
          label: d.fullscreen ? 'Exit fullscreen (F)' : 'Fullscreen (F)',
          onTap: a.onFullscreen,
        ),
    ];
    // A phone's strip is thinner than a fingertip: its touch area reaches up into the scrim
    // above it (which gives up as much padding, so nothing below moves).
    final strip = d.desktop ? Tokens.gateHeightDesktop : Tokens.gateHeight * 0.7;
    final hit = d.desktop || strip >= Tokens.targetMin ? strip : Tokens.targetMin;
    final gate = FilmGate(
      position: d.position,
      duration: d.duration,
      buffered: d.buffered,
      buffering: d.buffering,
      detents: d.detents,
      chapterTitles: d.chapterTitles,
      loopA: d.loopA,
      loopB: d.loopB,
      height: strip,
      hitHeight: hit,
      onSeek: a.onSeek,
      onScrub: a.onScrub,
      onScrubEnd: a.onScrubEnd,
      onPreview: a.onSeekHover,
      preview: seekPreview,
    );
    // Every digit as wide as the next (the font is monospaced), so a box the width of the
    // film's length holds any time in it and the bar never changes length as the clock runs.
    final widest = clockOf(d.duration).replaceAll(RegExp(r'\d'), '0');
    final ends = Txt.mono(Tokens.textSm, p.ink);
    return _Scrim(
      top: false,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            Tokens.space4,
            Tokens.space10 - (hit - strip),
            Tokens.space4,
            Tokens.space2,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?syncRule,
              if (timesOnBar)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    _BarTime(
                      text: clockOf(d.position),
                      widest: widest,
                      style: ends,
                      band: strip,
                      height: hit,
                      alignment: Alignment.centerRight,
                    ),
                    const SizedBox(width: Tokens.space2),
                    Expanded(child: gate),
                    // A tap swaps the film's length for the time left, as the desktop clock does.
                    Pressable(
                      label: d.showRemaining ? 'Show the total length' : 'Show the time remaining',
                      onTap: a.onToggleClock,
                      radius: Tokens.radiusFull,
                      builder: (context, s) => AnimatedContainer(
                        duration: Tokens.durFast,
                        padding: const EdgeInsets.symmetric(horizontal: Tokens.space2),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(Tokens.radiusFull),
                          color: pressWash(p, s),
                        ),
                        child: _BarTime(
                          text: d.clockEnd,
                          widest: d.showRemaining ? '-$widest' : widest,
                          style: ends,
                          band: strip,
                          height: hit,
                          alignment: Alignment.centerLeft,
                        ),
                      ),
                    ),
                  ],
                )
              else
                gate,
              const SizedBox(height: Tokens.space1),
              // Two groups; on a narrow phone the tools wrap under the transport, never overflow.
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(mainAxisSize: MainAxisSize.min, children: transport),
                    Row(mainAxisSize: MainAxisSize.min, children: tools),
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

/// One of the two times at the ends of a phone's seek bar. It is as tall as the bar's touch
/// area ([height]) and sets its words level with the line, which is drawn in the lowest
/// [band] of it; as wide as [widest], whatever the time reads now.
class _BarTime extends StatelessWidget {
  final String text, widest;
  final TextStyle style;
  final double band, height;
  final Alignment alignment;
  const _BarTime({
    required this.text,
    required this.widest,
    required this.style,
    required this.band,
    required this.height,
    required this.alignment,
  });

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Align(
      alignment: Alignment.bottomCenter,
      widthFactor: 1,
      child: SizedBox(
        height: band,
        child: Stack(
          alignment: alignment,
          children: [
            ExcludeSemantics(
              child: Opacity(opacity: 0, child: Text(widest, softWrap: false, style: style)),
            ),
            Text(text, softWrap: false, style: style),
          ],
        ),
      ),
    ),
  );
}
