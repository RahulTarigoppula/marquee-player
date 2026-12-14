// The open film: one PlayerEngine + one ThreadingMachine, wired to the cache, the sidecar
// writer and the API. The Auditorium appears the moment a film is chosen; libmpv opens the
// file (PAUSED, at the resume point) while what is on this device is looked up (the file's
// fingerprint, a subtitle beside it, the cache, its own tracks), and the film starts the
// moment that is done. It never waits for the network: a search online runs behind the
// playing film, and what it finds joins in when it arrives.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, Platform;

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../engine/filename.dart';
import '../engine/folder_prefs.dart';
import '../engine/hash.dart';
import '../engine/models/models.dart';
import '../engine/picture.dart';
import '../engine/playback.dart';
import '../engine/scrub_hold.dart';
import '../engine/sentences.dart';
import '../engine/threading.dart';
import '../platform/audio_focus.dart';
import '../platform/files.dart';
import '../platform/library_scan.dart';
import '../platform/marks.dart';
import '../platform/pip.dart';
import '../platform/window.dart';
import '../player/engine.dart';
import '../player/preview.dart';
import 'film_session.dart';
import 'library.dart';
import 'notice.dart';
import 'providers.dart';
import 'subtitle_ports.dart';
import 'thumbnails.dart';

export 'film_session.dart';

const Duration kResumeSaveEvery = Duration(seconds: 5);
const Duration kUndecodableAfter = Duration(seconds: 5);

/// The volume is written to Settings this long after the last change (a wheel spin is one
/// write, not forty).
const Duration kVolumeSaveAfter = Duration(milliseconds: 800);

/// A film's own choices (audio track, picture, subtitle) are written this long after the last
/// change: dragging a picture slider is one write.
const Duration kPrefsSaveAfter = Duration(milliseconds: 600);

/// A film that ends with another to follow waits this long, so the viewer can say no.
const Duration kUpNextCountdown = Duration(seconds: 6);

/// The Lobby frame is grabbed this far in (or at 10 % of a shorter film), and again on close.
const Duration kThumbnailAt = Duration(minutes: 2, seconds: 30);

class SessionNotifier extends Notifier<FilmSession?> {
  ThreadingMachine? _machine;
  Timer? _resumeTimer;
  Timer? _undecodable;
  Timer? _thumbTimer;
  Timer? _sleepTimer;
  Timer? _volumeSave;
  Timer? _prefsSave;
  Timer? _stuckCheck;

  /// The "Up next" countdown. It lives here, not in the card that shows it: the card does not
  /// exist in a PiP window, with the screen off or with the window minimised, and the next
  /// episode has to start there too.
  Timer? _upNext;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<PictureQuality>? _qualitySub;
  StreamSubscription<Duration>? _trialSub;

  /// Android: other apps' music stops while the film plays; a call or unplugged headphones
  /// pause it (see [AudioFocus]).
  late final AudioFocus _focus = AudioFocus(onPause: pauseUnseen);
  bool _attachedOnce = false;

  // Per-film memory. The subtitle choice is restored only once BOTH the stored choices have
  // been read and threading has attached its own pick, so the viewer's choice wins.
  FilmPrefs _prefs = const FilmPrefs();
  bool _prefsLoaded = false;
  bool _prefsTouched = false;
  bool _attachSettled = false;
  bool _subtitlesRestored = false;

  /// The film's own search (the one it makes by itself when it opens) has not reported yet.
  /// It runs behind the playing film and speaks once, in a notice: what it found, or why it
  /// found nothing. Searches made by hand answer in the subtitle sheet instead.
  bool _searchUnheard = false;

  /// This film has asked online for subtitles in this showing (by itself, or because the
  /// viewer searched): the next episode's search is then worth making ahead of time.
  bool _searchedOnline = false;

  /// Subtitles are off for this film's folder and the film has no choice of its own: whatever
  /// is attached from disk is switched off again, as for a film that remembers "off".
  bool _folderSubtitlesOff = false;

  /// How the viewer watches this film's folder (speed, audio and subtitle language), what it
  /// is stored under (null for a stream, or a phone's video outside the library), and every
  /// folder's choices, read once a run.
  FolderPrefs _folder = const FolderPrefs();
  String? _folderKey;
  Future<FolderPrefsBook>? _folderBook;
  Timer? _folderSave;

  /// A speed carried over from the folder's last video, until the film has said so.
  double? _carriedRate;

  /// When the film was told to play: a notice that follows closely repeats what the opening
  /// one said (there is only room for one).
  DateTime? _beganAt;
  Duration? _saidResume;
  double? _saidRate;

  /// Several files (or a folder) handed over at once: previous / next / first come from this
  /// list, in its own order, until the film is closed or something outside it is opened.
  List<String> _queue = const [];

  /// The pause that lasts as long as a scrub, and whether the film plays on after it.
  final _scrub = ScrubHold();

  /// The viewer chose this film's subtitles themselves (a track, off, a file of their own)
  /// since it opened: see [leaderCue]. A search they then start by hand is a new choice.
  bool _choseByHand = false;

  /// Hardware decoding as this film was last told from here (null: as it was opened), so
  /// the switch in the player and the one in Settings never tell it the same thing twice.
  bool? _hwdecTold;

  /// This film was opened again without hardware decoding to see whether that plays.
  bool _softwareTrial = false;

  /// "Picture quality lowered" has been said for this film.
  bool _qualitySaid = false;

  /// The seek bar's preview frames for the open film, made on the first hover (see
  /// [seekPreview]); it goes when the film does.
  SeekPreview? _preview;

  /// libmpv has the file (and its audio output): sound effects can be applied and checked.
  bool _loaded = false;

  /// Until the folder has been listed, a folder of one cannot be told from a folder of ten.
  bool _neighboursKnown = false;

  /// The sound profile this libmpv build last refused, so each is said once, not per film.
  static ({bool normalize, EqPreset preset})? _fxRefused;

  /// open() is serialised: each call waits for the previous one, and a call superseded while
  /// waiting does nothing (two quick drops play the second file, once).
  int _openSeq = 0;
  int _opening = 0;
  Future<void> _tail = Future.value();

  /// The resume key: the moviehash, or [urlResumeKey] for a stream and for a file whose hash
  /// could not be read (an Android provider that gives no size): those resume by locator.
  MovieHash? _resumeKey;

  /// Set when [_resumeKey] is the locator's key: the position is saved under it as well as
  /// under a hash that arrives late, so the next open finds it either way.
  MovieHash? _locatorKey;
  Duration? _resumeAt;

  /// "Start over" was tapped: nothing may put the film back at the resume point.
  bool _resumeDeclined = false;

  /// The "add your API key" sentence is said once a run, not at every film.
  static bool _noKeySaid = false;
  ({MovieHash key, int positionMs})? _lastSaved;
  bool _pausedForOffice = false;
  Completer<int>? _mediaIdReady;

  @override
  FilmSession? build() {
    // The machine holds its own quota; keep it current (sign-in, restore, sign-out) or a pick
    // after signing in is refused as "no tickets" without a request.
    ref.listen(quotaProvider, (_, q) => _machine?.setQuota(q));
    // Subtitle look and size apply to the open film the moment they change in Settings, and
    // ONLY then: a volume save or a theme change sends mpv nothing.
    ref.listen(settingsValueProvider.select((s) => s.subtitleStyle), (_, _) {
      final engine = state?.engine;
      if (engine != null) unawaited(engine.applySubtitleStyle(ref.read(settingsValueProvider)));
    });
    // The sound profile likewise, once the film has loaded (see [PlayerEngine.applyAudioFx]).
    ref.listen(settingsValueProvider.select((s) => s.audioFx), (_, _) {
      final engine = state?.engine;
      if (engine != null && _loaded) unawaited(_applyAudioFx(engine));
    });
    // Picture quality chosen in Settings (one tap from the player, where the film waits):
    // the open film changes with it, and may say once more that it had to step down.
    ref.listen(settingsValueProvider.select((s) => s.pictureQuality), (_, quality) {
      final engine = state?.engine;
      if (engine == null || engine.isDisposed) return;
      _qualitySaid = false;
      unawaited(engine.applyPictureQuality(quality));
    });
    // Hardware decoding likewise. The switch in the player has told the film already
    // ([setHardwareDecoding]); the one in Settings only saves the setting.
    ref.listen(settingsValueProvider.select((s) => s.hwdec != 'no'), (_, on) {
      final engine = state?.engine;
      if (engine == null || engine.isDisposed || _hwdecTold == on) return;
      _hwdecTold = on;
      _softwareTrial = false;
      unawaited(engine.setHwdec(on));
    });
    ref.listen(settingsValueProvider.select((s) => (s.repeat, s.autoplayNext)), (_, _) {
      final engine = state?.engine;
      if (engine != null) unawaited(_applyLoop(engine));
      // "Stop" chosen while the card counts: nothing follows this film any more.
      if (state?.upNextAt != null && state?.upNextFor(ref.read(settingsValueProvider)) == null) {
        cancelUpNext();
      }
    });
    // The Ticket Office is a room of its own: the film waits for you there.
    ref.listen(roomProvider, (prev, room) {
      final engine = state?.engine;
      if (engine == null || engine.isDisposed) return;
      if (room == Room.ticketOffice && engine.player.state.playing) {
        _pausedForOffice = true;
        unawaited(engine.pause());
      } else if (room == Room.auditorium && _pausedForOffice) {
        _pausedForOffice = false;
        unawaited(engine.play());
      }
    });
    // A key added or a sign-in completed while the search waits for exactly that: try again.
    // Nobody asked for this retry: when the viewer has chosen the film's subtitles by hand
    // meanwhile, that choice stays armed against it (what is found is kept for the menu).
    void retryIfWaitingFor(Set<ThreadingFailure> failures) {
      final ev = state?.threading.event;
      if (ev is! Stalled || !failures.contains(ev.failure)) return;
      if (_choseByHand) {
        unawaited(_machine?.retry().then<void>((_) {}, onError: (Object _) {}));
      } else {
        unawaited(retrySubtitles());
      }
    }

    ref.listen(osKeyProvider, (_, has) {
      if (has) retryIfWaitingFor(const {ThreadingFailure.noApiKey});
    });
    ref.listen(accountProvider.select((a) => a.status), (_, status) {
      if (status == AccountStatus.signedIn) {
        retryIfWaitingFor(const {ThreadingFailure.unauthorized, ThreadingFailure.quotaExhausted});
      }
    });
    ref.read(pipProvider.notifier)
      ..onPlayPause = (() => unawaited(state?.engine.playOrPause()))
      ..onDismissed = pauseUnseen;
    ref.onDispose(() {
      _cancelTimers();
      _prefsSave?.cancel();
      _folderSave?.cancel();
      _dropPreview();
      _machine?.dispose();
      unawaited(_focus.dispose());
    });
    return null;
  }

