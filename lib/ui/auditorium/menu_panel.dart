// The open menu's rows, built from the live session, the track lists and Settings. One panel,
// eleven menus: the five the bar opens and the lists those open in turn (chapters, sleep,
// second subtitle, sound, adjust picture, repeat).
//
// The 10 Hz rule: the panel watches the playback stream through ONE `select` (tracks, the
// selected ids, the rate, the current chapter), so a tick that only moves the clock rebuilds
// nothing here and a slider being dragged is never rebuilt from under the thumb.
//
// A list opened from another (More → Picture) slides in from the right as the one it came
// from fades out to the left, and back the other way: the viewer sees where they went.
import 'dart:async';
import 'dart:io' show Platform;

// Flutter has a RepeatMode of its own (animations); ours is the Settings one.
import 'package:flutter/widgets.dart' hide RepeatMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../engine/models/models.dart';
import '../../engine/picture.dart';
import '../../engine/playback.dart';
import '../../engine/sentences.dart' show kUnknownLanguage, languageName;
import '../../engine/tickets.dart' show thousands;
import '../../platform/window.dart';
import '../../player/engine.dart';
import '../../state/providers.dart';
import '../../state/session.dart';
import '../../theme/house.dart';
import '../../theme/tokens.dart';
import '../booth/booth_sheet.dart' show BoothSection, boothStartProvider;
import '../components/appear.dart';
import '../components/kit.dart';
import 'controls/controls_bar.dart';
import 'controls/widgets.dart';

/// `English · Director's commentary`, or [fallback] for a track that says nothing about
/// itself. The language is said in words, never as the container's code (`eng`, `EN`); a
/// track marked "undetermined" has none, and a title that only repeats the language is not
/// said twice.
String trackName(String? language, String? title, {required String fallback}) {
  final tag = language?.trim().toLowerCase() ?? '';
  final lang = tag.isEmpty || tag == 'und' ? null : languageName(tag);
  final name = title?.trim() ?? '';
  final parts = [?lang, if (name.isNotEmpty && name.toLowerCase() != lang?.toLowerCase()) name];
  return parts.isEmpty ? fallback : parts.join(' · ');
}

/// The row of the subtitles Marquee found or was handed: `English · downloaded`, or
/// `English · next to the video` for a file that was already beside it.
String attachedSubtitleLabel(String language, {required bool sidecar}) =>
    '${trackName(language, null, fallback: 'Subtitles')} · '
    '${sidecar ? 'next to the video' : 'downloaded'}';

/// The one name of the subtitle panel (timing, look), wherever a menu offers it.
const String kSubtitleOptions = 'Subtitle options…';

/// The Subtitles menu's way to the search, which is the same panel opened at its search.
const String kFindSubtitlesOnline = 'Find subtitles online…';

/// The heading over the subtitles a search has already found for this video.
const String kFoundOnline = 'Found online';

/// How many found subtitles the menu offers; the rest are in the panel.
const int kFoundOnlineRows = 3;

/// A found subtitle's row: `English · made for this file`, or `English · by name` for one
/// matched by the file's name only (its timing was never checked against this file).
String foundSubtitleLabel(SubtitleCandidate c) =>
    '${trackName(c.language, null, fallback: kUnknownLanguage)} · '
    '${c.moviehashMatch ? 'made for this file' : 'by name'}';

/// What is said beside it: how many people downloaded it (`48,210 downloads`), when known.
String? foundSubtitleDetail(SubtitleCandidate c) => switch (c.downloadCount) {
  <= 0 => null,
  1 => '1 download',
  final n => '${thousands(n)} downloads',
};

/// The Subtitles menu's own way to the timing rule, in the words of the complaint.
const String kSubtitleTiming = 'Subtitles too early or late?';

/// `+0.15 s`, `-0.05 s`, `0.00 s`.
String delayLabel(int ms) {
  final sign = ms > 0 ? '+' : (ms < 0 ? '-' : '');
  return '$sign${(ms.abs() / 1000).toStringAsFixed(2)} s';
}

/// `+12`, `-4`, `0`.
String _signed(int v) => v > 0 ? '+$v' : '$v';

bool _isTrack(String? id) => id != null && id.isNotEmpty && id != 'no' && id != 'auto';

