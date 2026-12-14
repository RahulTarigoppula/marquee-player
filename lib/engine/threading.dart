// The leader state machine (§6.5). Each numeral is a promise: the sweep advances only while
// the current phase is pending, and a failure FREEZES it where it stands.
//
//   idle ─open─► hashing ─► searching ─► downloading ─► flash ─► done
//                   │ FileTooSmall is silent      │ stall ⇒ fallback rows, never a reset
//
// `hashing` is everything LOCAL (the fingerprint, the file beside the film, the cache, the
// film's own tracks): the film waits for that and for nothing else. From `searching` on the
// network is involved and the film is already playing ([leaderCue] is that rule).
import 'dart:async';

import 'package:clock/clock.dart';

import 'hash.dart';
import 'models/models.dart';
import 'scoring.dart';
import 'sentences.dart';

const Duration kHashDeadline = Duration(seconds: 2);
const Duration kSearchDeadline = Duration(seconds: 8);
const Duration kDownloadDeadline = Duration(seconds: 15);
const Duration kSweepPeriod = Duration(milliseconds: 1000);
const Duration kFlash = Duration(milliseconds: 66);

/// 0..1 position of the conic sweep. Loops once per second while a phase is pending; frozen
/// at [frozenAt] when the phase stalled. Never jumps to 1, never resets to 0 on a stall.
double leaderSweep(DateTime phaseStart, DateTime now, {DateTime? frozenAt}) {
  final end = frozenAt ?? now;
  final ms = end.difference(phaseStart).inMilliseconds;
  if (ms <= 0) return 0;
  return (ms % kSweepPeriod.inMilliseconds) / kSweepPeriod.inMilliseconds;
}

class SearchRequest {
  final MovieHash? hash;
  final ParsedName? parsed;
  final String? query; // raw filename (low confidence) or the manual search text
  final List<String> languages;
  const SearchRequest({this.hash, this.parsed, this.query, required this.languages});
}

/// The search by the file's fingerprint. One place builds it, so a search made ahead of time
/// (the next episode's, while "Up next" counts) is the same request, and so the same cache
/// row, as the one the film makes when it opens.
SearchRequest hashSearchRequest(
  MovieHash hash, {
  ParsedName? parsed,
  required List<String> languages,
}) => SearchRequest(hash: hash, parsed: parsed, languages: languages);

/// The search by name: the parsed title when the name was read with confidence, the raw file
/// name otherwise (OpenSubtitles then reads it itself).
SearchRequest nameSearchRequest({
  ParsedName? parsed,
  required String displayName,
  required List<String> languages,
}) {
  final low = parsed == null || parsed.confidence == NameConfidence.low;
  return SearchRequest(
    parsed: low ? null : parsed,
    query: low ? (parsed?.raw ?? displayName) : null,
    languages: languages,
  );
}

class DownloadOutcome {
  final ExternalSubtitle attached;
  final int? remaining;
  final DateTime? resetUtc;
  const DownloadOutcome({required this.attached, this.remaining, this.resetUtc});
}

/// Everything the machine touches outside itself. Every port throws [ThreadingException]
/// (never a raw exception) so failures are typed before they reach state.
class ThreadingPorts {
  final Future<MovieHash> Function() hash;

  /// Rung 0: sidecar beside the file, then the hash_cache row, then (when preferred) an
  /// embedded track in a wanted language. Costs 0 requests.
  final Future<SubtitleTrackRef?> Function(MovieHash? hash) findExisting;
  final Future<List<SubtitleCandidate>> Function(SearchRequest request) search;
  final Future<List<SubtitleCandidate>> Function(SearchRequest request)? subdl;

  /// The ONLY call that spends a ticket.
  final Future<DownloadOutcome> Function(ScoredCandidate pick, MovieHash? hash) download;

  const ThreadingPorts({
    required this.hash,
    required this.findExisting,
    required this.search,
    required this.download,
    this.subdl,
  });
}

class ThreadingConfig {
  final List<String> languages;
  final bool preferHearingImpaired;
  final bool subdlEnabled;
  final Duration hashDeadline, searchDeadline, downloadDeadline;
  const ThreadingConfig({
    this.languages = const ['en'],
    this.preferHearingImpaired = false,
    this.subdlEnabled = false,
    this.hashDeadline = kHashDeadline,
    this.searchDeadline = kSearchDeadline,
    this.downloadDeadline = kDownloadDeadline,
  });
}