  ThreadingMachine? get machine => _machine;

  /// True while a film is being opened (the Auditorium may be empty for a moment then).
  bool get isOpening => _opening > 0;

  bool _isCurrent(PlayerEngine engine) => state?.engine == engine && !engine.isDisposed;

  void _cancelTimers() {
    _resumeTimer?.cancel();
    _undecodable?.cancel();
    _thumbTimer?.cancel();
    _sleepTimer?.cancel();
    _stuckCheck?.cancel();
    _upNext?.cancel();
    _upNext = null;
    unawaited(_completedSub?.cancel());
    _completedSub = null;
    unawaited(_errorSub?.cancel());
    _errorSub = null;
    unawaited(_playingSub?.cancel());
    _playingSub = null;
    unawaited(_qualitySub?.cancel());
    _qualitySub = null;
    unawaited(_trialSub?.cancel());
    _trialSub = null;
    unawaited(_focus.setPlaying(false));
  }

  // ───────────────────────────── opening ─────────────────────────────

  /// THE entry point: a picked, dropped, forwarded or "Open URL…" film. [verified]: the
  /// caller has just looked and the file is there, so it is not looked for a second time (on
  /// a sleeping disk or a network share every look is a wait).
  Future<void> open(OpenedFile file, {bool verified = false}) {
    mark(Mark.openTap);
    return _enqueue(file, verified: verified);
  }

  /// [software]: this one showing runs without hardware decoding, whatever Settings says.
  Future<void> _enqueue(OpenedFile file, {bool verified = false, bool software = false}) {
    final seq = ++_openSeq;
    _opening++;
    final run = _tail.then((_) async {
      if (seq != _openSeq) return;
      await _open(file, seq, verified: verified, software: software);
    });
    _tail = run.catchError((Object _) {});
    return run.whenComplete(() => _opening--);
  }

  /// A Lobby card, a command-line argument or an "Open with" URI. A film that has moved or
  /// been deleted (or whose Android grant was revoked) says so, with a way to drop the card.
  Future<void> openLocator(String locator) {
    mark(Mark.openTap);
    return _openLocator(locator);
  }

  Future<void> _openLocator(String locator) async {
    final f = await fileFromPath(locator);
    if (f == null) {
      await _missing(locator);
      return;
    }
    await _enqueue(f, verified: true);
  }

  /// Several files dropped or passed at once, or a folder: the first plays, and previous /
  /// next / "repeat the folder" walk the list instead of the folder the file lives in, until
  /// the film is closed. Files stay in the order they were given; a folder gives its videos
  /// in natural order. One file alone is simply opened.
  Future<void> openQueue(List<String> locators) async {
    if (locators.isEmpty) return;
    mark(Mark.openTap);
    final listed = await Future.wait(locators.map(_queueEntries));
    final queue = [for (final part in listed) ...part.videos];
    if (queue.isEmpty) {
      if (listed.any((part) => part.folder)) {
        ref.read(noticeProvider.notifier).show('No videos in that folder.');
      }
      return;
    }
    _queue = queue.length > 1 ? queue : const [];
    await _openLocator(queue.first);
  }

  /// What one handed-over locator adds to the queue: itself, or (a folder) its videos. A
  /// subtitle file adds nothing. A path that is not there stays in: opening it says so.
  Future<({List<String> videos, bool folder})> _queueEntries(String locator) async {
    if (locator.startsWith('content://') || openedFromUrl(locator) != null) {
      return (videos: [locator], folder: false);
    }
    final path = locatorToPath(locator);
    try {
      final dir = Directory(path);
      if (await dir.exists()) {
        final names = <String>[
          await for (final e in dir.list(followLinks: false))
            if (e is File && isVideoFile(e.path)) p.basename(e.path),
        ];
        return (videos: [for (final n in naturalOrder(names)) p.join(path, n)], folder: true);
      }
    } on Object {
      // A folder that cannot be listed: treated as a path, and opening it says what is wrong.
    }
    return (videos: [if (!isSubtitleFile(path)) path], folder: false);
  }

  Future<void> _missing(String locator) async {
    final actions = ref.read(libraryActionsProvider);
    final known = await ref.read(databaseProvider).mediaIdFor(locator) != null;
    ref
        .read(noticeProvider.notifier)
        .show(
          'That file has moved or been deleted.',
          actionLabel: known ? 'Remove' : null,
          onAction: known ? () => unawaited(actions.removeLocator(locator)) : null,
          duration: const Duration(seconds: 8),
        );
  }

  /// A film replaced by one that could not open leaves no empty Auditorium behind.
  void _lobbyIfEmpty(int seq) {
    if (seq != _openSeq || state != null) return; // a newer open owns the room
    _queue = const [];
    if (ref.read(roomProvider) == Room.auditorium) {
      ref.read(fullscreenProvider.notifier).set(false);
      ref.read(roomProvider.notifier).go(Room.lobby);
    }
  }

  ParsedName? _parsedOf(OpenedFile file) =>
      file.isRemote || file.isContentUri ? parseName(file.displayName) : parsePath(file.locator);

  Future<void> _open(
    OpenedFile file,
    int seq, {
    bool verified = false,
    bool software = false,
  }) async {
    // The film this one replaces gives up no closing frame: writing a full-size JPEG would
    // hold this one back, and the frame taken earlier in that film stays.
    if (state != null) await close(toLobby: false, takeFrame: false);
    PlayerEngine? engine;
    try {
      if (seq != _openSeq) return;
      // A film from outside the handed-over list ends the list.
      if (!_queue.contains(file.locator)) _queue = const [];
      final folders = _folders(); // read alongside the settings; kept after the first film
      final settings = await ref.read(settingsProvider.future);
      if (seq != _openSeq) return;
      if (!verified && !file.isRemote && !file.isContentUri && !await File(file.locator).exists()) {
        await _missing(file.locator);
        return;
      }
      final folderKey = _folderKeyFor(file);
      final folder = (await folders).of(folderKey);
      if (seq != _openSeq) return;
      // The folder's languages lead for this film: mpv's own pick of an audio and a subtitle
      // track, the search and the file beside the film all try them first.
      final film = _settingsFor(settings, folder);
      final parsed = _parsedOf(file);
      // The hash (two 64 KiB reads) overlaps the player's start-up; the threading machine
      // reuses the same future, so the file is read once.
      final hashing = file.isRemote ? null : _hashOf(file);
      final e = engine = PlayerEngine(hwdec: software ? 'no' : settings.hwdec);
      _attachedOnce = false;
      _pausedForOffice = false;
      _resumeKey = null;
      _locatorKey = null;
      _resumeAt = null;
      _resumeDeclined = false;
      _prefs = const FilmPrefs();
      _prefsLoaded = false;
      _prefsTouched = false;
      _attachSettled = false;
      _subtitlesRestored = false;
      _searchUnheard = false;
      _searchedOnline = false;
      _folderSubtitlesOff = false;
      _folderKey = folderKey;
      _folder = folder;
      _carriedRate = folder.carriedRate;
      _beganAt = null;
      _saidResume = null;
      _saidRate = null;
      _scrub.reset();
      _landing = null;
      _choseByHand = false;
      _hwdecTold = null;
      _softwareTrial = software && settings.hwdec != 'no';
      _qualitySaid = false;
      _loaded = false;
      _neighboursKnown = false;
      _mediaIdReady = Completer<int>();
      // The room changes NOW: the player configures behind the house lights. The picture
      // meets the screen the way the viewer last left it (fit, fill, …), whatever the film.
      state = FilmSession(
        file: file,
        engine: e,
        parsed: parsed,
        fit: PictureFit.values.asNameMap()[settings.pictureFit] ?? PictureFit.fit,
      );
      ref.read(roomProvider.notifier).go(Room.auditorium);
      mark(Mark.room);
      _watchCompletion(e);
      unawaited(_noteFolderUsed(folderKey));
      await e.configure(film);
      if (!_isCurrent(e)) return;
      // Before the file opens, so not one word is spoken at the wrong speed (mpv keeps its
      // speed across the load).
      final rate = folder.carriedRate;
      if (rate != null) {
        await e.setRate(rate);
        if (!_isCurrent(e)) return;
      }
      await _applyLoop(e);
      if (!_isCurrent(e)) return;
      if (hashing == null) {
        await _openStream(file, e, film, parsed);
      } else {
        await _openLocal(file, e, film, parsed, hashing);
      }
    } on Object {
      final e = engine;
      if (e != null && _isCurrent(e)) {
        _fail(e);
      } else if (e != null) {
        unawaited(e.dispose());
      }
    } finally {
      _lobbyIfEmpty(seq);
    }
  }