int? _currentChapter(List<Chapter> chapters, Duration position) {
  int? current;
  final at = position.inMilliseconds / 1000;
  for (final c in chapters) {
    if (c.startSeconds <= at) current = c.index;
  }
  return current;
}

class MenuPanel extends StatefulWidget {
  final AuditoriumMenu menu;
  final bool canGoBack, desktop;
  final double maxHeight;
  final VoidCallback onBack, onClose, onPickSubtitle, onBooth, onCueSheet, onDetails;

  /// Opens the subtitle timing rule (Subtitles › "Subtitles too early or late?").
  final VoidCallback onSync;

  /// Phones: shows the picture of the touch gestures again. Null where there are none.
  final VoidCallback? onGestures;

  /// Phones: turns the screen for this film ([orientation] is how it is held now). The top
  /// bar has the button too, but not on a phone held upright, where the title needs the room.
  final VoidCallback? onRotate;
  final FilmOrientation orientation;

  /// The sideways phone's sheet: the panel takes all of [maxHeight] (see `MenuSlot`).
  final bool fill;
  final ValueChanged<AuditoriumMenu> onOpen;
  const MenuPanel({
    super.key,
    required this.menu,
    required this.canGoBack,
    required this.desktop,
    required this.maxHeight,
    required this.onBack,
    required this.onClose,
    required this.onOpen,
    required this.onPickSubtitle,
    required this.onBooth,
    required this.onCueSheet,
    required this.onDetails,
    required this.onSync,
    this.onGestures,
    this.onRotate,
    this.orientation = FilmOrientation.auto,
    this.fill = false,
  });

  @override
  State<MenuPanel> createState() => _MenuPanelState();
}

class _MenuPanelState extends State<MenuPanel> {
  /// The lists this one was opened from, nearest last: a step to the last of them is a step
  /// back, anything else a step in.
  final _trail = <AuditoriumMenu>[];

  /// The list on its way out, and whether the step that sent it was a step back.
  AuditoriumMenu? _leaving;
  bool _back = false;

  /// False until the first step: the panel's own entrance brings the first list in.
  bool _stepped = false;

  /// One key a list, for as long as the panel is open: the list that leaves moves out of the
  /// layout (see [build]), and must take its state along or it would be gone in one frame
  /// instead of fading out.
  final _pages = <AuditoriumMenu, GlobalKey>{};

  @override
  void didUpdateWidget(MenuPanel old) {
    super.didUpdateWidget(old);
    final next = widget.menu;
    if (next == old.menu) return;
    _stepped = true;
    if (_trail.isNotEmpty && _trail.last == next) {
      _trail.removeLast();
      _back = true;
    } else {
      _trail.add(old.menu);
      _back = false;
    }
    if (!widget.canGoBack) _trail.clear();
    _leaving = old.menu;
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.menu;
    final leaving = _leaving == current ? null : _leaving;
    // In from the right and out to the left on the way in; mirrored on the way back.
    final enter = _back ? AppearStyle.submenu.mirrored : AppearStyle.submenu;
    final exit = _back ? AppearStyle.submenu : AppearStyle.submenu.mirrored;
    Widget page(AuditoriumMenu m) => Appear(
      key: _pages.putIfAbsent(m, GlobalKey.new),
      show: m == current,
      style: m == current ? enter : exit,
      appearOnMount: _stepped,
      onHidden: () {
        if (mounted && _leaving == m) setState(() => _leaving = null);
      },
      child: _MenuPage(panel: widget, menu: m),
    );
    return Stack(
      clipBehavior: Clip.none,
      fit: widget.fill ? StackFit.expand : StackFit.loose,
      alignment: Alignment.bottomRight,
      children: [
        // Out of the layout: the panel is at once the size of the list that is arriving.
        if (leaving != null)
          if (widget.fill)
            Positioned.fill(child: page(leaving))
          else
            Positioned(right: 0, bottom: 0, child: page(leaving)),
        page(current),
      ],
    );
  }
}

/// A heading between two groups of rows in a menu ("Found online").
class _MenuHeading extends StatelessWidget {
  final String text;
  const _MenuHeading(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Tokens.space4, Tokens.space2, Tokens.space4, Tokens.space1),
    child: Semantics(
      header: true,
      child: Text(text.toUpperCase(), style: Txt.label(House.paletteOf(context).inkFaint)),
    ),
  );
}

