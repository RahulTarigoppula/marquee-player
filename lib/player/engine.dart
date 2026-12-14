// The single media_kit Player + VideoController, and the mpv property bridge (§8.1).
// Load-bearing: never set vo=mediacodec_embed (it silently disables libass on Android).
import 'dart:async';
import 'dart:io' show Directory, File, FileSystemEntityType, Platform;
import 'dart:typed_data';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import '../engine/audio_fx.dart';
import '../engine/emit_throttle.dart';
import '../engine/models/media.dart';
import '../engine/models/settings.dart';
import '../engine/picture.dart';
import '../engine/picture_quality.dart';
import '../engine/playback.dart';
import '../engine/seek_plan.dart';
import '../engine/sub_text.dart';
import '../platform/marks.dart';
import 'output_size.dart';

const Duration kStreamThrottle = Duration(milliseconds: 100); // 10 Hz, never 60

class PlaybackState {
  final Duration position;
  final Duration duration;
  final Duration buffer;
  final bool playing;
  final bool buffering;
  final bool completed;
  final double rate;
  final double volume;
  final bool muted;
  final List<AudioTrack> audioTracks;
  final List<SubtitleTrack> subtitleTracks;

  /// mpv's own `aid` / `sid` ('no' when off). media_kit only knows what WE selected, so the
  /// engine observes these instead: they are the truth, auto-selection included.
  final String? audioId;
  final String? subtitleId;

  /// mpv's `secondary-sid`: a second text subtitle drawn at the top ('no' when off).
  final String? secondarySubtitleId;
  final int width, height;
  final String? error;

  const PlaybackState({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffer = Duration.zero,
    this.playing = false,
    this.buffering = false,
    this.completed = false,
    this.rate = 1,
    this.volume = 100,
    this.muted = false,
    this.audioTracks = const [],
    this.subtitleTracks = const [],
    this.audioId,
    this.subtitleId,
    this.secondarySubtitleId,
    this.width = 0,
    this.height = 0,
    this.error,
  });

  AudioTrack? get audio => audioTracks.where((t) => t.id == audioId).firstOrNull;
  SubtitleTrack? get subtitle => subtitleTracks.where((t) => t.id == subtitleId).firstOrNull;

  bool get hasSubtitle => _isTrack(subtitleId);

  bool get hasSecondarySubtitle => _isTrack(secondarySubtitleId);

  static bool _isTrack(String? id) => id != null && id.isNotEmpty && id != 'no' && id != 'auto';
}

/// A subtitle drawn as a bitmap (PGS, VobSub, DVB): libass is not involved.
bool isBitmapSubtitle(SubtitleTrack? t) {
  if (t == null) return false;
  if (t.image == true) return true;
  final c = (t.codec ?? '').toLowerCase();
  return c.contains('pgs') || c.contains('dvd') || c.contains('dvb') || c.contains('vobsub');
}

class PlayerEngine {
  final Player player;
  late final VideoController controller;
  final _state = StreamController<PlaybackState>.broadcast();
  final _subs = <StreamSubscription<Object?>>[];
  bool _disposed = false;

  /// When snapshots go out (see [EmitThrottle]): the first change at once, position ticks at
  /// most one per [kStreamThrottle], and what the viewer did with their hand immediately.
  late final _emit = EmitThrottle(kStreamThrottle, () {
    if (!_disposed) _state.add(snapshot);
  });

  /// Which seeks mpv is sent (see [SeekPlanner]), and the place the viewer asked for until
  /// mpv is there.
  late final _seek = SeekPlanner(
    send: (command) => _seekSent = _sendSeek(command),
    position: () => player.state.position,
    duration: () => player.state.duration,
    paused: () => !player.state.playing,
    onPending: _flush,
    onIssued: () => mark(Mark.seekIssued),
    onLanded: () => mark(Mark.seekLanded),
  );
  Future<void> _seekSent = Future.value();
  String? _lastError;
  String? _aid;
  String? _sid;
  String? _sid2;
  bool _muted = false;

  /// What mpv was last sent, so a slider drag sets one property, not seven.
  final _pictureSent = {...PictureAdjust.neutral.mpvProperties};

  /// The `af` chain mpv accepted ('' = none).
  String _audioFx = '';

  /// path → mpv track id of every external file we `sub-add`ed, so a second attach of the
  /// same file selects the existing track instead of adding a duplicate.
  final _external = <String, String>{};

  /// Android only: the selected subtitle is drawn by Flutter instead of libass. That is every
  /// plain text subtitle (libass draws into a surface the size of the film, so its text is
  /// soft on a phone; Flutter draws at the screen's resolution), and any text in a script the
  /// one bundled font cannot draw (libass shows tofu for Arabic, Hindi, CJK, …). The rule is
  /// [subtitleDrawnByFlutter]; styled (ASS) and picture subtitles stay with mpv.
  final systemFontSubtitles = EngineFlag();

  /// This film has shown text the bundled font cannot draw. It stays true for the film: a
  /// track that needed the phone's fonts once will need them again.
  bool _otherScript = false;

  /// mpv's `sub-text-ass` for the primary subtitle; null until this libmpv reports one.
  String? _assText;
  SubtitleCue _cue = SubtitleCue.empty;
  final _cues = StreamController<SubtitleCue>.broadcast();
  String? _subVisibility;