  /// Starts reading the moviehash. Its failure is the threading machine's to report (a slow
  /// disk or a read error just means "search by name"), never an uncaught error.
  Future<MovieHash> _hashOf(OpenedFile file) {
    final hashing = chunkReaderFor(file).then((read) => movieHashOf(read, file.sizeBytes));
    unawaited(hashing.then((_) {}, onError: (Object _) {}));
    return hashing;
  }

  Future<void> _openLocal(
    OpenedFile file,
    PlayerEngine engine,
    Settings settings,
    ParsedName? parsed,
    Future<MovieHash> hashing,
  ) async {
    // Reading the hash first lets libmpv open AT the resume point (a seek after load is racy).
    MovieHash? hash;
    try {
      hash = await hashing.timeout(kHashDeadline);
    } on Object {
      hash = null;
    }
    if (!_isCurrent(engine)) return;
    // No hash (unknown size, a slow or unreadable source): the film still resumes, and keeps
    // its own choices, by where it lives.
    if (hash == null) {
      // The read missed its deadline (a sleeping disk, a busy phone). A film opened before
      // still has its fingerprint on record: without it the film would start at 0:00 and then
      // write that over the saved place once the late hash arrived.
      hash = await ref.read(databaseProvider).hashForLocator(file.locator);
      if (!_isCurrent(engine)) return;
    }
    if (hash == null) _locatorKey = urlResumeKey(file.locator);
    await _loadResume(hash ?? _locatorKey!);
    if (!_isCurrent(engine)) return;
    unawaited(_startPlayback(engine, file, start: _resumeAt));
    // Known before the machine starts. A film whose subtitles the viewer already chose (a
    // track of the file, or none) asks nobody online: what is on disk is still attached, but
    // no download can land later and replace that choice (nor spend a download). The same
    // goes for a folder where subtitles were switched off, when the film has no say of its own.
    final own = await _subtitleChoiceFor(hash ?? _locatorKey!);
    if (!_isCurrent(engine)) return;
    _folderSubtitlesOff = own == null && _folder.subtitlesOff;
    final online = searchesByItself(filmChoice: own, folderOff: _folder.subtitlesOff);
    final machine = _machineFor(file, settings, engine, () => hashing);
    _machine = machine;
    _searchUnheard = online;
    // NOT awaited: from here on the machine may be talking to the network for seconds, and
    // nothing waits for that. Not the film ([_onThreading] starts it the moment the lookup
    // on this device is over), and not the next open either, which is queued behind this one.
    unawaited(
      machine
          .open(
            displayName: file.displayName,
            sizeBytes: file.sizeBytes,
            parsed: parsed,
            searchOnline: online,
          )
          .then<void>((_) {}, onError: (Object _) {}),
    );
    unawaited(ref.read(databaseProvider).sweepArtwork());
  }

  /// A stream: no hash, no sidecar, no automatic search (manual search from the Booth still
  /// works). It resumes by URL and plays at once.
  Future<void> _openStream(
    OpenedFile file,
    PlayerEngine engine,
    Settings settings,
    ParsedName? parsed,
  ) async {
    final key = urlResumeKey(file.locator);
    final db = ref.read(databaseProvider);
    final id = await db.upsertMedia(
      locator: file.locator,
      displayName: file.displayName,
      sizeBytes: 0,
      hash: key,
      origin: 'remote',
      title: parsed?.confidence == NameConfidence.low ? null : parsed?.title,
      year: parsed?.year,
    );
    if (!_isCurrent(engine)) return;
    _mediaIdReady?.complete(id);
    final delay = await db.offsetFor(key);
    state = state?.copyWith(mediaId: id, delayMs: delay);
    await _loadResume(key);
    if (!_isCurrent(engine)) return;
    _machine = _machineFor(file, settings, engine, () => throw const HashUnavailable('a stream'));
    _attachedOnce = true; // nothing automatic to attach; a manual pick resets this
    _attachSettled = true;
    await _startPlayback(engine, file, start: _resumeAt);
    if (delay != 0) await engine.setSubDelayMs(delay);
    await _begin(engine);
  }

  ThreadingMachine _machineFor(
    OpenedFile file,
    Settings settings,
    PlayerEngine engine,
    Future<MovieHash> Function() hash,
  ) {
    final ports = SubtitlePorts(
      ref: ref,
      file: file,
      settings: settings,
      engine: engine,
      onHashKnown: (h) => _recordMedia(file, engine, h),
      onFeatureTitle: (title, year) => _retitle(engine, title, year),
    ).build(hash);
    return ThreadingMachine(
      ports: ports,
      config: ThreadingConfig(
        languages: settings.languages,
        preferHearingImpaired: settings.preferHearingImpaired,
        subdlEnabled: settings.subdlEnabled,
      ),
      quota: ref.read(quotaProvider),
      onChange: (t) => _onThreading(engine, t),
    );
  }

  /// The subtitle the viewer chose for the film under [key] last time: a track of the file,
  /// [FilmPrefs.off], or null when nothing was chosen. Unreadable means nothing: the search
  /// runs as it always did.
  Future<String?> _subtitleChoiceFor(MovieHash key) async {
    try {
      return FilmPrefs.fromJson(await ref.read(databaseProvider).filePrefsFor(key)).subtitle;
    } on Object {
      return null;
    }
  }

  /// The one resume rule ([ResumePoint.resumable]), the same one the Lobby shows.
  Future<void> _loadResume(MovieHash key) async {
    _resumeKey = key;
    final rp = await ref.read(databaseProvider).resumeFor(key);
    if (rp != null && rp.resumable) _resumeAt = Duration(milliseconds: rp.positionMs);
  }

  Future<void> _startPlayback(PlayerEngine engine, OpenedFile file, {Duration? start}) async {
    try {
      await engine.open(file.locator, start: start);
    } on Object {
      _fail(engine);
      return;
    }
    // Closed or replaced while libmpv was opening: the timers belong to the next film.
    if (!_isCurrent(engine)) return;
    if (state?.started ?? false) await engine.play(); // threading finished before the open did
    if (!_isCurrent(engine)) return; // closed during that play(): arm nothing
    _undecodable?.cancel();
    _undecodable = Timer(kUndecodableAfter, () => unawaited(_failIfStuck(engine)));
    _resumeTimer?.cancel();
    _resumeTimer = Timer.periodic(kResumeSaveEvery, (_) => unawaited(_saveResume()));
    unawaited(_afterLoad(engine, file));
  }

  /// Nothing ever played: no length, no movement, mpv said why and has gone back to idle (it
  /// gave the file up). "Playing" proves nothing: media_kit says so the moment play is asked
  /// for. A live stream has no length either, but it moves, and a slow one is still loading
  /// (not idle), so a recoverable network error never ends it.
  Future<void> _failIfStuck(PlayerEngine engine) async {
    if (!_isCurrent(engine) || state?.error != null) return;
    final s = engine.snapshot;
    if (s.position != Duration.zero || s.duration != Duration.zero || s.error == null) return;
    final idle = await engine.property('idle-active');
    if (!_isCurrent(engine)) return;
    // A build that cannot say whether it is idle: the error and the stillness decide.
    if (idle == null || idle.isEmpty || idle == 'yes') _fail(engine);
  }

  /// container-fps, chapters, the probe for the Lobby card and the folder's neighbours only
  /// exist once the file has loaded; the sound profile and the film's remembered choices can
  /// only be applied (and checked) then.
  Future<void> _afterLoad(PlayerEngine engine, OpenedFile file) async {
    if (!await engine.whenLoaded() || !_isCurrent(engine)) return;
    _loaded = true;
    // Android: the video surface attaching can seek the film to "where it is" before mpv has
    // reported the start position, which throws the resume point away. Put it back, once.
    final at = _resumeAt;
    if (Platform.isAndroid &&
        at != null &&
        !_resumeDeclined &&
        engine.player.state.position < at - const Duration(seconds: 5)) {
      await engine.seekTo(at);
      if (!_isCurrent(engine)) return;
    }
    unawaited(_applyAudioFx(engine));
    unawaited(_restorePrefs(engine));
    final fps = await engine.containerFps();
    if (!_isCurrent(engine)) return;
    _machine?.setContainerFps(fps);
    final chapters = await engine.chapters();
    final near = await _neighbours(file);
    if (!_isCurrent(engine)) return;
    state = state?.copyWith(
      chapters: chapters,
      previousPath: near.previous,
      nextPath: near.next,
      firstPath: near.first,
    );
    _neighboursKnown = true;
    await _applyLoop(engine);
    if (!_isCurrent(engine)) return;
    final dur = engine.player.state.duration;
    final thumbAt = dur < kThumbnailAt * 2 ? dur * 0.1 : kThumbnailAt;
    _thumbTimer?.cancel();
    if (!file.isRemote) {
      _thumbTimer = Timer(thumbAt, () {
        final cur = state;
        if (cur != null && cur.engine == engine) unawaited(_grabThumbnail(cur));
      });
    }
    try {
      final id = await _mediaIdReady!.future.timeout(const Duration(seconds: 20));
      final probe = await engine.probe();
      if (!_isCurrent(engine)) return;
      await ref
          .read(databaseProvider)
          .updateProbe(
            id,
            durationMs: dur.inMilliseconds,
            fps: fps,
            container: probe.container,
            width: probe.width,
            height: probe.height,
          );
    } on Object {
      // No media row (the hash and the name both failed): nothing to annotate.
    }
  }