/// The fallback rows, in their fixed order; `signIn` is inserted first on 401/406.
List<FallbackAction> fallbacksFor(
  ThreadingFailure f, {
  required bool subdlEnabled,
  required bool filenameSearchDone,
  required LeaderPhase at,
}) {
  final next = <FallbackAction>[
    if (f == ThreadingFailure.unauthorized ||
        f == ThreadingFailure.quotaExhausted ||
        f == ThreadingFailure.noApiKey)
      FallbackAction.signIn,
    if (f == ThreadingFailure.timeout ||
        f == ThreadingFailure.rateLimited ||
        f == ThreadingFailure.offline ||
        (at == LeaderPhase.downloading && f == ThreadingFailure.linkExpired))
      FallbackAction.retry,
    if (!filenameSearchDone && at == LeaderPhase.searching) FallbackAction.filenameSearch,
    if (subdlEnabled) FallbackAction.subdl,
    FallbackAction.manualSearch,
    FallbackAction.skip,
  ];
  return next;
}

class ThreadingMachine {
  final ThreadingPorts ports;
  final ThreadingConfig config;
  final void Function(ThreadingState state) onChange;

  ThreadingState _state;
  int _generation = 0;
  bool _filenameSearchDone = false;
  String _displayName = '';
  double? _containerFps;
  Completer<void>? _done;

  ThreadingMachine({
    required this.ports,
    required this.onChange,
    this.config = const ThreadingConfig(),
    Quota quota = Quota.anonymous,
  }) : _state = ThreadingState(quota: quota);

  ThreadingState get state => _state;

  /// Completes when the machine reaches `done` (attached, skipped or cancelled).
  Future<void> get finished => (_done ??= Completer<void>()).future;

  void _emit(ThreadingState s) {
    _state = s;
    onChange(s);
    if (s.phase == LeaderPhase.done && !(_done?.isCompleted ?? false)) {
      (_done ??= Completer<void>()).complete();
    }
  }

  void _enter(LeaderPhase phase, {ThreadingState? from}) =>
      _emit((from ?? _state).copyWith(phase: phase, phaseStartedAt: clock.now(), clearEvent: true));

  void _stall(ThreadingFailure f, {int? retryAfterSeconds}) {
    if (_state.phase == LeaderPhase.done) return;
    _emit(
      _state.copyWith(
        event: Stalled(
          at: _state.phase,
          failure: f,
          next: fallbacksFor(
            f,
            subdlEnabled: config.subdlEnabled && ports.subdl != null,
            filenameSearchDone: _filenameSearchDone,
            at: _state.phase,
          ),
          sentence: f == ThreadingFailure.noResults && _state.candidates.isNotEmpty
              ? kPickASubtitle
              : sentenceFor(f, retryAfterSeconds: retryAfterSeconds),
          stalledAt: clock.now(),
        ),
      ),
    );
  }

  /// Feeds mpv's `container-fps` once the player knows it; re-ranks the list in place.
  void setContainerFps(double? fps) {
    _containerFps = fps;
    if (_state.candidates.isEmpty) return;
    _emit(_state.copyWith(candidates: _rank(_state.candidates.map((c) => c.candidate))));
  }

  void setQuota(Quota q) => _emit(_state.copyWith(quota: q));

  List<ScoredCandidate> _rank(Iterable<SubtitleCandidate> cs) => rankCandidates(
    cs,
    parsed: _state.parsed,
    containerFps: _containerFps,
    preferHI: config.preferHearingImpaired,
    languages: config.languages,
  );

  /// Every port error reaches state typed: a raw exception (a bad zip, malformed JSON, a disk
  /// error) is read as a timeout so the numeral stalls with a retry instead of hanging.
  Future<T> _guard<T>(Future<T> Function() f, Duration deadline) async {
    try {
      return await f().timeout(deadline);
    } on ThreadingException {
      rethrow;
    } on TimeoutException {
      throw const ThreadingException(ThreadingFailure.timeout);
    } on Object {
      throw const ThreadingException(ThreadingFailure.timeout);
    }
  }