/// One list of the panel, built from the live session.
class _MenuPage extends ConsumerWidget {
  final MenuPanel panel;
  final AuditoriumMenu menu;
  const _MenuPage({required this.panel, required this.menu});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final MenuPanel(
      :canGoBack,
      :desktop,
      :maxHeight,
      :onBack,
      :onClose,
      :onOpen,
      :onPickSubtitle,
      :onBooth,
      :onCueSheet,
      :onDetails,
      :onSync,
      :onGestures,
      :onRotate,
      :orientation,
      :fill,
    ) = panel;
    final s = ref.watch(sessionProvider);
    if (s == null) return const SizedBox.shrink();
    final e = s.engine;
    final n = ref.read(sessionProvider.notifier);
    // The track lists are the engine's own cached ones (identical between ticks), so this
    // record only differs when something a menu shows has changed.
    final pb = ref.watch(
      playbackProvider.select((v) {
        final pb = v.value ?? e.snapshot;
        return (
          audio: pb.audioTracks,
          subs: pb.subtitleTracks,
          aid: pb.audioId,
          sid: pb.subtitleId,
          sid2: pb.secondarySubtitleId,
          rate: pb.rate,
          chapter: menu == AuditoriumMenu.chapters
              ? _currentChapter(s.chapters, pb.position)
              : null,
        );
      }),
    );
    final st = ref.watch(
      settingsValueProvider.select((x) => (fx: x.audioFx, repeat: x.repeat, hw: x.hwdec != 'no')),
    );
    final pic = s.picture;

    void then(Future<void> Function() f) {
      unawaited(f());
      onClose();
    }

    void edit(Settings Function(Settings) f) =>
        unawaited(ref.read(settingsProvider.notifier).edit(f));
    void picture(PictureAdjust next) => unawaited(n.setPicture(next));
    List<Widget> list(List<MenuEntry> entries) => [for (final x in entries) MenuRow(entry: x)];
    Widget slider(HouseSlider child) => Padding(
      padding: const EdgeInsets.fromLTRB(Tokens.space1, Tokens.space2, Tokens.space1, 0),
      child: child,
    );

    final attached = s.threading.attached;
    final attachedId = attached is ExternalSubtitle ? e.externalIdFor(attached.path) : null;
    // A second subtitle is text drawn at the top: any text track but the one already showing.
    final seconds = [
      for (final t in pb.subs)
        if (t.id != pb.sid && !isBitmapSubtitle(t)) t,
    ];
    final second = pb.subs.where((t) => t.id == pb.sid2).firstOrNull;

    /// The subtitle panel, opened at the part the row names.
    void booth(BoothSection at) {
      ref.read(boothStartProvider.notifier).set(at);
      onBooth();
    }

    // What the search found for this video and the viewer has not taken: the best three,
    // one tap away. (The one that is already attached has its own row among the tracks.)
    final picked = attached is ExternalSubtitle ? s.threading.picked?.candidate : null;
    final found = [
      for (final c in s.threading.candidates)
        if (picked == null ||
            c.candidate.provider != picked.provider ||
            c.candidate.id != picked.id)
          c,
    ].take(kFoundOnlineRows).toList();