  /// The films either side of [file], and the first of them: the files beside it on desktop,
  /// the device library's order for a phone's content:// film (nothing when it is not in the
  /// library). A folder that cannot be listed just has no neighbours.
  Future<({String? previous, String? next, String? first})> _neighbours(OpenedFile file) async {
    const none = (previous: null, next: null, first: null);
    // Several files handed over at once are their own order, whatever folders they are in.
    if (_queue.contains(file.locator)) return queueOrder(_queue, file.locator);
    if (file.isRemote) return none;
    try {
      if (!PlayerEngine.isDesktop || file.isContentUri) {
        return ref.read(libraryNeighboursProvider)(file.locator);
      }
      final dir = Directory(p.dirname(file.locator));
      final names = <String>[
        await for (final e in dir.list(followLinks: false))
          if (e is File && isVideoFile(e.path)) p.basename(e.path),
      ];
      final n = folderOrder(names, p.basename(file.locator));
      String? full(String? name) => name == null ? null : p.join(dir.path, name);
      return (previous: full(n.previous), next: full(n.next), first: full(n.first));
    } on Object {
      return none;
    }
  }

  /// The sound profile from Settings. A libmpv build without the filters refuses it: the film
  /// keeps its plain sound and one sentence says why nothing changed.
  Future<void> _applyAudioFx(PlayerEngine engine) async {
    try {
      final fx = ref.read(settingsValueProvider).audioFx;
      final ok = await engine.applyAudioFx(fx);
      if (ok || !_isCurrent(engine) || _fxRefused == fx) return;
      _fxRefused = fx;
      ref.read(noticeProvider.notifier).show("This build can't apply sound effects.");
    } on Object {
      // The film was closed mid-change.
    }
  }

  /// "Repeat this video" (and a repeating folder of one) is mpv's own loop: the film never
  /// reports an end, so no "Up next" card and no second start. Every other ending goes through
  /// the card ([FilmSession.upNextFor]); the two read the same rule ([endAction]).
  Future<void> _applyLoop(PlayerEngine engine) async {
    final cur = state;
    if (cur == null || cur.engine != engine || engine.isDisposed) return;
    final s = ref.read(settingsValueProvider);
    final loop =
        cur.endActionFor(s) == EndAction.loop && (s.repeat == RepeatMode.one || _neighboursKnown);
    await engine.setLoopFile(loop);
  }

  // ───────────────────────────── per-film memory ─────────────────────────────

  /// What this film's choices are stored under: the moviehash, or the URL key of a stream.
  /// A film opened by its locator keeps that key even if the hash turns up later, so what is
  /// read at the next open is what was written at this one.
  MovieHash? get _filmKey => _locatorKey ?? state?.threading.hash ?? _resumeKey;

  /// Notes a choice the viewer just made for this film and saves it, once the hand is still.
  void _remember(FilmPrefs next) {
    _prefsTouched = true;
    if (next == _prefs) return;
    _prefs = next;
    final key = _filmKey;
    if (key == null) return; // no hash and no URL: nothing to remember it by
    _prefsSave?.cancel();
    _prefsSave = Timer(kPrefsSaveAfter, () => unawaited(_writePrefs(key, next)));
  }

  Future<void> _writePrefs(MovieHash key, FilmPrefs prefs) async {
    try {
      await ref.read(databaseProvider).saveFilePrefs(key, prefs.toJson());
    } on Object {
      // A choice that could not be saved still holds for this showing.
    }
  }

  // ───────────────────────────── per-folder memory ─────────────────────────────

  /// Every folder's choices: read from the database once, then kept (this notifier is the
  /// only writer). Never an error: without them a film simply opens the plain way.
  Future<FolderPrefsBook> _folders() => _folderBook ??= _readFolders();

  Future<FolderPrefsBook> _readFolders() async {
    try {
      return FolderPrefsBook.fromJson(await ref.read(databaseProvider).readState(kFolderPrefsKey));
    } on FormatException {
      // What is stored is not JSON any more: start again from nothing.
      return const FolderPrefsBook.empty();
    } on Object {
      // The database did not answer. Not kept, so the next film asks again, and nothing is
      // written meanwhile ([_saveFolders]): a near-empty book must not replace the real one.
      _folderBook = null;
      return const FolderPrefsBook.empty();
    }
  }

  /// What [file]'s folder is remembered under ([folderKeyOf]). A phone's content:// video
  /// has no path: its folder is the one the device library files it under.
  String? _folderKeyFor(OpenedFile file) {
    if (file.isRemote) return null;
    String? libraryFolder;
    if (file.isContentUri) {
      libraryFolder = ref
          .read(deviceLibraryProvider)
          .value
          ?.items
          .where((i) => i.locator == file.locator)
          .firstOrNull
          ?.folderPath;
    }
    return folderKeyOf(file.locator, libraryFolderPath: libraryFolder);
  }

  /// [settings] with the folder's subtitle and audio languages ahead of its own.
  Settings _settingsFor(Settings settings, FolderPrefs folder) {
    final subtitle = folder.subtitleLanguage, audio = folder.audioLanguage;
    if (subtitle == null && audio == null) return settings;
    return settings.copyWith(
      languages: languagesWith(subtitle, settings.languages, max: Settings.maxLanguages),
      audioLanguages: languagesWith(
        audio,
        settings.audioLanguages,
        max: settings.audioLanguages.length + 1,
      ),
    );
  }

  /// Notes a choice the viewer just made as the way this folder is watched, and saves it once
  /// the hand is still (the speed slider is one write).
  void _rememberFolder(FolderPrefs next) {
    final key = _folderKey;
    if (key == null || next == _folder) return;
    _folder = next;
    _folderSave?.cancel();
    _folderSave = Timer(kPrefsSaveAfter, () => unawaited(_writeFolder(key, next)));
  }

  Future<void> _writeFolder(String key, FolderPrefs prefs) =>
      _saveFolders((book) => book.put(key, prefs, clock.now()));

  /// A folder that is watched counts as used, so it is not the one forgotten when the book
  /// is full. Written at most once a day per folder.
  Future<void> _noteFolderUsed(String? key) =>
      _saveFolders((book) => book.touched(key, clock.now()));

  Future<void> _saveFolders(FolderPrefsBook Function(FolderPrefsBook) change) async {
    try {
      final before = await _folders();
      if (_folderBook == null) return; // it could not be read: see [_readFolders]
      final after = change(before);
      if (identical(after, before)) return;
      _folderBook = Future.value(after);
      await ref.read(databaseProvider).writeState(kFolderPrefsKey, after.toJson());
    } on Object {
      // A choice that could not be saved still holds for this showing.
    }
  }

  // ───────────────────────────── per-film memory, read back ─────────────────────────────

  /// The audio track and picture the viewer chose for this film last time. A track id is
  /// only applied if mpv still lists it; nothing here may stop the film.
  Future<void> _restorePrefs(PlayerEngine engine) async {
    final key = _filmKey;
    try {
      if (key != null) {
        final stored = FilmPrefs.fromJson(await ref.read(databaseProvider).filePrefsFor(key));
        if (!_isCurrent(engine)) return;
        // A choice made while the database was being read is newer than anything stored.
        if (!_prefsTouched) {
          _prefs = stored;
          if (!stored.picture.isNeutral) {
            state = state?.copyWith(picture: stored.picture);
            await engine.applyPicture(stored.picture);
          }
          final audio = stored.audioId;
          if (audio != null && (await engine.trackIds('audio')).contains(audio)) {
            await engine.selectAudio(audio);
          }
        }
      }
    } on Object {
      // The film plays without its memory rather than not at all.
    }
    if (!_isCurrent(engine)) return;
    _prefsLoaded = true;
    await _restoreSubtitles(engine);
  }

  /// The remembered subtitle choice (a track of the film, or off) and second subtitle, once:
  /// after the stored choices were read AND threading attached its own pick, so this wins.
  Future<void> _restoreSubtitles(PlayerEngine engine) async {
    if (!_prefsLoaded || !_attachSettled || _subtitlesRestored || !_isCurrent(engine)) return;
    _subtitlesRestored = true;
    // The film's own choice; without one, "off" when that is how its folder is watched.
    final want = _prefs.subtitle ?? (_folderSubtitlesOff ? FilmPrefs.off : null);
    final second = _prefs.secondSubtitleId;
    if (want == null && second == null) return;
    try {
      final ids = await engine.trackIds('sub');
      if (!_isCurrent(engine)) return;
      if (want == FilmPrefs.off) {
        await engine.subtitlesOff();
      } else if (want != null && ids.contains(want)) {
        await engine.selectSubtitle(want);
      }
      if (second == null || !ids.contains(second) || !_isCurrent(engine)) return;
      if (await engine.property('sid') != second) await engine.setSecondarySubtitle(second);
    } on Object {
      // The automatic pick stands.
    }
  }

  /// The Lobby frame. mpv encodes and writes it on its own thread (an async command).
  Future<void> _grabThumbnail(FilmSession s) async {
    final id = s.mediaId;
    if (id == null || s.engine.isDisposed || s.file.isRemote) return;
    if (s.engine.player.state.position < const Duration(seconds: 5)) return;
    final target = await thumbnailTarget(ref, id);
    if (await s.engine.screenshotTo(target)) await thumbnailWritten(ref, id);
  }