  /// idle ─open(file)─► hashing. Libmpv opens the file concurrently with these phases.
  ///
  /// [searchOnline] false: the viewer has already chosen this film's subtitles (a track of
  /// the file, or none). What is on disk is still attached, but nobody is asked online, so no
  /// download can land later and replace that choice.
  Future<void> open({
    required String displayName,
    required int sizeBytes,
    ParsedName? parsed,
    double? containerFps,
    bool searchOnline = true,
  }) async {
    final gen = ++_generation;
    _filenameSearchDone = false;
    _displayName = displayName;
    _containerFps = containerFps;
    _done = Completer<void>();
    _enter(
      LeaderPhase.hashing,
      from: ThreadingState(quota: _state.quota, sizeBytes: sizeBytes, parsed: parsed),
    );

    // ── "3": read the print ──
    MovieHash? hash;
    try {
      hash = await ports.hash().timeout(config.hashDeadline);
    } on FileTooSmall {
      hash = null; // SILENT: "3" completes normally, "2" starts with a filename query
    } on HashUnavailable {
      hash = null; // the file vanished mid-read: skip to filename search, no stall
    } on Object {
      hash = null; // a slow disk (or any read error) is not worth a stall — the name still works
    }
    if (gen != _generation) return;
    if (hash != null) _emit(_state.copyWith(hash: hash));

    // ── rung 0: sidecar, then hash_cache — 0 requests, 0 tickets ──
    try {
      final existing = await ports.findExisting(hash);
      if (gen != _generation) return;
      if (existing != null) {
        // Found on this device: nothing was waited for, so there is nothing to flash about.
        // The film starts now.
        _enter(LeaderPhase.done, from: _state.copyWith(attached: existing));
        return;
      }
    } on Object {
      // A broken cache row is not a stall — carry on to the network.
      if (gen != _generation) return;
    }

    if (!searchOnline) {
      _enter(LeaderPhase.done, from: _state.copyWith(attached: const NoSubtitle()));
      return;
    }
    await _searchAndPick(gen, hash == null ? _nameRequest() : _hashRequest(hash));
  }

  SearchRequest _hashRequest(MovieHash hash) =>
      hashSearchRequest(hash, parsed: _state.parsed, languages: config.languages);

  SearchRequest _nameRequest() => nameSearchRequest(
    parsed: _state.parsed,
    displayName: _displayName,
    languages: config.languages,
  );

  Future<void> _searchAndPick(int gen, SearchRequest req, {bool subdl = false}) async {
    final byName = req.hash == null;
    if (byName && !subdl) _filenameSearchDone = true;
    _enter(LeaderPhase.searching);
    final port = subdl ? ports.subdl : ports.search;
    // By fingerprint and by name AT THE SAME TIME (searching is free and unlimited): when the
    // fingerprint finds nothing exact, the rows found by name are already there instead of
    // one more round trip away. Its own failure only means "no rows by name".
    final asked = port == null ? null : _guard(() => port(req), config.searchDeadline);
    final named = byName || asked == null
        ? null
        : _guard(
            () => ports.search(_nameRequest()),
            config.searchDeadline,
          ).then<List<SubtitleCandidate>?>((rows) => rows, onError: (Object _) => null);
    List<SubtitleCandidate> found;
    try {
      if (asked == null) throw const ThreadingException(ThreadingFailure.noResults);
      found = await asked;
    } on ThreadingException catch (e) {
      if (gen != _generation) return;
      _stall(e.failure, retryAfterSeconds: e.retryAfterSeconds);
      return;
    }
    if (gen != _generation) return;

    // Keep earlier rows (a Subdl or manual search appends to what was already listed).
    final merged = _mergeUnique(found, _state.candidates.map((s) => s.candidate));
    final ranked = _rank(merged);
    _emit(_state.copyWith(candidates: ranked));

    final hashHit = ranked.isNotEmpty && ranked.first.candidate.moviehashMatch;
    if (!byName && hashHit) {
      // The exact print, found by its fingerprint: the one case worth a ticket without a tap.
      final pick = autoPickOf(ranked);
      if (pick != null) {
        await _download(gen, pick);
        return;
      }
      // Only machine translations matched: nothing worth a ticket, the rungs stay on offer.
      _stall(ThreadingFailure.noResults);
      return;
    }
    if (named != null) {
      // No exact print: the rows found by name (asked for alongside) are listed with the
      // stall.
      _filenameSearchDone = true;
      final rows = await named;
      if (gen != _generation) return;
      if (rows != null) _emit(_state.copyWith(candidates: _rank(_mergeUnique(merged, rows))));
    }
    // Rows found by name are guesses: they are listed for the viewer to choose from. A ticket
    // is never spent, and a `.1.srt` never written, without a tap.
    _stall(ThreadingFailure.noResults);
  }

