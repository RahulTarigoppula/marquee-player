// Two rules about a viewer who decides for themselves.
//
// A subtitle chosen by hand (a track, off, a file of their own) is never replaced by what
// the film's own search finds afterwards, whenever the choice was made: also before the film
// has started, and also when the search is tried again without anyone asking (a key added
// in Settings). And a row tapped with no downloads left says so, as a download that
// stalled, instead of reporting "done" again and having the film re-attach what it had.
//
// `Film` stands in for the session, as in start_at_once_test.dart: it does with each
// [LeaderCue] what SessionNotifier._onThreading does. A file of its own: threading_test.dart
// is mirrored by the TypeScript suite and must keep the same test names on both sides.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:marquee/engine/filename.dart';
import 'package:marquee/engine/models/models.dart';
import 'package:marquee/engine/sentences.dart';
import 'package:marquee/engine/threading.dart';
import 'package:test/test.dart';

List<SubtitleCandidate> fixture(String name) {
  final j = jsonDecode(File('test/fixtures/os/$name').readAsStringSync()) as Map<String, Object?>;
  return (j['data']! as List)
      .cast<Map<String, Object?>>()
      .map(SubtitleCandidate.fromOpenSubtitles)
      .whereType<SubtitleCandidate>()
      .toList();
}

const name = 'The.Third.Man.1949.1080p.BluRay.x264-AMIABLE.mkv';
const hash = MovieHash('8e245d9679d31e12');
const downloaded = ExternalSubtitle(
  path: 'x.en.srt',
  language: 'en',
  provider: SubtitleProvider.openSubtitles,
  syncedByHash: true,
);
const beside = ExternalSubtitle(
  path: 'beside.en.srt',
  language: 'en',
  provider: SubtitleProvider.sidecar,
  syncedByHash: false,
);

class Film {
  Future<SubtitleTrackRef?> Function(MovieHash?) existing = (_) async => null;
  Future<List<SubtitleCandidate>> Function(SearchRequest) search = (r) async =>
      r.hash != null ? fixture('search-hash-hit.json') : fixture('search-by-name.json');

  bool started = false;
  bool attachedOnce = false;
  bool unheard = true;
  bool choseByHand = false;
  final downloads = <String>[];
  final attached = <({SubtitleTrackRef what, bool explicit})>[];
  final notices = <String>[];

  late final ThreadingMachine m = ThreadingMachine(
    ports: ThreadingPorts(
      hash: () async => hash,
      findExisting: (h) => existing(h),
      search: (r) => search(r),
      download: (p, h) async {
        downloads.add(p.candidate.id);
        return const DownloadOutcome(attached: downloaded, remaining: 7);
      },
    ),
    quota: const Quota(signedIn: true, remaining: 8, total: 10),
    onChange: _onThreading,
  );

  void _onThreading(ThreadingState t) {
    final cue = leaderCue(
      t,
      started: started,
      attachedOnce: attachedOnce,
      unheard: unheard,
      choseByHand: choseByHand,
    );
    if (cue.heard) unheard = false;
    if (cue.begin) started = true;
    if (t.phase == LeaderPhase.done) attachedOnce = true;
    final attach = cue.attach;
    if (attach != null) attached.add((what: attach, explicit: cue.explicit));
    final stall = cue.stall, added = cue.added;
    if (stall != null) notices.add(stall.sentence);
    if (added != null) notices.add(subtitlesAddedSentence(added.language));
  }

  /// SessionNotifier._subtitleChosenByHand: a track, off, or a file of the viewer's own.
  void chooseByHand() {
    choseByHand = true;
    unheard = false;
    if (started) attachedOnce = true;
  }

  /// SessionNotifier.pick: a row tapped is a new choice, so the attach is armed again.
  void pick(ScoredCandidate c) {
    attachedOnce = false;
    choseByHand = false;
    unheard = false;
    unawaited(m.pick(c));
  }

  void open(FakeAsync a) {
    unawaited(m.open(displayName: name, sizeBytes: 1524000000, parsed: parseName(name)));
    a.flushMicrotasks();
  }
}