  void _watchCompletion(PlayerEngine engine) {
    // A dead link or an undecodable file may say so before or after the one timed check:
    // look again a moment after every error mpv reports.
    unawaited(_errorSub?.cancel());
    _errorSub = engine.player.stream.error.listen((_) {
      _stuckCheck?.cancel();
      _stuckCheck = Timer(const Duration(seconds: 2), () => unawaited(_failIfStuck(engine)));
    });
    unawaited(_playingSub?.cancel());
    _playingSub = engine.player.stream.playing.listen((playing) {
      // The pause that lasts as long as a scrub is not the film stopping: other apps' music
      // must not start up for it.
      if (!playing && _scrub.resumes) return;
      if (_isCurrent(engine)) unawaited(_focus.setPlaying(playing));
    });
    // The engine stepped the picture quality down because frames were being dropped: said
    // once a film, so the viewer knows why the picture changed.
    unawaited(_qualitySub?.cancel());
    _qualitySub = engine.qualityLowered.listen((_) {
      if (!_isCurrent(engine) || _qualitySaid) return;
      _qualitySaid = true;
      ref.read(noticeProvider.notifier).show(kQualityLowered);
    });
    unawaited(_trialSub?.cancel());
    _trialSub = null;
    if (_softwareTrial) _watchSoftwareTrial(engine);
    unawaited(_completedSub?.cancel());
    _completedSub = engine.player.stream.completed.listen((done) {
      if (!_isCurrent(engine)) return;
      if (!done) {
        cancelUpNext(); // sought back from the end, or played again
        return;
      }
      unawaited(_saveResume());
      // "End of this film" stays set: it is what holds back "Up next" ([FilmSession.upNextFor]).
      if (state?.sleep == SleepTimer.endOfFilm) {
        ref.read(noticeProvider.notifier).show('Sleep timer: the video has ended. Good night.');
      }
      _startUpNext(engine);
    });
  }

  /// A film that would not play was opened again without hardware decoding. Once it has
  /// really moved (two seconds of film, not just "playing"), offer to keep it that way.
  void _watchSoftwareTrial(PlayerEngine engine) {
    Duration? from;
    _trialSub = engine.player.stream.position.listen((at) {
      if (at <= Duration.zero) return;
      final start = from ??= at;
      if (at - start < const Duration(seconds: 2)) return;
      unawaited(_trialSub?.cancel());
      _trialSub = null;
      _softwareTrial = false;
      if (!_isCurrent(engine) || state?.error != null) return;
      ref
          .read(noticeProvider.notifier)
          .show(
            kPlayingInSoftware,
            actionLabel: 'Keep it off',
            onAction: () => unawaited(setHardwareDecoding(false)),
            duration: const Duration(seconds: 10),
          );
    });
  }

  /// The film has ended: if its end starts another ([FilmSession.upNextFor]), that one plays
  /// after [kUpNextCountdown] unless the viewer cancels. Seen or unseen, the same timer.
  void _startUpNext(PlayerEngine engine) {
    final cur = state;
    if (cur == null || cur.error != null) return;
    final next = cur.upNextFor(ref.read(settingsValueProvider));
    if (next == null) return;
    // The countdown is time the next episode's subtitle search can have for nothing: but
    // only in a folder whose videos do get their subtitles online.
    if (searchAheadWorthwhile(cur.threading, searchedOnline: _searchedOnline)) {
      unawaited(_prewarm(next));
    }
    _upNext?.cancel();
    _upNext = Timer(kUpNextCountdown, () {
      _upNext = null;
      if (_isCurrent(engine)) unawaited(playUpNext());
    });
    state = cur.copyWith(upNextAt: clock.now().add(kUpNextCountdown));
  }

  /// Asks now what the film at [locator] will ask when it opens (see
  /// [SubtitlePorts.prewarm]), with the languages its own folder is watched in. A folder
  /// where subtitles are off asks nothing. Never an error.
  Future<void> _prewarm(String locator) async {
    try {
      final file = await fileFromPath(locator);
      if (file == null || file.isRemote) return;
      final folder = (await _folders()).of(_folderKeyFor(file));
      if (folder.subtitlesOff) return;
      final settings = _settingsFor(ref.read(settingsValueProvider), folder);
      await SubtitlePorts.prewarm(ref, file, settings, parsed: _parsedOf(file));
    } on Object {
      // The next film searches for itself when it opens.
    }
  }

  /// "Cancel" on the card (or the film moved away from its end): this film stays.
  void cancelUpNext() {
    _upNext?.cancel();
    _upNext = null;
    final cur = state;
    if (cur != null && cur.upNextAt != null) state = cur.copyWith(clearUpNext: true);
  }

  void _fail(PlayerEngine engine) {
    final cur = state;
    if (cur == null || cur.engine != engine || cur.error != null) return;
    // The sentence first: ending the leader below must not "start" a film that cannot play.
    state = cur.copyWith(error: kCannotPlay);
    _machine?.skip();
    unawaited(engine.pause()); // never a black screen that claims to be playing
  }

  Future<void> _recordMedia(OpenedFile file, PlayerEngine engine, MovieHash? hash) async {
    final db = ref.read(databaseProvider);
    final parsed = state?.parsed;
    final id = await db.upsertMedia(
      locator: file.locator,
      displayName: file.displayName,
      sizeBytes: file.sizeBytes,
      hash: hash,
      origin: file.isContentUri ? 'contentUri' : 'localPath',
      title: parsed?.confidence == NameConfidence.low ? null : parsed?.title,
      year: parsed?.year,
    );
    final delay = hash == null ? 0 : await db.offsetFor(hash);
    if (!_isCurrent(engine)) return;
    if (!(_mediaIdReady?.isCompleted ?? true)) _mediaIdReady!.complete(id);
    state = state!.copyWith(mediaId: id, delayMs: delay);
    if (delay != 0) await engine.setSubDelayMs(delay);
  }

  /// A download that lands after its film was closed must not retitle the next one.
  Future<void> _retitle(PlayerEngine engine, String title, int? year) async {
    final id = state?.mediaId;
    if (!_isCurrent(engine) || id == null) return;
    await ref.read(databaseProvider).setTitle(id, title, year);
    final now = state;
    if (now != null && now.engine == engine) state = now.copyWith(title: title);
  }

  /// Every change of the machine's state. What it means for the film is one rule,
  /// [leaderCue]: the film waits for what is on this device and for nothing else. The moment
  /// the search goes online the film starts; what the search finds later is attached to the
  /// playing film and said once ("English subtitles added."), and a search that finds
  /// nothing says why once, with the way to the subtitle sheet, where its rows, the retry and
  /// the search by hand are.
  void _onThreading(PlayerEngine engine, ThreadingState t) {
    final cur = state;
    if (cur == null || cur.engine != engine) return;
    final cue = leaderCue(
      t,
      started: cur.started,
      attachedOnce: _attachedOnce,
      unheard: _searchUnheard,
      choseByHand: _choseByHand,
    );
    if (cue.heard) _searchUnheard = false;
    if (t.phase == LeaderPhase.searching || t.phase == LeaderPhase.downloading) {
      _searchedOnline = true;
    }
    // ONE change of state: "searching online" and "started" arrive together, so nothing that
    // watches the session ever sees a search holding a film that has not begun.
    state = cur.copyWith(threading: t, started: cue.begin ? true : null);
    if (t.phase == LeaderPhase.done) _attachedOnce = true;
    final attach = cue.attach;
    if (attach != null) unawaited(_attach(engine, attach, explicit: cue.explicit));
    final stall = cue.stall, added = cue.added;
    if (cue.begin) {
      unawaited(_began(engine, cur, stall: stall));
    } else if (stall != null) {
      _sayStall(engine, stall);
    } else if (added != null) {
      _sayAdded(engine, added);
    }
  }

  /// [explicit]: the leader ended in a decision ("Play without subtitles", or a print). Only
  /// then does "no subtitles" switch off the track mpv selected by itself.
  Future<void> _attach(PlayerEngine engine, SubtitleTrackRef a, {required bool explicit}) async {
    try {
      switch (a) {
        case ExternalSubtitle():
          await engine.attachSubtitle(a.path, language: a.language);
          if (!engine.isDisposed) mark(Mark.subsAttached);
        case EmbeddedSubtitle():
          if (await engine.whenLoaded()) {
            await engine.selectSubtitle(a.mpvTrackId);
            mark(Mark.subsAttached);
          }
        case NoSubtitle():
          if (explicit) await engine.subtitlesOff();
      }
      final now = state;
      final delay = now != null && now.engine == engine ? now.delayMs : 0;
      if (delay != 0) await engine.setSubDelayMs(delay);
    } on Object {
      // The film was closed while the subtitle was being attached.
    }
    if (!_isCurrent(engine)) return;
    _attachSettled = true;
    await _restoreSubtitles(engine);
  }

  /// House lights fully down: the film starts. Does nothing for a film already started.
  Future<void> _begin(PlayerEngine engine) async {
    final cur = state;
    if (cur == null || cur.engine != engine || cur.started) return;
    state = cur.copyWith(started: true);
    await _began(engine, cur);
  }

  /// The film has just been marked started ([was] is the session before that): play, at the
  /// resume point, and say in ONE notice what the viewer should know about how it starts:
  /// where it resumed (with the way back to the beginning), a speed carried over from the
  /// folder's last video (with the way back to normal), and, started because the subtitle
  /// search stalled at once ([stall]), why there are no subtitles (with the way to the sheet
  /// where the search carries on).
  Future<void> _began(PlayerEngine engine, FilmSession was, {Stalled? stall}) async {
    if (was.error != null) return; // nothing to play: the "can't play this file" card is up
    mark(Mark.play);
    // Told to play first; the notice is put up in the same turn, before anything is awaited.
    // A search that stalls a moment later (no key, offline) then finds the opening notice
    // already there and takes its words along ([_sayStall]), instead of being overwritten.
    final playing = engine.play();
    _sayOpening(engine, stall);
    await playing;
  }