  /// [first] in order, then every row of [rest] not already listed (same provider and id).
  static List<SubtitleCandidate> _mergeUnique(
    Iterable<SubtitleCandidate> first,
    Iterable<SubtitleCandidate> rest,
  ) {
    final out = <SubtitleCandidate>[];
    final seen = <String>{};
    for (final c in [...first, ...rest]) {
      if (seen.add('${c.provider.name}|${c.id}')) out.add(c);
    }
    return out;
  }

  Future<void> _download(int gen, ScoredCandidate pick, {bool isRetry = false}) async {
    if (_state.quota.state == TicketState.exhausted) {
      // Refuse to spend a ticket we do not have: NO request is made. It is still a download
      // that stalled, and reported as one: a search that had already ended (`done`, where
      // the rows a viewer taps are still listed) cannot stall, so the tap said nothing, and
      // reporting `done` a second time made the film attach its old subtitle again.
      _enter(LeaderPhase.downloading, from: _state.copyWith(picked: pick));
      _stall(ThreadingFailure.quotaExhausted);
      return;
    }
    _enter(LeaderPhase.downloading, from: _state.copyWith(picked: pick));
    try {
      final out = await _guard(() => ports.download(pick, _state.hash), config.downloadDeadline);
      if (gen != _generation) return;
      var q = _state.quota;
      if (out.remaining != null) {
        q = q.copyWith(remaining: out.remaining, resetUtc: out.resetUtc);
      }
      _emit(_state.copyWith(quota: q));
      await _finish(gen, out.attached);
    } on ThreadingException catch (e) {
      if (gen != _generation) return;
      if (e.failure == ThreadingFailure.linkExpired && !isRetry) {
        // The ONE automatic retry in the whole machine: a fresh link for an expired one.
        _emit(_state.copyWith(event: Notice(sentenceFor(ThreadingFailure.linkExpired))));
        await _download(gen, pick, isRetry: true);
        return;
      }
      if (e.failure == ThreadingFailure.quotaExhausted) {
        _emit(_state.copyWith(quota: _state.quota.copyWith(remaining: 0)));
      }
      _stall(e.failure, retryAfterSeconds: e.retryAfterSeconds);
    }
  }

  Future<void> _finish(int gen, SubtitleTrackRef attached) async {
    _enter(LeaderPhase.flash, from: _state.copyWith(attached: attached));
    await Future<void>.delayed(kFlash);
    if (gen != _generation) return;
    _enter(LeaderPhase.done);
  }

  // ───────────────────────────── human actions ─────────────────────────────

  /// Tapping any row overrides the auto-pick and cancels an in-flight download.
  Future<void> pick(ScoredCandidate c) async {
    final gen = ++_generation;
    await _download(gen, c);
  }

  Future<void> filenameSearch() async {
    final gen = ++_generation;
    await _searchAndPick(gen, _nameRequest());
  }

  Future<void> manualSearch(String text) async {
    final q = text.trim();
    if (q.isEmpty) return;
    final gen = ++_generation;
    await _searchAndPick(gen, SearchRequest(query: q, languages: config.languages));
  }

  Future<void> subdlSearch() async {
    final gen = ++_generation;
    await _searchAndPick(gen, _nameRequest(), subdl: true);
  }

  /// Re-runs the stalled phase (after a 429 wait, a timeout, reconnecting, or signing in).
  Future<void> retry() async {
    final ev = _state.event;
    final gen = ++_generation;
    if (ev is Stalled && ev.at == LeaderPhase.downloading && _state.picked != null) {
      await _download(gen, _state.picked!);
      return;
    }
    final h = _state.hash;
    await _searchAndPick(gen, h == null ? _nameRequest() : _hashRequest(h));
  }

  /// "Skip subtitles" / predictive back / Esc: resolves to done — playback still starts.
  void skip() {
    ++_generation;
    _emit(
      _state.copyWith(
        phase: LeaderPhase.done,
        phaseStartedAt: clock.now(),
        attached: const NoSubtitle(),
        clearEvent: true,
      ),
    );
  }

  void dispose() => ++_generation;
}