    final (String title, List<Widget> rows) = switch (menu) {
      AuditoriumMenu.subtitles => (
        'Subtitles',
        [
          ...list([
            MenuEntry('Off', selected: !_isTrack(pb.sid), onTap: () => then(n.subtitlesOff)),
            if (attached is ExternalSubtitle)
              MenuEntry(
                attachedSubtitleLabel(
                  attached.language,
                  sidecar: attached.provider == SubtitleProvider.sidecar,
                ),
                // Found by name only: its timing was never checked against this file.
                detail: attached.syncedByHash ? null : 'check timing',
                selected: attachedId != null && pb.sid == attachedId,
                onTap: () => then(n.useAttachedSubtitle),
              ),
            for (final t in pb.subs.where((t) => t.id != attachedId))
              MenuEntry(
                trackName(
                  t.language,
                  t.title,
                  fallback: e.isExternal(t.id) ? 'Subtitle file' : 'Track ${t.id}',
                ),
                selected: t.id == pb.sid,
                onTap: () => then(() => n.selectSubtitle(t.id)),
              ),
            if (seconds.isNotEmpty || _isTrack(pb.sid2))
              MenuEntry(
                'Second subtitle',
                icon: 'captions',
                detail: second == null
                    ? null
                    : trackName(second.language, null, fallback: 'Track ${second.id}'),
                opens: true,
                onTap: () => onOpen(AuditoriumMenu.secondSubtitle),
              ),
            // Only with subtitles to move (or already moved): the most common complaint about
            // them gets a row of its own, straight to the rule.
            if (_isTrack(pb.sid) || s.delayMs != 0)
              MenuEntry(
                kSubtitleTiming,
                icon: 'timer',
                detail: s.delayMs == 0 ? null : delayLabel(s.delayMs),
                onTap: onSync,
              ),
          ]),
          // A tap downloads that one (the only thing in this menu that uses up a download).
          // No hairline over the heading: on a small phone held sideways every row down to
          // "Subtitle options…" has to fit without scrolling, and the heading divides enough.
          if (found.isNotEmpty) ...[
            const _MenuHeading(kFoundOnline),
            ...list([
              for (final c in found)
                MenuEntry(
                  foundSubtitleLabel(c.candidate),
                  icon: 'download',
                  detail: foundSubtitleDetail(c.candidate),
                  onTap: () => then(() => n.pick(c)),
                ),
            ]),
          ],
          ...list([
            MenuEntry(
              kFindSubtitlesOnline,
              icon: 'search',
              onTap: () => booth(BoothSection.search),
            ),
            MenuEntry(
              kSubtitleOptions,
              icon: 'sliders-horizontal',
              onTap: () => booth(BoothSection.timing),
            ),
            MenuEntry('Load subtitle file…', icon: 'file-plus', onTap: onPickSubtitle),
          ]),
        ],
      ),
      AuditoriumMenu.secondSubtitle => (
        'Second subtitle',
        list([
          MenuEntry(
            'Off',
            selected: !_isTrack(pb.sid2),
            onTap: () => then(() => n.setSecondSubtitle(null)),
          ),
          for (final t in seconds)
            MenuEntry(
              trackName(
                t.language,
                t.title,
                fallback: e.isExternal(t.id) ? 'Subtitle file' : 'Track ${t.id}',
              ),
              selected: t.id == pb.sid2,
              onTap: () => then(() => n.setSecondSubtitle(t.id)),
            ),
        ]),
      ),
      AuditoriumMenu.audio => (
        'Audio',
        [
          ...list([
            for (final t in pb.audio)
              MenuEntry(
                trackName(t.language, t.title, fallback: 'Track ${t.id}'),
                detail: [
                  if (t.channels != null) t.channels!,
                  if (t.codec != null) t.codec!.toUpperCase(),
                ].join(' · '),
                selected: t.id == pb.aid,
                onTap: () => then(() => n.selectAudio(t.id)),
              ),
            if (pb.audio.isEmpty) const MenuEntry('No audio tracks'),
          ]),
          const MenuDivider(),
          MenuRow(
            entry: MenuEntry(
              'Sound',
              icon: 'sliders-horizontal',
              detail: st.fx.preset.label,
              opens: true,
              onTap: () => onOpen(AuditoriumMenu.sound),
            ),
          ),
          MenuToggle(
            label: 'Even out loud and quiet parts',
            value: st.fx.normalize,
            onChanged: (v) => edit((x) => x.copyWith(audioNormalize: v)),
          ),
          // Sound out of step with the picture: 50 ms at a time, right here.
          MenuStepper(
            label: 'Audio delay',
            valueText: delayLabel(s.audioDelayMs),
            active: s.audioDelayMs != 0,
            minusLabel: 'Audio 50 ms earlier',
            plusLabel: 'Audio 50 ms later',
            onMinus: () => unawaited(n.setAudioDelay(s.audioDelayMs - 50)),
            onPlus: () => unawaited(n.setAudioDelay(s.audioDelayMs + 50)),
            onReset: s.audioDelayMs == 0 ? null : () => unawaited(n.setAudioDelay(0)),
          ),
        ],
      ),
      // Stays open: a profile is chosen by ear, one after another.
      AuditoriumMenu.sound => (
        'Sound',
        list([
          for (final preset in EqPreset.values)
            MenuEntry(
              preset.label,
              selected: st.fx.preset == preset,
              onTap: () => edit((x) => x.copyWith(eqPreset: preset)),
            ),
        ]),
      ),
      AuditoriumMenu.speed => (
        'Speed',
        [
          ...list([
            for (final r in kSpeeds)
              MenuEntry(
                r == 1 ? 'Normal' : speedLabel(r),
                detail: r == 1 ? '1×' : null,
                selected: (pb.rate - r).abs() < 0.01,
                onTap: () => then(() => n.setRate(r)),
              ),
          ]),
          const MenuDivider(),
          slider(
            HouseSlider(
              label: 'Fine speed',
              value: pb.rate,
              min: kMinSpeed,
              max: kMaxSpeed,
              divisions: ((kMaxSpeed - kMinSpeed) / kSpeedStep).round(),
              valueText: speedLabel(snapSpeed(pb.rate)),
              onChanged: (v) => unawaited(n.setRate(snapSpeed(v))),
            ),
          ),
        ],
      ),
      AuditoriumMenu.picture => (
        'Picture',
        [
          ...list([
            for (final f in PictureFit.values)
              MenuEntry(
                f.label,
                selected: s.fit == f,
                onTap: () {
                  n.setFit(f);
                  onClose();
                },
              ),
          ]),
          const MenuDivider(),
          MenuRow(
            entry: MenuEntry(
              'Rotate 90°',
              icon: 'rotate-cw',
              detail: pic.rotation == 0 ? null : '${pic.rotation}°',
              onTap: () => picture(pic.rotated),
            ),
          ),
          MenuStepper(
            label: 'Zoom',
            icon: 'zoom-in',
            valueText: '${pic.zoomPercent} %',
            active: pic.zoom != 0,
            minusLabel: 'Zoom out',
            plusLabel: 'Zoom in',
            onMinus: pic.zoom <= PictureAdjust.minZoom
                ? null
                : () => picture(pic.zoomedBy(-PictureAdjust.zoomStep)),
            onPlus: pic.zoom >= PictureAdjust.maxZoom
                ? null
                : () => picture(pic.zoomedBy(PictureAdjust.zoomStep)),
            onReset: pic.zoom == 0 ? null : () => picture(pic.copyWith(zoom: 0)),
          ),
          MenuToggle(
            label: 'Fix comb lines (deinterlace)',
            value: pic.deinterlace,
            onChanged: (v) => picture(pic.copyWith(deinterlace: v)),
          ),
          // The fix for a picture that flickers or comes out green: at once, on this video,
          // and kept as the setting.
          MenuToggle(
            label: 'Hardware decoding',
            value: st.hw,
            onChanged: (v) => unawaited(n.setHardwareDecoding(v)),
          ),
          MenuRow(
            entry: MenuEntry(
              'Adjust picture',
              icon: 'sliders-horizontal',
              detail: pic.hasLevels ? 'ON' : null,
              opens: true,
              onTap: () => onOpen(AuditoriumMenu.adjust),
            ),
          ),
        ],
      ),
      AuditoriumMenu.adjust => (
        'Adjust picture',
        [
          for (final (label, value, set) in <(String, int, PictureAdjust Function(int))>[
            ('Brightness', pic.brightness, (v) => pic.copyWith(brightness: v)),
            ('Contrast', pic.contrast, (v) => pic.copyWith(contrast: v)),
            ('Saturation', pic.saturation, (v) => pic.copyWith(saturation: v)),
            ('Gamma', pic.gamma, (v) => pic.copyWith(gamma: v)),
          ])
            slider(
              HouseSlider(
                label: label,
                value: value.toDouble(),
                min: PictureAdjust.minLevel.toDouble(),
                max: PictureAdjust.maxLevel.toDouble(),
                divisions: PictureAdjust.maxLevel - PictureAdjust.minLevel,
                valueText: _signed(value),
                onChanged: (v) => picture(set(v.round())),
              ),
            ),
          MenuRow(
            entry: MenuEntry(
              'Reset',
              icon: 'rotate-ccw',
              onTap: pic.hasLevels ? () => picture(pic.levelsReset) : null,
            ),
          ),
        ],
      ),
      AuditoriumMenu.chapters => (
        'Chapters',
        list([
          for (final c in s.chapters)
            MenuEntry(
              c.title?.trim().isNotEmpty ?? false ? c.title! : 'Chapter ${c.index + 1}',
              detail: clockOf(c.startSeconds),
              selected: pb.chapter == c.index,
              onTap: () =>
                  then(() => e.seekTo(Duration(milliseconds: (c.startSeconds * 1000).round()))),
            ),
        ]),
      ),
      AuditoriumMenu.sleep => (
        'Sleep timer',
        list([
          for (final t in SleepTimer.values)
            MenuEntry(
              t.label,
              selected: s.sleep == t,
              onTap: () {
                n.setSleep(t);
                onClose();
              },
            ),
        ]),
      ),
      AuditoriumMenu.repeat => (
        'Repeat',
        list([
          for (final mode in RepeatMode.values)
            MenuEntry(
              mode.label,
              selected: st.repeat == mode,
              onTap: () {
                edit((x) => x.copyWith(repeat: mode));
                onClose();
              },
            ),
        ]),
      ),
      AuditoriumMenu.more => (
        'More',
        list([
          if (s.chapters.isNotEmpty)
            MenuEntry(
              'Chapters',
              icon: 'list',
              detail: '${s.chapters.length}',
              opens: true,
              onTap: () => onOpen(AuditoriumMenu.chapters),
            ),
          MenuEntry(
            s.looping
                ? 'Clear the A-B loop'
                : (s.loopA != null ? 'Set loop end (B)' : 'Set loop start (A)'),
            icon: 'repeat',
            detail: desktop ? 'L' : null,
            onTap: () => then(n.toggleLoop),
          ),
          MenuEntry(
            'Repeat',
            icon: 'repeat-1',
            detail: switch (st.repeat) {
              RepeatMode.off => null,
              RepeatMode.one => 'THIS VIDEO',
              RepeatMode.all => 'FOLDER',
            },
            opens: true,
            onTap: () => onOpen(AuditoriumMenu.repeat),
          ),
          MenuEntry('Screenshot', icon: 'camera', onTap: () => then(n.screenshot)),
          MenuEntry(
            'Sleep timer',
            icon: 'timer',
            detail: s.sleep == SleepTimer.off ? null : s.sleep.label,
            opens: true,
            onTap: () => onOpen(AuditoriumMenu.sleep),
          ),
          MenuEntry(
            'Picture',
            icon: 'scan',
            detail: s.fit.label,
            opens: true,
            onTap: () => onOpen(AuditoriumMenu.picture),
          ),
          // Stays open: each tap turns it once more (follow the video, landscape, portrait).
          if (onRotate != null)
            MenuEntry(
              'Turn the screen',
              icon: 'rotate-ccw-square',
              detail: orientation == FilmOrientation.auto ? 'Auto' : orientation.label,
              onTap: onRotate,
            ),
          MenuEntry('Video details', icon: 'info', detail: desktop ? 'I' : null, onTap: onDetails),
          // Windows only: a phone has picture in picture for this.
          if (Platform.isWindows)
            MenuEntry(
              'Keep on top',
              icon: 'pin',
              detail: ref.watch(pinnedProvider) ? 'ON' : 'T',
              selected: ref.watch(pinnedProvider),
              onTap: () {
                ref.read(pinnedProvider.notifier).toggle();
                onClose();
              },
            ),
          MenuEntry('Load subtitle file…', icon: 'file-plus', onTap: onPickSubtitle),
          MenuEntry(
            kSubtitleOptions,
            icon: 'sliders-horizontal',
            detail: desktop ? 'S' : null,
            onTap: () => booth(BoothSection.top),
          ),
          if (desktop)
            MenuEntry('Keyboard shortcuts', icon: 'info', detail: '?', onTap: onCueSheet),
          if (onGestures != null) MenuEntry('Touch gestures', icon: 'info', onTap: onGestures),
          // The video waits (paused) while Settings is open, and plays again on the way back.
          MenuEntry(
            'Settings',
            icon: 'settings-2',
            onTap: () {
              onClose();
              ref.read(roomProvider.notifier).go(Room.ticketOffice);
            },
          ),
        ]),
      ),
    };
    return ControlMenu(
      title: title,
      rows: rows,
      onBack: canGoBack ? onBack : null,
      onClose: onClose,
      maxHeight: maxHeight,
      fill: fill,
    );
  }
}