  void _sayOpening(PlayerEngine engine, Stalled? stall) {
    final at = _resumeAt;
    final rate = _carriedRate;
    _carriedRate = null; // said once
    _beganAt = clock.now();
    _saidResume = at;
    _saidRate = rate;
    final why = stall == null ? null : _stallSentence(stall);
    final text = openingSentence(resumedAt: at, carriedRate: rate, stall: why);
    if (text.isEmpty) return;
    final notice = ref.read(noticeProvider.notifier);
    if (why != null) {
      notice.show(
        text,
        actionLabel: 'Subtitles…',
        onAction: () => _openSubtitleSheet(engine),
        duration: const Duration(seconds: 8),
      );
    } else if (rate != null) {
      notice.show(
        text,
        actionLabel: 'Normal speed',
        onAction: () {
          if (_isCurrent(engine)) unawaited(setRate(1));
        },
        duration: const Duration(seconds: 8),
      );
    } else {
      notice.show(
        text,
        actionLabel: 'Start over',
        onAction: () {
          _resumeDeclined = true;
          if (_isCurrent(engine)) unawaited(engine.seekTo(Duration.zero));
        },
        duration: _openingNoticeFor,
      );
    }
  }

  void _openSubtitleSheet(PlayerEngine engine) {
    if (_isCurrent(engine)) ref.read(boothOpenProvider.notifier).set(true);
  }

  /// A stall's sentence, or null when it should not be said: "add your API key" is said once
  /// a run, not at every film.
  String? _stallSentence(Stalled stall) {
    if (stall.failure == ThreadingFailure.noApiKey) {
      if (_noKeySaid) return null;
      _noKeySaid = true;
    }
    return stall.sentence.isEmpty ? null : stall.sentence;
  }

  /// How long after the film began a notice still repeats what the opening one said: the
  /// time that one would have stayed up.
  static const Duration _openingNoticeFor = Duration(seconds: 6);

  /// The film's own search stalled behind the playing film: one sentence says why, and its
  /// action opens the subtitle sheet. It replaces the opening notice when it comes this soon
  /// after it, so it carries that notice's words along.
  void _sayStall(PlayerEngine engine, Stalled stall) {
    if (!_isCurrent(engine) || state?.error != null) return;
    final why = _stallSentence(stall);
    if (why == null) return;
    final began = _beganAt;
    final fresh = began != null && clock.now().difference(began) < _openingNoticeFor;
    ref
        .read(noticeProvider.notifier)
        .show(
          openingSentence(
            resumedAt: fresh && !_resumeDeclined ? _saidResume : null,
            carriedRate: fresh ? _saidRate : null,
            stall: why,
          ),
          actionLabel: 'Subtitles…',
          onAction: () => _openSubtitleSheet(engine),
          duration: const Duration(seconds: 8),
        );
  }

  /// The film's own search found its subtitles after the film had started: they are on now,
  /// and one tap takes them off again.
  void _sayAdded(PlayerEngine engine, ExternalSubtitle added) {
    if (!_isCurrent(engine) || state?.error != null) return;
    ref
        .read(noticeProvider.notifier)
        .show(
          subtitlesAddedSentence(added.language),
          actionLabel: 'Off',
          onAction: () {
            if (_isCurrent(engine)) unawaited(subtitlesOff());
          },
          duration: const Duration(seconds: 6),
        );
  }

  // ───────────────────────────── controls ─────────────────────────────

  Future<void> setDelay(int ms) async {
    final cur = state;
    if (cur == null) return;
    state = cur.copyWith(delayMs: ms);
    await cur.engine.setSubDelayMs(ms);
    final h = cur.threading.hash ?? _resumeKey;
    if (h != null) await ref.read(databaseProvider).saveOffset(h, ms);
  }

  Future<void> setAudioDelay(int ms) async {
    final cur = state;
    if (cur == null) return;
    final v = ms.clamp(-5000, 5000);
    state = cur.copyWith(audioDelayMs: v);
    await cur.engine.setAudioDelayMs(v);
  }

  /// Levels, rotation, zoom and deinterlacing: applied now, remembered for this film.
  Future<void> setPicture(PictureAdjust picture) async {
    final cur = state;
    if (cur == null || cur.picture == picture) return;
    state = cur.copyWith(picture: picture);
    _remember(_prefs.copyWith(picture: picture));
    await cur.engine.applyPicture(picture);
  }

  /// The audio track the viewer picked (menu or A): this film opens with it next time.
  Future<void> selectAudio(String id) async {
    final engine = state?.engine;
    if (engine == null) return;
    _remember(_prefs.copyWith(audioId: id));
    // Its language is how the rest of the folder is listened to (an untagged track says
    // nothing about that).
    final language = shortLanguage(
      engine.snapshot.audioTracks.where((t) => t.id == id).firstOrNull?.language,
    );
    if (language != null) _rememberFolder(_folder.copyWith(audioLanguage: language));
    await engine.selectAudio(id);
  }

  /// The speed menu, `[` / `]` and the fine slider: applied now, and the speed the next video
  /// of this folder opens at (normal speed is remembered as nothing at all).
  Future<void> setRate(double rate) async {
    final engine = state?.engine;
    if (engine == null) return;
    final value = rate.clamp(kMinSpeed, kMaxSpeed).toDouble();
    _carriedRate = null;
    _saidRate = null;
    _rememberFolder(_folder.withRate(value));
    await engine.setRate(value);
  }

  /// The viewer chose the film's subtitles by hand. A result of the film's own search that
  /// lands afterwards is kept (the subtitle menu offers it) but no longer switched on over
  /// that choice, and the folder's "off" no longer applies to this film.
  ///
  /// Also before the film has started (a subtitle file dropped on the window while the film
  /// is still being looked up): [_choseByHand] holds from any moment. And the film's own
  /// search has nothing left to announce: not what it found, not that it found nothing.
  void _subtitleChosenByHand() {
    _folderSubtitlesOff = false;
    _choseByHand = true;
    _searchUnheard = false;
    if (state?.started ?? false) _attachedOnce = true;
  }

  /// An explicit subtitle choice. Only a track of the film itself can be remembered: a loaded
  /// or downloaded file gets a new id every showing, so picking one goes back to automatic.
  Future<void> selectSubtitle(String id) async {
    final engine = state?.engine;
    if (engine == null) return;
    _subtitleChosenByHand();
    _remember(
      engine.isExternal(id) ? _prefs.copyWith(clearSubtitle: true) : _prefs.copyWith(subtitle: id),
    );
    // Its language leads in this folder from now on. A track that names no language only
    // ends a folder-wide "off": the viewer does want subtitles here.
    _rememberSubtitleLanguage(
      engine.snapshot.subtitleTracks.where((t) => t.id == id).firstOrNull?.language,
    );
    // The same track twice (bottom and top) helps nobody.
    if (engine.snapshot.secondarySubtitleId == id) await setSecondSubtitle(null);
    await engine.selectSubtitle(id);
  }

  Future<void> subtitlesOff() async {
    final engine = state?.engine;
    if (engine == null) return;
    _subtitleChosenByHand();
    _remember(_prefs.copyWith(subtitle: FilmPrefs.off));
    _rememberFolder(_folder.copyWith(subtitle: FolderPrefs.off));
    await engine.subtitlesOff();
  }

  /// The subtitle Marquee found for this film: the automatic pick again, next time too.
  Future<void> useAttachedSubtitle() async {
    final cur = state;
    final a = cur?.threading.attached;
    if (cur == null || a is! ExternalSubtitle) return;
    _subtitleChosenByHand();
    _remember(_prefs.copyWith(clearSubtitle: true));
    _rememberSubtitleLanguage(a.language);
    await cur.engine.attachSubtitle(a.path, language: a.language);
  }

  /// A subtitle in [language] was chosen: the folder's later videos look for that language
  /// first (and a folder-wide "off" is over).
  void _rememberSubtitleLanguage(String? language) {
    final short = shortLanguage(language);
    if (short != null) {
      _rememberFolder(_folder.copyWith(subtitle: short));
    } else if (_folder.subtitlesOff) {
      _rememberFolder(_folder.copyWith(clearSubtitle: true));
    }
  }

  /// A second text subtitle at the top of the picture, or null for none.
  Future<void> setSecondSubtitle(String? id) async {
    final engine = state?.engine;
    if (engine == null) return;
    _remember(
      id == null || engine.isExternal(id)
          ? _prefs.copyWith(clearSecondSubtitle: true)
          : _prefs.copyWith(secondSubtitleId: id),
    );
    await engine.setSecondarySubtitle(id);
  }

  /// The volume slider, wheel, keys and swipes. Remembered for the next film, once the hand
  /// is still ([kVolumeSaveAfter]).
  Future<void> setVolume(double v) async {
    final engine = state?.engine;
    if (engine == null) return;
    final value = v.clamp(0, Settings.maxVolume).toDouble();
    await engine.setVolume(value);
    _volumeSave?.cancel();
    _volumeSave = Timer(kVolumeSaveAfter, () => unawaited(_persistVolume(value)));
  }

  Future<void> _persistVolume(double v) async {
    final s = ref.read(settingsProvider).value;
    if (s == null || s.volume == v) return;
    await ref.read(settingsProvider.notifier).edit((s) => s.copyWith(volume: v));
  }

  /// The PiP window was closed, or the app went to the background without one: pause, so
  /// nothing plays unseen. Resume is the user's call.
  ///
  /// Also what a call or unplugged headphones do ([AudioFocus]). A film held by a scrub is
  /// paused already: there this only makes sure the scrub does not end in playing.
  void pauseUnseen() {
    final engine = state?.engine;
    if (engine == null || engine.isDisposed) return;
    final held = _pausedOnPurpose();
    if (!engine.player.state.playing) {
      if (held) unawaited(_saveResume());
      return;
    }
    unawaited(engine.pause());
    unawaited(_saveResume());
  }