Stalled _stall(ThreadingFailure f) => Stalled(
  at: LeaderPhase.searching,
  failure: f,
  next: const [FallbackAction.manualSearch],
  sentence: sentenceFor(f),
  stalledAt: DateTime.utc(2026, 12, 14),
);

void main() {
  group('a subtitle chosen by hand, as a rule', () {
    test('a finished search starts the film and settles the matter, and attaches nothing', () {
      final cue = leaderCue(
        const ThreadingState(phase: LeaderPhase.done, attached: beside),
        started: false,
        attachedOnce: false,
        unheard: false,
        choseByHand: true,
      );
      expect(cue.begin, isTrue);
      expect(cue.attach, isA<NoSubtitle>());
      expect(cue.explicit, isFalse, reason: 'the choice made by hand is not switched off either');
      expect(cue.added, isNull);
      expect(cue.heard, isTrue);
    });

    test('nothing is announced, found or not', () {
      const done = ThreadingState(phase: LeaderPhase.done, attached: downloaded);
      expect(
        leaderCue(done, started: true, attachedOnce: false, unheard: true, choseByHand: true).added,
        isNull,
      );
      final stalled = ThreadingState(
        phase: LeaderPhase.searching,
        event: _stall(ThreadingFailure.noResults),
      );
      final playing = leaderCue(
        stalled,
        started: true,
        attachedOnce: false,
        unheard: true,
        choseByHand: true,
      );
      expect(playing.stall, isNull);
      expect(playing.attach, isNull);
      final opening = leaderCue(
        stalled,
        started: false,
        attachedOnce: false,
        unheard: true,
        choseByHand: true,
      );
      expect(opening.begin, isTrue, reason: 'the film still starts');
      expect(opening.stall, isNull);
      expect(opening.attach, isA<NoSubtitle>());
      expect(opening.explicit, isFalse);
    });

    test('without a choice by hand the rule is what it was', () {
      const done = ThreadingState(phase: LeaderPhase.done, attached: beside);
      final cue = leaderCue(done, started: false, attachedOnce: false, unheard: true);
      expect(cue.attach, beside);
      expect(cue.explicit, isTrue);
      final stalled = ThreadingState(
        phase: LeaderPhase.searching,
        event: _stall(ThreadingFailure.noResults),
      );
      expect(
        leaderCue(stalled, started: true, attachedOnce: false, unheard: true).stall,
        isNotNull,
      );
    });
  });

  group('a subtitle chosen by hand, in a film', () {
    test('a file dropped while the film is still being looked up is not replaced', () {
      fakeAsync((a) {
        final found = Completer<SubtitleTrackRef?>();
        final film = Film()..existing = (_) => found.future;
        film.open(a);
        a.elapse(const Duration(milliseconds: 300));
        expect(film.started, isFalse);
        film.chooseByHand(); // SessionNotifier.loadSubtitleFile: no "started" needed
        found.complete(beside);
        a.flushMicrotasks();
        expect(film.started, isTrue);
        expect(film.m.state.phase, LeaderPhase.done);
        expect(film.m.state.attached, beside); // kept: the subtitle menu can offer it
        expect(film.attached.single.what, isA<NoSubtitle>());
        expect(film.attached.single.explicit, isFalse);
        expect(film.notices, isEmpty);
      });
    });

    test('nor by a download that lands after it, before or after the film started', () {
      fakeAsync((a) {
        final rows = Completer<List<SubtitleCandidate>>();
        final film = Film()..search = (r) => r.hash != null ? rows.future : Future.value(const []);
        film.open(a);
        expect(film.started, isTrue);
        film.chooseByHand();
        rows.complete(fixture('search-hash-hit.json'));
        a.elapse(const Duration(seconds: 1));
        expect(film.m.state.phase, LeaderPhase.done);
        expect(film.m.state.attached, downloaded);
        expect(film.attached.map((x) => x.what), everyElement(isA<NoSubtitle>()));
        expect(film.attached.every((x) => !x.explicit), isTrue);
        expect(film.notices, isEmpty);
      });
    });

    test('a retry nobody asked for keeps what it finds for the menu, quietly', () {
      fakeAsync((a) {
        var key = false;
        final film = Film();
        film.search = (r) async {
          if (!key) throw const ThreadingException(ThreadingFailure.noApiKey);
          return r.hash != null ? fixture('search-hash-hit.json') : fixture('search-by-name.json');
        };
        film.open(a);
        a.elapse(const Duration(milliseconds: 10));
        expect(film.started, isTrue);
        expect(film.notices, hasLength(1)); // the film's own search said why, once
        film.chooseByHand(); // subtitles switched off in the menu
        // A key is added in Settings: the session retries without re-arming the attach.
        key = true;
        unawaited(film.m.retry());
        a.elapse(const Duration(seconds: 1));
        expect(film.m.state.phase, LeaderPhase.done);
        expect(film.m.state.attached, downloaded);
        expect(film.attached.map((x) => x.what), everyElement(isA<NoSubtitle>()));
        expect(film.attached.every((x) => !x.explicit), isTrue);
        expect(film.notices, hasLength(1));
      });
    });

    test('a row tapped afterwards is a new choice, and is switched on', () {
      fakeAsync((a) {
        final film = Film()
          ..search = (r) async => r.hash != null ? const [] : fixture('search-by-name.json');
        film.open(a);
        a.elapse(const Duration(milliseconds: 10));
        film.chooseByHand();
        film.pick(film.m.state.candidates.first);
        a.elapse(const Duration(seconds: 1));
        expect(film.attached.last.what, downloaded);
        expect(film.attached.last.explicit, isTrue);
      });
    });
  });

  group('a row tapped with no downloads left', () {
    /// A film whose search ended with its subtitle on and more rows listed.
    Film finished(FakeAsync a) {
      final film = Film();
      film.open(a);
      a.elapse(const Duration(seconds: 1));
      expect(film.m.state.phase, LeaderPhase.done);
      expect(film.downloads, hasLength(1));
      expect(film.m.state.candidates.length, greaterThan(1));
      film.m.setQuota(const Quota(signedIn: true, remaining: 0, total: 10));
      expect(film.m.state.quota.state, TicketState.exhausted);
      return film;
    }

    test('stalls as a download, with the way to sign in, and asks nobody', () {
      fakeAsync((a) {
        final film = finished(a);
        final row = film.m.state.candidates[1];
        film.pick(row);
        a.elapse(const Duration(seconds: 1));
        expect(film.downloads, hasLength(1), reason: 'no request without a download to spend');
        final t = film.m.state;
        expect(t.phase, LeaderPhase.downloading);
        expect(t.picked, same(row));
        final ev = t.event;
        expect(ev, isA<Stalled>());
        ev as Stalled;
        expect(ev.at, LeaderPhase.downloading);
        expect(ev.failure, ThreadingFailure.quotaExhausted);
        expect(ev.sentence, sentenceFor(ThreadingFailure.quotaExhausted));
        expect(ev.next.first, FallbackAction.signIn);
      });
    });

    test('leaves the subtitle that is on alone', () {
      fakeAsync((a) {
        final film = finished(a);
        final before = film.attached.length;
        film.pick(film.m.state.candidates[1]);
        a.elapse(const Duration(seconds: 1));
        expect(film.attached, hasLength(before));
        expect(film.m.state.attached, downloaded);
      });
    });

    test('downloads that row once there are downloads again', () {
      fakeAsync((a) {
        final film = finished(a);
        final row = film.m.state.candidates[1];
        film.pick(row);
        a.elapse(const Duration(seconds: 1));
        film.m.setQuota(const Quota(signedIn: true, remaining: 20, total: 20));
        unawaited(film.m.retry());
        a.elapse(const Duration(seconds: 1));
        expect(film.downloads.last, row.candidate.id);
        expect(film.m.state.phase, LeaderPhase.done);
        expect(film.attached.last.what, downloaded);
        expect(film.attached.last.explicit, isTrue);
      });
    });
  });
}