  /// Loads libmpv (a large native library) once. main() calls it after the first frame so
  /// the Lobby never waits for it; the first film calls it too, in case it comes sooner.
  static void ensureInitialized() {
    if (_libraryReady) return;
    MediaKit.ensureInitialized();
    _libraryReady = true;
  }

  static bool _libraryReady = false;

  static Player _newPlayer() {
    ensureInitialized();
    return Player(
      configuration: const PlayerConfiguration(
        title: 'Marquee',
        libass: true,
        libassAndroidFont: 'assets/fonts/NotoSans-Regular.ttf',
        libassAndroidFontName: 'Noto Sans', // the TTF's INTERNAL family name
        bufferSize: 64 * 1024 * 1024,
      ),
    );
  }

  PlayerEngine({String hwdec = 'auto-safe'})
    : player = _newPlayer(),
      _softwareOutput = hwdec == 'no' {
    controller = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        // Android keeps media_kit's own default (it forces software decoding on emulators).
        hwdec: hwdec == 'no' ? 'no' : (Platform.isAndroid ? null : hwdec),
        enableHardwareAcceleration: hwdec != 'no',
      ),
    );
    // media_kit creates the video output in a post-frame callback, and every player call
    // (open, play, even dispose) waits for it. Unseen (the screen off, the window minimised)
    // Flutter draws no frames, so a film opened from the lock screen or by "Up next" would
    // wait for ever. A warm-up frame runs whatever the lifecycle says.
    final scheduler = SchedulerBinding.instance;
    if (!scheduler.framesEnabled) scheduler.scheduleWarmUpFrame();
    unawaited(
      controller.waitUntilFirstFrameRendered.then((_) {
        if (!_disposed) mark(Mark.firstPicture);
      }, onError: (Object _) {}),
    );
    final s = player.stream;
    for (final stream in <Stream<Object?>>[s.duration, s.buffer, s.buffering, s.width, s.height]) {
      _subs.add(stream.listen((_) => _markDirty()));
    }
    _subs.add(
      s.position.listen((at) {
        _seek.positionEvent(at);
        _markDirty();
      }),
    );
    // What follows a key or a tap is shown in the same frame, not at the next tick.
    for (final stream in <Stream<Object?>>[s.completed, s.rate]) {
      _subs.add(stream.listen((_) => _flush()));
    }
    _subs.add(
      s.playing.listen((_) {
        _watchDrops();
        _checkOutputSoon();
        _flush();
      }),
    );
    _subs.add(
      s.volume.listen((v) {
        final asked = _volumeAsked;
        if (asked != null && (v - asked).abs() < 0.5) _forgetVolumeAsked();
        _flush();
      }),
    );
    _subs.add(
      s.tracks.listen((_) {
        // The selected subtitle's format is only known once mpv has listed it.
        unawaited(_syncSubtitleVisibility());
        _markDirty();
      }),
    );
    _subs.add(s.error.listen((e) => _lastError = e));
    if (Platform.isAndroid) {
      _subs.add(
        s.subtitle.listen((lines) {
          if (!_otherScript && lines.isNotEmpty && needsSystemFonts(lines.first)) {
            unawaited(_noteOtherScript());
          }
          _syncCue();
        }),
      );
    }
    if (Platform.isWindows) controller.rect.addListener(_onOutputRect);
  }

  Stream<PlaybackState> get states => _state.stream;

  PlaybackState get snapshot {
    final st = player.state;
    _syncTracks(st.tracks);
    return PlaybackState(
      // The place and the volume the viewer just asked for, until mpv reports them itself.
      position: _seek.pending ?? st.position,
      duration: st.duration,
      buffer: st.buffer,
      playing: st.playing,
      buffering: st.buffering,
      completed: st.completed,
      rate: st.rate,
      volume: _volumeAsked ?? st.volume,
      muted: _muted,
      audioTracks: _audioTracks,
      subtitleTracks: _subtitleTracks,
      audioId: _aid,
      subtitleId: _sid,
      secondarySubtitleId: _sid2,
      width: st.width ?? 0,
      height: st.height ?? 0,
      error: _lastError,
    );
  }

  // The track lists are rebuilt only when mpv's own list changes, so consecutive snapshots
  // share them and a `select` on the tracks (menus, the Booth) sees "unchanged" between ticks.
  Tracks? _tracksSeen;
  List<AudioTrack> _audioTracks = const [];
  List<SubtitleTrack> _subtitleTracks = const [];

  void _syncTracks(Tracks tracks) {
    if (identical(tracks, _tracksSeen)) return;
    _tracksSeen = tracks;
    bool real(String id) => id != 'auto' && id != 'no';
    _audioTracks = List.unmodifiable(tracks.audio.where((t) => real(t.id)));
    _subtitleTracks = List.unmodifiable(tracks.subtitle.where((t) => real(t.id)));
  }

  /// Something changed: a snapshot now if none went out in the last [kStreamThrottle], else
  /// one at the end of that window. None at all while nothing changes (a paused film has no
  /// timer running).
  void _markDirty() => _emit.mark();

  /// The viewer did something: the snapshot goes out now.
  void _flush() => _emit.flush();

  NativePlayer? get _native =>
      player.platform is NativePlayer ? player.platform as NativePlayer : null;

  bool get isDisposed => _disposed;

  Future<void> _set(String name, String value) async {
    if (_disposed) return;
    try {
      await _native?.setProperty(name, value);
    } on Object {
      // An option this libmpv build does not know: the default stays.
    }
  }

  Future<void> _command(List<String> args) async {
    if (_disposed) return;
    try {
      await _native?.command(args);
    } on Object {
      // A command mpv refused (no file loaded, a bad path): nothing to undo.
    }
  }

  /// Everything that must be in place before the file opens: volume range, the remembered
  /// volume, audio language preference, subtitle look, and the track observers.
  Future<void> configure(Settings s) async {
    final n = _native;
    if (n == null) return;
    await _set('volume-max', Settings.maxVolume.toStringAsFixed(0));
    await _set('volume', s.volume.toStringAsFixed(0));
    if (s.audioLanguages.isNotEmpty) {
      await _set('alang', mpvLanguageList(s.audioLanguages).join(','));
    }
    // Marquee attaches the file beside the film itself (rung 0): left on, mpv would add the
    // same file a second time. An embedded track is only worth showing in a wanted language.
    // media_kit asks mpv to fall back to ANY first track (a commentary, signs and songs).
    // mpv's own default is kinder: a wanted language, else only a track the file itself
    // marks as its default (which also covers the usual single untagged track).
    await _set('sub-auto', 'no');
    await _set('subs-fallback', 'default');
    if (s.languages.isNotEmpty) await _set('slang', mpvLanguageList(s.languages).join(','));
    if (Platform.isWindows) {
      // The installed app ships Noto Sans beside the exe; libass finds the rest of the world's
      // scripts through DirectWrite's fallback.
      final fonts = p.join(
        p.dirname(Platform.resolvedExecutable),
        'data',
        'flutter_assets',
        'assets',
        'fonts',
      );
      if (await Directory(fonts).exists()) await _set('sub-fonts-dir', fonts);
      await _set('sub-font', 'Noto Sans');
    }
    await applySubtitleStyle(s);
    // media_kit turns this off for every player. On (mpv's own default), the decoder may skip
    // frames nothing depends on while it runs up to the target of an exact seek. Windows only:
    // what a phone's hardware decoder does with it is not known, so it keeps media_kit's value.
    if (Platform.isWindows) await _set('hr-seek-framedrop', 'yes');
    await applyPictureQuality(s.pictureQuality);
    try {
      await n.observeProperty('aid', (v) async {
        _aid = v;
        _markDirty();
      });
      await n.observeProperty('sid', (v) async {
        _sid = v;
        await _syncSubtitleVisibility();
        _markDirty();
      });
      await n.observeProperty('secondary-sid', (v) async {
        _sid2 = v;
        _markDirty();
      });
      await n.observeProperty('mute', (v) async {
        _muted = v == 'yes';
        _markDirty();
      });
      // mpv says when a seek starts and when its frame is on screen.
      await n.observeProperty('seeking', (_) => _checkLanded());
      if (Platform.isAndroid) {
        await n.observeProperty('sub-text-ass', (v) async {
          _assText = v;
          _syncCue();
        });
      }
    } on Object {
      // Observing twice (a second configure) is harmless.
    }
  }

  Future<void> open(String locator, {Duration? start, bool play = false}) async {
    _lastError = null;
    // media_kit switches mpv's stream cache on for everything, 64 MiB ahead and 64 MiB behind,
    // and asks for it on disk. That is right for a link and wasteful for a file: up to 128 MiB
    // of a phone's memory, and a long read after every seek on an SD card or a network share.
    // A file on the device gets mpv's own rule back (cache network streams only).
    final lower = locator.toLowerCase();
    final local =
        !lower.contains('://') || lower.startsWith('content://') || lower.startsWith('file://');
    if (local) {
      await _set('cache', 'auto');
      await _set('cache-on-disk', 'no');
    }
    _seek.remote = !local;
    await player.open(Media(locator, start: start), play: play);
  }

  /// Completes true once libmpv has loaded the file (a duration is known). `open()` returns
  /// before that, and `sub-add`, `seek` and the chapter/fps properties are lost or unavailable
  /// until then. False on timeout or when the engine is disposed first.
  Future<bool> whenLoaded({Duration timeout = const Duration(seconds: 10)}) async {
    if (_disposed) return false;
    if (player.state.duration > Duration.zero) return _loaded(true);
    try {
      await player.stream.duration.firstWhere((d) => d > Duration.zero).timeout(timeout);
      return _loaded(!_disposed);
    } on Object {
      // Timed out, or the stream closed because the player was disposed. A live stream never
      // has a length: it counts as loaded once mpv lists its tracks ("auto" and "no" are
      // always there, so more than two means real ones).
      if (_disposed) return false;
      final t = player.state.tracks;
      return _loaded(t.video.length > 2 || t.audio.length > 2);
    }
  }

  /// The first time the film is known to have loaded is a timing mark.
  bool _loaded(bool yes) {
    if (yes && !_loadMarked) {
      _loadMarked = true;
      mark(Mark.fileLoaded);
    }
    return yes;
  }

  bool _loadMarked = false;

  // ───────────────────────────── transport ─────────────────────────────

  Future<void> play() async {
    if (!_disposed) await player.play();
  }

  Future<void> pause() async {
    if (!_disposed) await player.pause();
  }

  Future<void> playOrPause() async {
    if (!_disposed) await player.playOrPause();
  }

  /// Absolute seek, clamped to the film (one second short of its end): exact, for the seek
  /// bar let go, a chapter, a percent key, the resume point. The snapshot shows the target at
  /// once.
  Future<void> seekTo(Duration target) async {
    if (_disposed) return;
    _seek.seekTo(target);
    await _seekSent;
  }

  /// A jump for buttons, double-taps and (held) arrow keys. The picture goes to the keyframe
  /// before the target at once and lands exactly [kSeekSettle] after the last jump of a run,
  /// so five quick taps are one exact seek, not five (see [SeekPlanner]). The jumps add up
  /// from the place asked for last, never from a stale position. A film read over the network
  /// gets the one exact seek only.
  Future<void> seekBy(Duration delta) async {
    if (_disposed) return;
    _seek.seekBy(delta);
    await _seekSent;
  }

  /// The picture under a finger that is still dragging along the film: a keyframe seek through
  /// the same queue as [seekBy] (one in flight, the latest target wins, at most about ten a
  /// second). It neither pauses nor resumes, and it does not land exactly: the caller pauses
  /// for the drag if it wants silence, and ends the drag with [seekTo]. Nothing happens for a
  /// film read over the network, where every seek is a new request.
  Future<void> scrubTo(Duration target) async {
    if (_disposed) return;
    _seek.scrubTo(target);
    await _seekSent;
  }

  Future<void> _sendSeek(SeekCommand command) async {
    _jumped = true;
    if (_disposed) return;
    final ticket = ++_seekTicket;
    if (command.kind == SeekKind.keyframe) {
      await _command(command.mpv);
    } else {
      // Through media_kit's own seek: under its `hr-seek=yes` that is the same exact seek,
      // and it also takes back "completed", so a film stepped back from its end plays on from
      // there instead of from the start.
      try {
        await player.seek(command.target);
      } on Object {
        // Disposed in between.
      }
    }
    if (ticket != _seekTicket) return;
    _seekTaken = ticket;
    // A quick seek may have started and ended before mpv's answer got here.
    await _checkLanded();
  }

  /// Counts the seeks sent; [_seekTaken] is the last one mpv has answered.
  int _seekTicket = 0;
  int _seekTaken = 0;

  /// Tells the planner when the seek it sent has its frame on screen, and where that frame
  /// is (asked now: media_kit's own position may still be the one before).
  ///
  /// "Not seeking" only means something once mpv has taken the command: until then it is the
  /// state from before the seek, and believing it would release the queue while the decoder
  /// is still busy. mpv answers a command before it reads any later question, so a "no" read
  /// after the answer is about this seek.
  Future<void> _checkLanded() async {
    if (_disposed || _seekTaken != _seekTicket) return;
    final ticket = _seekTicket;
    if (await property('seeking') != 'no') return;
    final at = double.tryParse(await property('time-pos') ?? '');
    if (ticket != _seekTicket) return;
    _seek.landed(at == null ? player.state.position : Duration(microseconds: (at * 1e6).round()));
  }

  Future<void> setRate(double rate) async {
    if (!_disposed) await player.setRate(rate.clamp(kMinSpeed, kMaxSpeed));
  }

  /// "Repeat this video": mpv starts the file again by itself and never reports an end.
  Future<void> setLoopFile(bool on) => _set('loop-file', on ? 'inf' : 'no');

  Future<void> setVolume(double v) async {
    if (_disposed) return;
    final to = v.clamp(0, Settings.maxVolume).toDouble();
    // mpv reports the new volume an event later, and during a drag it reports the steps
    // already left behind: the slider is shown what was asked for until mpv says the same.
    _volumeAsked = to;
    _volumeHold?.cancel();
    _volumeHold = Timer(const Duration(seconds: 1), () {
      _forgetVolumeAsked();
      if (!_disposed) _flush();
    });
    _flush();
    await player.setVolume(to);
    if (_muted && v > 0) await setMuted(false);
  }

  double? _volumeAsked;
  Timer? _volumeHold;

  void _forgetVolumeAsked() {
    _volumeAsked = null;
    _volumeHold?.cancel();
    _volumeHold = null;
  }

  Future<void> setMuted(bool muted) async {
    _muted = muted;
    if (!_disposed) _flush();
    await _set('mute', muted ? 'yes' : 'no');
  }

  Future<void> toggleMute() => setMuted(!_muted);

  bool get muted => _muted;

  // ───────────────────────────── tracks ─────────────────────────────

  Future<void> selectAudio(String id) => _set('aid', id);

  Future<void> selectSubtitle(String id) async {
    await _set('sid', id);
    final t = snapshot.subtitleTracks.where((t) => t.id == id).firstOrNull;
    if (isNonLatinLanguage(t?.language)) await _noteOtherScript();
  }

  Future<void> subtitlesOff() => _set('sid', 'no');

  /// A second text subtitle (mpv draws it at the top), or null for none. On Android the
  /// Flutter-drawn path (system_subtitles.dart) only ever draws the primary: a second one in
  /// a script the bundled font lacks stays with libass and shows boxes. That is the trade.
  Future<void> setSecondarySubtitle(String? id) => _set('secondary-sid', id ?? 'no');

  /// The ids mpv itself lists for [type] ('audio' or 'sub'), asked directly: media_kit's own
  /// track list arrives a moment after the file loads, too late for restoring a remembered one.
  Future<Set<String>> trackIds(String type) async {
    final count = int.tryParse(await property('track-list/count') ?? '') ?? 0;
    return {
      for (var i = 0; i < count; i++)
        if (await property('track-list/$i/type') == type) ?await property('track-list/$i/id'),
    };
  }

  /// The mpv track id an external file was added as, if it was.
  String? externalIdFor(String path) => _external[path];

  bool isExternal(String id) => _external.containsValue(id);

  /// Adds (once) and selects an external subtitle — only after the file has loaded, or mpv
  /// drops it.
  Future<void> attachSubtitle(String path, {String? language, String? title}) async {
    if (!await whenLoaded()) return;
    final known = _external[path];
    if (known != null && snapshot.subtitleTracks.any((t) => t.id == known)) {
      await _set('sid', known);
    } else {
      await _command([
        'sub-add',
        path,
        'select',
        title ?? (language ?? p.basename(path)).toUpperCase(),
        ?language,
      ]);
      final sid = await property('sid');
      if (sid != null && sid != 'no') {
        _sid = sid;
        _external[path] = sid;
        // Only now is it known to be a file of ours (see [subtitleDrawnByFlutter]).
        await _syncSubtitleVisibility();
        _markDirty();
      }
    }
    if (isNonLatinLanguage(language)) await _noteOtherScript();
  }

  Future<void> setSubDelayMs(int ms) => _set('sub-delay', (ms / 1000).toStringAsFixed(2));

  Future<void> setAudioDelayMs(int ms) => _set('audio-delay', (ms / 1000).toStringAsFixed(2));

  // ───────────────────────────── picture and sound ─────────────────────────────

  /// Levels, rotation, zoom and deinterlacing. Only what changed is sent; a property this
  /// libmpv build lacks is skipped and the picture stays as it was.
  Future<void> applyPicture(PictureAdjust picture) async {
    for (final MapEntry(key: name, :value) in picture.mpvProperties.entries) {
      if (_pictureSent[name] == value) continue;
      _pictureSent[name] = value;
      await _set(name, value);
    }
  }

  /// The equaliser preset and loudness evening as mpv's `af` chain. False when this libmpv
  /// build refused it (a filter it was built without): the chain is then cleared, so the film
  /// keeps its sound, and the caller says so. Call it once the file has loaded: a chain set
  /// before the audio output exists is only checked later, and a refusal then costs the sound.
  Future<bool> applyAudioFx(({bool normalize, EqPreset preset}) fx) =>
      // One at a time: two quick taps must not interleave their clear / set / read back.
      _audioFxTail = _audioFxTail.then((_) => _applyAudioFx(fx));

  Future<bool> _audioFxTail = Future.value(true);

  Future<bool> _applyAudioFx(({bool normalize, EqPreset preset}) fx) async {
    final want = audioFilterChain(normalize: fx.normalize, preset: fx.preset);
    if (_disposed || _native == null || want == _audioFx) return true;
    // Through the `af` COMMAND, never the property: a property write only checks the outer
    // syntax and keeps a chain the build cannot make (which costs the sound at the next audio
    // re-init), while the command builds the chain now and rolls back when it cannot. So clear
    // first: whatever is read back afterwards is the new chain or nothing.
    if (_audioFx.isNotEmpty) await _command(['af', 'clr', '']);
    _audioFx = '';
    if (want.isEmpty) return true;
    await _command(['af', 'set', want]);
    final got = await property('af');
    if (got != null && got.trim().isNotEmpty) {
      _audioFx = want;
      return true;
    }
    await _command(['af', 'clr', '']);
    return false;
  }

  /// "Fill (crop)" cuts [percent] of the picture off the top and bottom: the subtitle line
  /// moves in by as much (see [subtitleOffsets]). Zero puts it back.
  Future<void> setSubtitleCrop(double percent) async {
    if (percent == _subtitleCrop) return;
    _subtitleCrop = percent;
    await _placeSubtitles();
  }

  double _subtitleCrop = 0;
  SubtitlePlacement _placement = SubtitlePlacement.bottom;

  Future<void> _placeSubtitles() async {
    final at = subtitleOffsets(_placement, _subtitleCrop);
    await _set('sub-align-y', _placement == SubtitlePlacement.top ? 'top' : 'bottom');
    await _set('sub-pos', '${at.subPos}');
    await _set('sub-margin-y', '${at.marginY}');
  }

  /// Size, look, placement and colour for every text subtitle of every film.
  Future<void> applySubtitleStyle(Settings s) async {
    await _set('sub-scale', s.subtitleScale.toStringAsFixed(2));
    await _set('sub-color', s.subtitleTint.mpvColor);
    switch (s.subtitleLook) {
      case SubtitleLook.outline:
        await _set('sub-border-style', 'outline-and-shadow');
        await _set('sub-border-size', '3');
        await _set('sub-shadow-offset', '1');
        await _set('sub-outline-color', '#000000');
        await _set('sub-border-color', '#000000'); // the pre-0.38 name of the same option
      case SubtitleLook.box:
        // opaque-box draws the outline as a box in the outline colour.
        await _set('sub-border-style', 'opaque-box');
        await _set('sub-border-size', '6');
        await _set('sub-shadow-offset', '0');
        await _set('sub-outline-color', '#C0000000');
        await _set('sub-border-color', '#C0000000');
        await _set('sub-back-color', '#C0000000');
    }
    _placement = s.subtitlePlacement;
    await _placeSubtitles();
  }

  /// Android: this film's subtitle text needs the phone's own fonts.
  Future<void> _noteOtherScript() async {
    if (!Platform.isAndroid || _disposed || _otherScript) return;
    _otherScript = true;
    await _syncSubtitleVisibility();
  }

  /// Android: a subtitle language the bundled font cannot draw switches before the first cue.
  Future<void> hintSubtitleLanguage(String? language) async {
    if (isNonLatinLanguage(language)) await _noteOtherScript();
  }

  /// Android: decides who draws the selected subtitle (see [subtitleDrawnByFlutter]) and hides
  /// mpv's own drawing when it is Flutter. Run again whenever the selection, the track list
  /// or what is known about the text changes.
  Future<void> _syncSubtitleVisibility() async {
    if (!Platform.isAndroid || _disposed) return;
    final sid = _sid;
    _syncTracks(player.state.tracks);
    final track = _subtitleTracks.where((t) => t.id == sid).firstOrNull;
    final flutter = subtitleDrawnByFlutter(
      selected: PlaybackState._isTrack(sid),
      bitmap: isBitmapSubtitle(track),
      codec: track?.codec,
      attached: sid != null && isExternal(sid),
      otherScript: _otherScript,
    );
    systemFontSubtitles.value = flutter;
    _syncCue();
    final visibility = flutter ? 'no' : 'yes';
    if (visibility == _subVisibility) return;
    _subVisibility = visibility;
    await _set('sub-visibility', visibility);
  }

  /// True while Flutter must draw the current subtitle (see [systemFontSubtitles]).
  bool get drawsSubtitlesInFlutter => Platform.isAndroid && systemFontSubtitles.value;

  /// What the Flutter-drawn subtitle shows right now: the primary subtitle's lines as styled
  /// runs (italic, bold), each marked for the usual place or for the top of the picture
  /// (`{\an8}`). Empty whenever mpv draws the subtitle itself ([drawsSubtitlesInFlutter] is
  /// false), when subtitles are off, and between lines. The plain form the widget has always
  /// read (`player.state.subtitle`) is still there; this is the same line with its styling.
  SubtitleCue get subtitleCue => _cue;

  /// [subtitleCue] every time it changes (never the same cue twice in a row).
  Stream<SubtitleCue> get subtitleCues => _cues.stream;

  void _syncCue() {
    if (_disposed) return;
    final lines = player.state.subtitle;
    final next = drawsSubtitlesInFlutter && lines.isNotEmpty
        ? subtitleCueFrom(plain: lines.first, ass: _assText)
        : SubtitleCue.empty;
    if (next == _cue) return;
    _cue = next;
    if (!_cues.isClosed) _cues.add(next);
  }

  // ───────────────────────────── picture quality ─────────────────────────────

  /// Sets mpv's picture options for [quality] (the table is [pictureQualityOptions]). An
  /// option this libmpv does not know is skipped and the rest still apply. Safe on a playing
  /// film. From here on the film is watched for dropped frames (see [qualityLowered]).
  Future<void> applyPictureQuality(PictureQuality quality) async {
    if (_disposed) return;
    _quality = quality;
    _dropWatch.reset();
    _watchDrops();
    final platform = Platform.isAndroid ? PicturePlatform.android : PicturePlatform.windows;
    for (final MapEntry(key: name, :value) in pictureQualityOptions(quality, platform).entries) {
      await _set(name, value);
    }
  }

  /// The quality this film plays at now: what was last applied, or one step lower each time
  /// the device could not keep up.
  PictureQuality? get pictureQuality => _quality;

  /// The engine lowered the quality one step, for THIS film only, because it was dropping
  /// frames (more than [kFrameDropLimit] in ten seconds of plain 1× playback). The new level
  /// is already applied; the event is for telling the viewer. Settings are not touched.
  Stream<PictureQuality> get qualityLowered => _lowered.stream;

  PictureQuality? _quality;
  final _dropWatch = FrameDropWatch();
  final _lowered = StreamController<PictureQuality>.broadcast();
  Timer? _dropTimer;

  /// A seek since the last reading: frames skipped on the way to it say nothing about speed.
  bool _jumped = false;

  /// The dropped-frame count is only read while the film plays and there is a step left to
  /// take: a paused film, or one already at Fast, has no timer.
  void _watchDrops() {
    final watch = !_disposed && player.state.playing && _quality?.lower != null;
    if (!watch) {
      _dropTimer?.cancel();
      _dropTimer = null;
      _dropWatch.reset();
      return;
    }
    _dropTimer ??= Timer.periodic(kFrameDropEvery, (_) => unawaited(_readDrops()));
  }

  Future<void> _readDrops() async {
    final st = player.state;
    // Unseen (the screen off, another app in front, the window minimised) the sound may
    // play on, but what happens to the frames says nothing about speed.
    final life = SchedulerBinding.instance.lifecycleState;
    final steady = frameDropReadingCounts(
      playing: st.playing,
      buffering: st.buffering,
      rate: st.rate,
      jumped: _jumped,
      seen: life != AppLifecycleState.paused && life != AppLifecycleState.hidden,
    );
    _jumped = false;
    final quality = _quality;
    final count = steady ? int.tryParse(await property('frame-drop-count') ?? '') : null;
    if (_disposed || quality != _quality || !_dropWatch.add(count)) return;
    final lower = quality?.lower;
    if (lower == null) return;
    await applyPictureQuality(lower);
    if (!_lowered.isClosed) _lowered.add(lower);
  }

  /// Hardware decoding on or off for the film that is playing: mpv starts the other decoder
  /// where the picture is and carries on. (The setting itself is the caller's to save.)
  Future<void> setHwdec(bool on) async {
    if (_disposed) return;
    await _set('hwdec', on ? await _hwdecOn() : 'no');
  }

  /// `auto-safe`, as the film would have been opened with. On Android media_kit keeps
  /// software decoding on an emulator whatever it is asked (its codecs are not real ones);
  /// the same question is put to the same plugin here.
  static Future<String> _hwdecOn() async {
    if (!Platform.isAndroid) return 'auto-safe';
    try {
      const plugin = MethodChannel('com.alexmercerind/media_kit_video');
      return await plugin.invokeMethod<bool>('Utils.IsEmulator') == true ? 'no' : 'auto-safe';
    } on Object {
      return 'auto-safe';
    }
  }

  // ───────────────────────────── output size (Windows) ─────────────────────────────

  /// Windows: makes mpv draw the picture [width] × [height] physical pixels (the size it has
  /// on screen, from [outputSize]) instead of the film's own size, so mpv's scalers and
  /// libass work at the screen's resolution. Zero or less puts the film's own size back.
  /// A no-op on every other platform (on Android media_kit ties the surface to the film).
  ///
  /// The first size is applied at once; later ones [kOutputSizeDebounce] after the last call,
  /// so a window being dragged does not make a new texture per frame. The size is kept
  /// against media_kit, which sends the film's own size again whenever the film's picture
  /// changes (see [_onOutputRect]).
  ///
  /// OFF unless [screenSizeOutput] is set. On the Windows CI runner (software rendering) the
  /// tug-of-war with media_kit over the size re-created the texture six times in a second
  /// and the process died inside media_kit's native resize. Until that can be reproduced on
  /// a real GPU and tamed, the film is drawn at its own size, as in every release so far.
  Future<void> setOutputSize(int width, int height) async {
    if (!screenSizeOutput) return;
    if (!Platform.isWindows || _disposed) return;
    final want = width > 0 && height > 0 ? (width: width, height: height) : null;
    if (_outputAsked && want == _outputWanted) return;
    _outputWanted = want;
    _outputRetries = 0;
    _outputDebounce?.cancel();
    _outputDebounce = null;
    if (!_outputAsked) {
      _outputAsked = true;
      await _assertOutputSize();
    } else {
      _outputDebounce = Timer(kOutputSizeDebounce, () {
        _outputDebounce = null;
        unawaited(_assertOutputSize());
      });
    }
  }

  /// Experimental (see [setOutputSize]): flip it in a debug session to try the sharper path.
  static bool screenSizeOutput = false;

  ({int width, int height})? _outputWanted;
  ({int width, int height})? _outputSent;
  bool _outputAsked = false;
  bool _outputBusy = false;
  bool _outputAgain = false;
  int _outputRetries = 0;
  Timer? _outputDebounce;
  Timer? _outputCheck;

  /// media_kit is drawing without the GPU (hardware decoding off, or no usable GPU): its
  /// software renderer caps each side on its own, which would bend the picture, so sizes are
  /// brought inside its limit whole.
  bool _softwareOutput;

  ({int width, int height})? get _outputTarget {
    final want = _outputWanted;
    return want == null || !_softwareOutput ? want : softwareOutputSize(want);
  }

  Future<void> _assertOutputSize() async {
    if (_disposed) return;
    if (_outputBusy) {
      _outputAgain = true;
      return;
    }
    _outputBusy = true;
    try {
      do {
        _outputAgain = false;
        final to = _outputTarget;
        // media_kit's setSize returns early when asked for the size it remembers, although
        // it has since sent the film's own size to the native side itself. The no-argument
        // form makes it forget, and is the only way to say the same size a second time.
        if (to == null || to == _outputSent) await controller.setSize();
        if (to != null) await controller.setSize(width: to.width, height: to.height);
        _outputSent = to;
      } while (_outputAgain && !_disposed);
    } on Object {
      // No video output was made (media_kit said why): there is nothing to size.
    } finally {
      _outputBusy = false;
    }
    _checkOutputSoon();
  }

  /// media_kit reported the size of its texture. When that is not the size asked for,
  /// media_kit has put the film's own size back (it does on every new `video-params`: a new
  /// film, a rotation), and the size is asked for again.
  void _onOutputRect() {
    if (_disposed || _outputBusy || _outputDebounce != null) return;
    final rect = controller.rect.value;
    final to = _outputTarget;
    if (rect == null || to == null || rect.width <= 1 || rect.height <= 1) return;
    final state = outputSizeState(
      width: rect.width.round(),
      height: rect.height.round(),
      wanted: to,
    );
    switch (state) {
      case OutputSizeState.settled:
        _outputRetries = 0;
      case OutputSizeState.capped:
        _softwareOutput = true;
        unawaited(_assertOutputSize());
      case OutputSizeState.lost:
        // Bounded: a size media_kit will not keep must not be asked for for ever.
        if (_outputRetries++ < kOutputSizeRetries) unawaited(_assertOutputSize());
    }
  }

  /// The texture only changes size when mpv draws a frame, so there is nothing to check on
  /// a paused film; on a playing one, a quarter of a second is a few frames.
  void _checkOutputSoon() {
    if (!Platform.isWindows || _disposed || _outputWanted == null) return;
    _outputCheck?.cancel();
    _outputCheck = Timer(const Duration(milliseconds: 250), () {
      if (player.state.playing) _onOutputRect();
    });
  }

  // ───────────────────────────── properties ─────────────────────────────

  Future<String?> property(String name) async {
    if (_disposed) return null;
    try {
      return await _native?.getProperty(name);
    } on Object {
      return null;
    }
  }

  Future<double?> containerFps() async => double.tryParse(await property('container-fps') ?? '');

  Future<List<Chapter>> chapters() async {
    final count = int.tryParse(await property('chapter-list/count') ?? '') ?? 0;
    return [
      for (var i = 0; i < count; i++)
        Chapter(
          index: i,
          startSeconds: double.tryParse(await property('chapter-list/$i/time') ?? '') ?? 0,
          title: await property('chapter-list/$i/title'),
        ),
    ];
  }

  /// Raw values for the video details overlay ([kDetailProperties] by name). Whatever mpv
  /// does not know (no audio track, an older build) is left out.
  Future<Map<String, String>> stats() async {
    final out = <String, String>{};
    for (final name in kDetailProperties) {
      final v = await property(name);
      if (v != null && v.isNotEmpty) out[name] = v;
    }
    return out;
  }

  /// What the Lobby card shows: container, width × height.
  Future<({String? container, int? width, int? height})> probe() async {
    final container = await property('file-format');
    return (
      container: container == null || container.isEmpty ? null : container,
      width: int.tryParse(await property('width') ?? ''),
      height: int.tryParse(await property('height') ?? ''),
    );
  }

  Future<void> frameStep({required bool forward}) =>
      _command([forward ? 'frame-step' : 'frame-back-step']);

  /// A–B loop: both points set ⇒ loops; null clears that point.
  Future<void> setLoop(Duration? a, Duration? b) async {
    await _set('ab-loop-a', a == null ? 'no' : (a.inMilliseconds / 1000).toStringAsFixed(3));
    await _set('ab-loop-b', b == null ? 'no' : (b.inMilliseconds / 1000).toStringAsFixed(3));
  }

  /// mpv writes the frame itself (format from the extension): no Dart-side encoding and no
  /// player lock, and media_kit sends it as an async command, so the UI never waits on the
  /// JPEG encoder. [subtitles] burns the visible subtitle in.
  ///
  /// With hardware decoding straight to the surface (Android) mpv cannot read the frame back
  /// and `video` fails: the one retry asks for `window`, which is what is on screen.
  Future<bool> screenshotTo(String path, {bool subtitles = false}) async {
    final file = File(path);
    // The Lobby frame is rewritten in place, so "the file exists" proves nothing by itself.
    final before = await _stamp(file);
    for (final what in [subtitles ? 'subtitles' : 'video', 'window']) {
      if (_disposed) return false;
      try {
        await _native?.command(['screenshot-to-file', path, what]);
        final after = await _stamp(file);
        if (after != null && after != before) return true;
      } on Object {
        // Try the other source, then give up.
      }
    }
    return false;
  }

  static Future<(DateTime, int)?> _stamp(File f) async {
    try {
      final s = await f.stat();
      return s.type == FileSystemEntityType.notFound ? null : (s.modified, s.size);
    } on Object {
      return null;
    }
  }

  /// A small JPEG for the bias light, taken WITHOUT the player's lock (a locked screenshot
  /// queues ahead of seeks and pauses, which is what made the controls lag).
  Future<Uint8List?> biasFrame() async {
    if (_disposed) return null;
    try {
      return await _native?.screenshot(format: 'image/jpeg', synchronized: false);
    } on Object {
      return null;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _emit.close();
    _seek.close();
    _volumeHold?.cancel();
    _dropTimer?.cancel();
    _outputDebounce?.cancel();
    _outputCheck?.cancel();
    if (Platform.isWindows) controller.rect.removeListener(_onOutputRect);
    for (final s in _subs) {
      await s.cancel();
    }
    await _state.close();
    unawaited(_cues.close());
    unawaited(_lowered.close());
    systemFontSubtitles.dispose();
    await player.dispose();
  }

  static bool get isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;
}

/// A tiny listenable bool, so the player layer stays free of Flutter's foundation types.
class EngineFlag {
  bool _value = false;
  final _changes = StreamController<bool>.broadcast();
  bool get value => _value;
  set value(bool v) {
    if (v == _value) return;
    _value = v;
    if (!_changes.isClosed) _changes.add(v);
  }

  Stream<bool> get changes => _changes.stream;
  void dispose() => unawaited(_changes.close());
}