  /// A print picked by hand is a new choice: a remembered "off" or embedded track gives way.
  Future<void> pick(ScoredCandidate c) async {
    _attachedOnce = false;
    _choseByHand = false;
    _searchUnheard = false;
    _folderSubtitlesOff = false;
    _remember(_prefs.copyWith(clearSubtitle: true));
    _rememberSubtitleLanguage(c.candidate.language);
    final machine = _machine;
    final engine = state?.engine;
    if (machine == null || engine == null) return;
    await machine.pick(c);
    // The download did not happen (no downloads left, offline, …). The subtitle sheet shows
    // why; picked from the player's menu, with the sheet shut, nothing else would.
    final after = machine.state;
    final ev = after.event;
    if (ev is! Stalled || !identical(after.picked, c) || !identical(_machine, machine)) return;
    if (ref.read(boothOpenProvider) || !(state?.started ?? false)) return;
    _sayStall(engine, ev);
  }

  Future<void> findAnother(String query) async {
    _attachedOnce = false;
    _choseByHand = false;
    _searchUnheard = false;
    _folderSubtitlesOff = false;
    _remember(_prefs.copyWith(clearSubtitle: true));
    final m = _machine;
    final cur = state;
    if (m == null || cur == null) return;
    if (query.trim().isNotEmpty) {
      await m.manualSearch(query);
    } else if (cur.file.isRemote) {
      await m.manualSearch(cur.parsed?.title ?? cur.file.displayName);
    } else {
      await m.filenameSearch();
    }
  }

  void skipSubtitles() {
    _searchUnheard = false;
    _machine?.skip();
  }

  /// The Booth's fallback rows while the film plays. Each one may end in a new subtitle, so
  /// each one re-arms the attach (like [pick] and [findAnother]).
  Future<void> retrySubtitles() async {
    _attachedOnce = false;
    _choseByHand = false;
    _searchUnheard = false;
    await _machine?.retry();
  }

  Future<void> searchByFilename() async {
    _attachedOnce = false;
    _choseByHand = false;
    _searchUnheard = false;
    await _machine?.filenameSearch();
  }

  Future<void> searchSubdl() async {
    _attachedOnce = false;
    _choseByHand = false;
    _searchUnheard = false;
    await _machine?.subdlSearch();
  }

  /// "Load subtitle file…" or a subtitle dropped on the picture.
  Future<void> loadSubtitleFile(String path) async {
    final engine = state?.engine;
    if (engine == null) return;
    _subtitleChosenByHand();
    _remember(_prefs.copyWith(clearSubtitle: true));
    if (_folder.subtitlesOff) _rememberFolder(_folder.copyWith(clearSubtitle: true));
    await engine.attachSubtitle(path, title: p.basename(path));
    ref.read(noticeProvider.notifier).show('Subtitles loaded: ${p.basename(path)}');
  }

  /// "Load subtitle file…": the picker, then the file. On Android the picker is our own
  /// activity, so it must not count as going Home (which would shrink the film into PiP).
  Future<void> pickAndLoadSubtitle() async {
    final path = await ref.read(pipProvider.notifier).withoutAutoEnter(pickSubtitleFile);
    if (path != null) await loadSubtitleFile(path);
  }

  /// L: set A, then B (the loop starts), then clear.
  Future<void> toggleLoop() async {
    final cur = state;
    if (cur == null) return;
    // The place the clock shows: after a jump that is where the film is going, which mpv's
    // own position only says once it has landed.
    final pos = cur.engine.snapshot.position;
    final notice = ref.read(noticeProvider.notifier);
    if (cur.loopA == null) {
      state = cur.copyWith(loopA: pos);
      await cur.engine.setLoop(pos, null);
      notice.show('Loop start set at ${shortClock(pos)}. Press L again for the end.');
    } else if (cur.loopB == null) {
      final a = pos < cur.loopA! ? pos : cur.loopA!;
      final b = pos < cur.loopA! ? cur.loopA! : pos;
      if (b - a < const Duration(milliseconds: 500)) return;
      state = cur.copyWith(loopA: a, loopB: b);
      await cur.engine.setLoop(a, b);
      notice.show('Looping ${shortClock(a)} to ${shortClock(b)}');
    } else {
      state = cur.copyWith(clearLoop: true);
      await cur.engine.setLoop(null, null);
      notice.show('Loop off');
    }
  }

  /// How the picture meets the screen: for this film now, and for every film after it
  /// (someone who pinches to "Fill" on a tall phone wants it at the next episode too).
  void setFit(PictureFit fit) {
    final cur = state;
    if (cur != null) state = cur.copyWith(fit: fit);
    if (ref.read(settingsProvider).value?.pictureFit == fit.name) return;
    unawaited(_editSettings((s) => s.copyWith(pictureFit: fit.name)));
  }

  Future<void> _editSettings(Settings Function(Settings) change) async {
    try {
      await ref.read(settingsProvider.notifier).edit(change);
    } on Object {
      // A setting that could not be saved still holds for this showing.
    }
  }

  // ───────────────────────────── scrubbing ─────────────────────────────

  /// A finger (or the mouse) took hold of the seek bar, or began a swipe across the picture:
  /// the film pauses for as long as it is held, so the pictures it passes are seen and not
  /// heard. A stream is left alone: every jump would be a new request, so it is sought once,
  /// on release ([scrubEnd]).
  ///
  /// A film taken hold of at its end is being looked at again: "Up next" stops counting. The
  /// picture follows the hand by seeks that do not take back "the film has ended" (only the
  /// one on release does), so the countdown would otherwise run out under the finger.
  void scrubStart() {
    final cur = state;
    if (cur == null || cur.file.isRemote || cur.engine.isDisposed) return;
    cancelUpNext();
    if (_scrub.active) return; // already held
    // Taken hold of again before the last scrub's film had landed and played on: that play
    // is this scrub's to make now, when it ends.
    final landing = identical(_landing, cur.engine);
    if (landing) _landing = null;
    final playing = landing || cur.engine.player.state.playing;
    if (_scrub.begin(playing: playing)) unawaited(cur.engine.pause());
  }

  /// The hand moved to [to]: the picture follows it, by keyframe (the engine keeps to a few
  /// a second, the latest place winning).
  void scrub(Duration to) {
    final cur = state;
    if (cur == null || cur.file.isRemote || cur.engine.isDisposed) return;
    if (!_scrub.active) scrubStart();
    cancelUpNext();
    unawaited(cur.engine.scrubTo(to));
  }

  /// The hand let go at [to]: the film lands there exactly, and plays on if it was playing
  /// when the scrub began and nothing paused it on purpose since ([_pausedOnPurpose]): not
  /// while the hand held it, and not while it was on its way to [to] either.
  Future<void> scrubEnd(Duration to) async {
    final engine = state?.engine;
    final wasPlaying = _scrub.end();
    if (engine == null || engine.isDisposed) return;
    if (wasPlaying) _landing = engine;
    await engine.seekTo(to);
    final play = identical(_landing, engine);
    if (play) _landing = null;
    if (play && _isCurrent(engine)) await engine.play();
  }

  /// The film a finished scrub is still landing, and will play on when it has.
  PlayerEngine? _landing;

  /// The film is being paused on purpose (headphones unplugged, a call, the sleep timer, the
  /// app going unseen). A scrub has it paused already, so the pause itself does nothing: what
  /// has to change is the scrub's end, which must not play the film again. True when a scrub
  /// (held, or landing) was told so: the film is then as good as paused, whatever
  /// `playing` says, and other apps may have the sound.
  bool _pausedOnPurpose() {
    final landing = _landing != null;
    _landing = null;
    if (!_scrub.pausedOnPurpose() && !landing) return false;
    unawaited(_focus.setPlaying(false));
    return true;
  }

  // ───────────────────────────── hardware decoding ─────────────────────────────

  /// The switch in the player's Picture menu: applied to the open film at once, and saved as
  /// the setting for every film after it.
  Future<void> setHardwareDecoding(bool on) async {
    final engine = state?.engine;
    _softwareTrial = false;
    _hwdecTold = on;
    if (engine != null && !engine.isDisposed) await engine.setHwdec(on);
    await _editSettings((s) => s.copyWith(hwdec: on ? 'auto-safe' : 'no'));
  }

  /// "Try without hardware decoding" on the card for a film that would not play: the same
  /// file again, decoded in software for this showing only. Settings are not touched; if the
  /// film then plays, a notice offers to keep it off ([_watchSoftwareTrial]).
  Future<void> retryWithoutHardwareDecoding() async {
    final cur = state;
    if (cur == null) return;
    mark(Mark.openTap);
    await _enqueue(cur.file, software: true);
  }

  void setSleep(SleepTimer t) {
    final cur = state;
    if (cur == null) return;
    _sleepTimer?.cancel();
    state = cur.copyWith(sleep: t);
    // "End of this film" must let a repeating film end; any other choice gives the loop back.
    unawaited(_applyLoop(cur.engine));
    final after = t.after;
    if (after != null) {
      final engine = cur.engine;
      _sleepTimer = Timer(after, () {
        if (!_isCurrent(engine)) return;
        _pausedOnPurpose(); // a scrub in progress must not play the film again as it ends
        unawaited(engine.pause());
        state = state?.copyWith(sleep: SleepTimer.off);
        ref.read(noticeProvider.notifier).show('Sleep timer: paused. Good night.');
      });
    }
    ref
        .read(noticeProvider.notifier)
        .show(t == SleepTimer.off ? 'Sleep timer off' : 'Sleep timer: ${t.label.toLowerCase()}');
  }