// ───────────────────────────── the film and the leader ─────────────────────────────

/// What the open film does about one change of the machine's state (see [leaderCue]).
class LeaderCue {
  /// Start the film now.
  final bool begin;

  /// Attach this (null: leave the film's subtitles as they are). [NoSubtitle] with
  /// [explicit] false only settles the matter: a track mpv chose by itself stays on.
  final SubtitleTrackRef? attach;

  /// The leader ended in a decision: "no subtitles" then switches off what mpv selected.
  final bool explicit;

  /// The search stalled and the viewer has not been told: say its sentence (as the opening
  /// notice when [begin], on its own when the film is already playing).
  final Stalled? stall;

  /// A subtitle found by the film's own search arrived after the film had started: say so.
  final ExternalSubtitle? added;

  /// The film's own search has had its say (it ended, or stalled): what the machine reports
  /// from here on comes from the viewer's searches, which answer in the subtitle sheet, not
  /// in a notice.
  final bool heard;

  const LeaderCue({
    this.begin = false,
    this.attach,
    this.explicit = false,
    this.stall,
    this.added,
    this.heard = false,
  });

  static const nothing = LeaderCue();
}

/// THE rule for starting a film: it waits only for what is on this device. The moment the
/// machine turns to the network ([LeaderPhase.searching] and later) the film begins, with
/// whatever subtitle mpv picked from the file itself; what the search finds joins the playing
/// film when it arrives, and is announced once.
///
/// [started]: the film has been told to play. [attachedOnce]: a result of this search has
/// already been attached (or the viewer chose something else meanwhile). [unheard]: the
/// film's own, automatic search has not reported yet.
///
/// [choseByHand]: the viewer has chosen this film's subtitles themselves since it opened (a
/// track, off, a file of their own), at any moment, also before the film started. What the
/// search then finds is kept (the subtitle menu offers it) but never switched on over that
/// choice, and neither it nor a search that found nothing is announced: the viewer has what
/// they asked for. The film still starts, and the matter is still settled.
LeaderCue leaderCue(
  ThreadingState t, {
  required bool started,
  required bool attachedOnce,
  required bool unheard,
  bool choseByHand = false,
}) {
  if (t.phase == LeaderPhase.done) {
    if (choseByHand && !attachedOnce) {
      return LeaderCue(begin: !started, attach: const NoSubtitle(), heard: true);
    }
    final attach = attachedOnce ? null : t.attached;
    return LeaderCue(
      begin: !started,
      attach: attach,
      explicit: true,
      added: started && unheard && attach is ExternalSubtitle ? attach : null,
      heard: true,
    );
  }
  final ev = t.event;
  if (ev is Stalled) {
    // Nothing was found, but nothing was refused either: an embedded track mpv picked by
    // itself (a wanted language, or the file's own default) stays on.
    if (!started) {
      return LeaderCue(
        begin: true,
        attach: const NoSubtitle(),
        stall: choseByHand ? null : ev,
        heard: true,
      );
    }
    return unheard && !choseByHand ? LeaderCue(stall: ev, heard: true) : LeaderCue.nothing;
  }
  final online =
      t.phase == LeaderPhase.searching ||
      t.phase == LeaderPhase.downloading ||
      t.phase == LeaderPhase.flash;
  if (!started && online) return const LeaderCue(begin: true, attach: NoSubtitle());
  return LeaderCue.nothing;
}

/// Whether a film looks for subtitles online by itself when it opens. Not when the viewer
/// already chose for this film ([filmChoice]: a track of the file, or off), and not when
/// subtitles are off for its folder ([folderOff]) and the film has no choice of its own.
bool searchesByItself({required String? filmChoice, required bool folderOff}) =>
    filmChoice == null && !folderOff;

/// Whether to ask ahead for the NEXT video's subtitles while "Up next" counts down. Only
/// when this one got (or looked for) its own online: [searchedOnline] in this showing, or
/// wearing a subtitle that was downloaded earlier. A folder whose videos carry their own
/// subtitles, or have them in files beside them, never needed a request and must not start
/// making them: nothing is sent that opening the next video would not have sent anyway.
bool searchAheadWorthwhile(ThreadingState now, {required bool searchedOnline}) {
  if (searchedOnline) return true;
  final attached = now.attached;
  return attached is ExternalSubtitle && attached.provider != SubtitleProvider.sidecar;
}