  /// The frame as you see it, to Pictures\Marquee, with the subtitles mpv draws. A line that
  /// Flutter draws (Android: every plain text subtitle) is not in the frame mpv saves. Having
  /// mpv draw it for that one frame would mean switching its own drawing on under the line
  /// on screen, in the film's size and in a font that has no letters for some scripts, so
  /// the picture is saved without it and the notice says so.
  Future<void> screenshot() async {
    final cur = state;
    if (cur == null) return;
    final pos = cur.engine.player.state.position;
    final leftOut = cur.engine.drawsSubtitlesInFlutter && !cur.engine.subtitleCue.isEmpty;
    final stem = p
        .basenameWithoutExtension(cur.file.displayName)
        .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
    final stamp = shortClock(pos).replaceAll(':', '.');
    try {
      final dir = await screenshotDir();
      final path = p.join(dir.path, '$stem $stamp.jpg');
      final ok = await cur.engine.screenshotTo(path, subtitles: true);
      // Android: the app's own Pictures folder is invisible to the Gallery; hand the frame to
      // MediaStore (Android 10+) and keep the private copy only when that is not possible.
      final inGallery =
          ok && Platform.isAndroid && await saveImageToGallery(path, p.basename(path));
      if (inGallery) unawaited(File(path).delete().then<void>((_) {}, onError: (Object _) {}));
      ref
          .read(noticeProvider.notifier)
          .show(
            screenshotSentence(
              saved: ok,
              inGallery: inGallery,
              folder: dir.path,
              subtitleLeftOut: leftOut,
            ),
          );
    } on Object {
      ref
          .read(noticeProvider.notifier)
          .show(screenshotSentence(saved: false, inGallery: false, folder: ''));
    }
  }

  /// What the "Skip intro" button would do right now, if the film is inside such a chapter.
  ({String label, double toSeconds})? get skippable {
    final cur = state;
    if (cur == null || cur.threadingVisible || cur.engine.isDisposed) return null;
    final st = cur.engine.player.state;
    return skippableChapter(
      cur.chapters,
      st.position.inMilliseconds / 1000,
      st.duration.inMilliseconds / 1000,
      hasNext: cur.nextPath != null,
    );
  }

  /// The "Skip intro" button and Enter: on to the next chapter, or (closing credits with
  /// another episode waiting) straight to the next film. The label of what was skipped, or
  /// null when there was nothing to skip.
  Future<String?> skipChapter() async {
    final cur = state;
    final skip = skippable;
    if (cur == null || skip == null) return null;
    if (skip.toSeconds >= cur.engine.player.state.duration.inMilliseconds / 1000) {
      await playNeighbour(next: true);
    } else {
      await cur.engine.seekTo(Duration(milliseconds: (skip.toSeconds * 1000).round()));
    }
    return skip.label;
  }

  /// The "Up next" card: the film the end of this one leads to (the next, or, with the
  /// folder on repeat, the first again). open() is serialised, so the countdown and a tap on
  /// "Play now" landing together still start it once.
  Future<void> playUpNext() async {
    final path = state?.upNextFor(ref.read(settingsValueProvider));
    if (path != null) await openLocator(path);
  }

  /// N / P: the folder's next or previous film. With the folder on repeat, N on the last film
  /// goes round to the first.
  Future<void> playNeighbour({required bool next}) async {
    final cur = state;
    var path = next ? cur?.nextPath : cur?.previousPath;
    if (path == null && next && ref.read(settingsValueProvider).repeat == RepeatMode.all) {
      path = cur?.firstPath;
    }
    if (path == null) {
      ref
          .read(noticeProvider.notifier)
          .show(
            next
                ? 'This is the last video in the folder.'
                : 'This is the first video in the folder.',
          );
      return;
    }
    await openLocator(path);
  }

  /// The seek bar's preview frames for the open film, made the first time they are asked for.
  /// Null when this film gets none ([seekPreviewAllowed]) or its preview has failed: the seek
  /// bar then shows the time alone.
  SeekPreview? seekPreview() {
    final cur = state;
    if (cur == null || cur.engine.isDisposed || cur.error != null) return null;
    final allowed = seekPreviewAllowed(
      enabled: ref.read(settingsValueProvider).seekPreview,
      desktop: PlayerEngine.isDesktop,
      remote: cur.file.isRemote,
      contentUri: cur.file.isContentUri,
    );
    if (!allowed) {
      _dropPreview(); // switched off in Settings while the film plays
      return null;
    }
    final existing = _preview;
    // One that failed is not made again: this film has no preview.
    if (existing != null) return existing.usable ? existing : null;
    return _preview = SeekPreview(cur.file.locator);
  }

  void _dropPreview() {
    _preview?.dispose();
    _preview = null;
  }

  /// Saves where you are (every 5 s, on close, when the app goes to the background), and any
  /// choice for this film still waiting to be written.
  Future<void> saveResumeNow() async {
    final key = _filmKey;
    if (key != null && (_prefsSave?.isActive ?? false)) {
      _prefsSave?.cancel();
      await _writePrefs(key, _prefs);
    }
    final folderKey = _folderKey;
    if (folderKey != null && (_folderSave?.isActive ?? false)) {
      _folderSave?.cancel();
      await _writeFolder(folderKey, _folder);
    }
    await _saveResume();
  }

  Future<void> _saveResume([FilmSession? of]) async {
    final cur = of ?? state;
    final key = cur?.threading.hash ?? _resumeKey;
    if (cur == null || key == null || !cur.started || cur.engine.isDisposed) return;
    final s = cur.engine.snapshot;
    if (s.duration == Duration.zero) return;
    final pos = s.completed ? s.duration : s.position;
    if (pos == Duration.zero) return; // never overwrite a resume point before playback moved
    // Paused: the 5 s tick has nothing new to say (and every write re-runs the Lobby query).
    final last = _lastSaved;
    if (last != null && last.key == key && last.positionMs == pos.inMilliseconds) return;
    _lastSaved = (key: key, positionMs: pos.inMilliseconds);
    final db = ref.read(databaseProvider);
    await db.saveResume(key, pos.inMilliseconds, s.duration.inMilliseconds);
    // The hash arrived after the film opened by its locator: keep that key current as well.
    final byLocator = _locatorKey;
    if (byLocator != null && byLocator != key) {
      await db.saveResume(byLocator, pos.inMilliseconds, s.duration.inMilliseconds);
    }
  }

  /// House lights up: the room changes at once; the resume point, the Lobby frame and the
  /// player's disposal follow behind it.
  ///
  /// [takeFrame] false: the frame on screen is not kept as the film's Home picture. That is
  /// how a film is closed when another takes its place at once (the next episode must not
  /// wait for a JPEG of this one's credits). The closing credits are never kept either
  /// ([closingFrameWanted]): the frame taken earlier in the film stays.
  Future<void> close({bool toLobby = true, bool takeFrame = true}) async {
    final cur = state;
    if (toLobby && cur != null) mark(Mark.closeTap);
    _cancelTimers();
    _dropPreview();
    _machine?.dispose();
    _machine = null;
    _scrub.reset();
    _landing = null;
    if (toLobby) _queue = const []; // the list goes with the film
    if (cur == null) return;
    // Read everything from the player BEFORE the room changes; write it after.
    final resume = _saveResume(cur);
    final at = cur.engine.isDisposed ? null : cur.engine.snapshot;
    final frame =
        at != null &&
        cur.started &&
        cur.error == null &&
        closingFrameWanted(replaced: !takeFrame, position: at.position, duration: at.duration);
    final folderKey = _folderKey;
    final folder = (_folderSave?.isActive ?? false) ? _folder : null;
    _folderSave?.cancel();
    final volume = (_volumeSave?.isActive ?? false) ? cur.engine.player.state.volume : null;
    _volumeSave?.cancel();
    final prefsKey = _locatorKey ?? cur.threading.hash ?? _resumeKey;
    final prefs = (_prefsSave?.isActive ?? false) ? _prefs : null;
    _prefsSave?.cancel();
    state = null;
    ref.read(boothOpenProvider.notifier).set(false);
    ref.read(cueSheetProvider.notifier).set(false);
    ref.read(pinnedProvider.notifier).set(false); // the Lobby never floats above other windows
    if (toLobby) {
      ref.read(fullscreenProvider.notifier).set(false);
      ref.read(roomProvider.notifier).go(Room.lobby);
    }
    try {
      await resume;
      if (prefs != null && prefsKey != null) await _writePrefs(prefsKey, prefs);
      if (folder != null && folderKey != null) await _writeFolder(folderKey, folder);
      if (frame) await _grabThumbnail(cur);
      if (volume != null) await _persistVolume(volume);
    } on Object {
      // The film is closing either way.
    } finally {
      await cur.engine.dispose();
    }
  }

  String exportName() =>
      'marquee-library-${DateTime.now().toIso8601String().substring(0, 10)}.json';
}

final sessionProvider = NotifierProvider<SessionNotifier, FilmSession?>(SessionNotifier.new);

/// position/duration/tracks at 10 Hz, never 60. Watch it through `select` (see
/// `ControlsLayer`): only the controls need the clock, and only while they show.
final playbackProvider = StreamProvider<PlaybackState>((ref) {
  final engine = ref.watch(sessionProvider.select((s) => s?.engine));
  if (engine == null) return Stream.value(const PlaybackState());
  return engine.states;
});

String prettyJson(Object? o) => const JsonEncoder.withIndent('  ').convert(o);
