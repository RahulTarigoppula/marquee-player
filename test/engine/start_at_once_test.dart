// The film starts the moment everything on this device has been looked up; the network never
// holds it. What the search finds joins the playing film and is said once.
//
// `Film` below stands in for the session: it does with each [LeaderCue] exactly what
// SessionNotifier._onThreading does (start, attach, say), with fake ports and fake time.
//
// A file of its own: threading_test.dart is mirrored by the TypeScript suite and must keep
// the same test names on both sides (scripts/check-parity.mjs).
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
  Future<MovieHash> Function() hashOf = () async => hash;
  Future<SubtitleTrackRef?> Function(MovieHash?) existing = (_) async => null;
  Future<List<SubtitleCandidate>> Function(SearchRequest) search = (r) async =>
      r.hash != null ? fixture('search-hash-hit.json') : fixture('search-by-name.json');
  Future<DownloadOutcome> Function(ScoredCandidate, MovieHash?) download = (p, h) async =>
      const DownloadOutcome(attached: downloaded, remaining: 7);

  bool started = false;
  bool attachedOnce = false;
  bool unheard = true;
  int plays = 0;
  final searches = <SearchRequest>[];
  final phases = <LeaderPhase>[];
  final attached = <({SubtitleTrackRef what, bool explicit})>[];
  final notices = <String>[];

  /// Phases the film had not started in: what the full-screen countdown could have shown.
  final waitedThrough = <LeaderPhase>{};
  late final ThreadingMachine m = ThreadingMachine(
    ports: ThreadingPorts(
      hash: () => hashOf(),
      findExisting: (h) => existing(h),
      search: (r) {
        searches.add(r);
        return search(r);
      },
      download: (p, h) => download(p, h),
    ),
    quota: const Quota(signedIn: true, remaining: 8, total: 10),
    onChange: _onThreading,
  );

  void _onThreading(ThreadingState t) {
    final cue = leaderCue(t, started: started, attachedOnce: attachedOnce, unheard: unheard);
    if (cue.heard) unheard = false;
    if (cue.begin) {
      started = true;
      plays++;
    }
    if (!started) waitedThrough.add(t.phase);
    if (phases.isEmpty || phases.last != t.phase) phases.add(t.phase);
    if (t.phase == LeaderPhase.done) attachedOnce = true;
    final attach = cue.attach;
    if (attach != null) attached.add((what: attach, explicit: cue.explicit));
    final stall = cue.stall, added = cue.added;
    if (stall != null) notices.add(stall.sentence);
    if (added != null) notices.add(subtitlesAddedSentence(added.language));
  }

  void open(FakeAsync a, {String? choice, bool folderOff = false}) {
    final online = searchesByItself(filmChoice: choice, folderOff: folderOff);
    unheard = online;
    unawaited(
      m.open(
        displayName: name,
        sizeBytes: 1524000000,
        parsed: parseName(name),
        searchOnline: online,
      ),
    );
    a.flushMicrotasks();
  }
}

void main() {
  group('the film starts at once', () {
    test('starts in the same turn the lookup on this device ends, with the search still out', () {
      fakeAsync((a) {
        final film = Film()..search = (_) => Completer<List<SubtitleCandidate>>().future;
        film.open(a); // microtasks only: not one tick of the clock
        expect(film.started, isTrue);
        expect(film.plays, 1);
        expect(film.m.state.phase, LeaderPhase.searching);
        expect(film.m.state.stalled, isFalse);
        // Only the local phase was ever waited through.
        expect(film.waitedThrough, {LeaderPhase.hashing});
        // Whatever mpv picked from the file itself stays on: nothing was decided.
        expect(film.attached.single.what, isA<NoSubtitle>());
        expect(film.attached.single.explicit, isFalse);
        expect(film.notices, isEmpty);
      });
    });

    test('waits for the lookup on this device, and only for that', () {
      fakeAsync((a) {
        final found = Completer<SubtitleTrackRef?>();
        final film = Film()..existing = (_) => found.future;
        film.open(a);
        a.elapse(const Duration(milliseconds: 900));
        expect(film.started, isFalse);
        expect(film.m.state.phase, LeaderPhase.hashing);
        expect(film.searches, isEmpty);
        found.complete(null);
        a.flushMicrotasks();
        expect(film.started, isTrue);
      });
    });

    test('gives a fingerprint that will not come two seconds, then starts anyway', () {
      fakeAsync((a) {
        final film = Film()
          ..hashOf = (() => Completer<MovieHash>().future)
          ..search = (_) => Completer<List<SubtitleCandidate>>().future;
        film.open(a);
        a.elapse(const Duration(milliseconds: 1990));
        expect(film.started, isFalse);
        a.elapse(const Duration(milliseconds: 20));
        expect(film.started, isTrue);
        expect(film.searches.single.hash, isNull);
      });
    });

    test('starts with the subtitle found on this device already on, and no flash', () {
      fakeAsync((a) {
        final film = Film()..existing = (_) async => beside;
        film.open(a);
        expect(film.started, isTrue);
        expect(film.phases, [LeaderPhase.hashing, LeaderPhase.done]);
        expect(film.attached.single.what, beside);
        expect(film.attached.single.explicit, isTrue);
        expect(film.searches, isEmpty);
        expect(film.notices, isEmpty);
        a.elapse(const Duration(seconds: 1));
        expect(film.plays, 1);
        expect(film.notices, isEmpty);
      });
    });
  });

  group('what the search finds joins the playing film', () {
    test('attaches a download that lands three seconds in, and says so once', () {
      fakeAsync((a) {
        final film = Film()
          ..download = (p, h) => Future.delayed(
            const Duration(seconds: 3),
            () => const DownloadOutcome(attached: downloaded, remaining: 7),
          );
        film.open(a);
        expect(film.started, isTrue);
        expect(film.m.state.phase, LeaderPhase.downloading);
        a.elapse(const Duration(milliseconds: 2900));
        expect(film.notices, isEmpty);
        expect(film.attached, hasLength(1)); // only the "nothing decided" of the start
        a.elapse(const Duration(milliseconds: 200));
        expect(film.m.state.phase, LeaderPhase.done);
        expect(film.attached.last.what, downloaded);
        expect(film.attached.last.explicit, isTrue);
        expect(film.notices, ['English subtitles added.']);
        expect(film.plays, 1); // started once, never a second play()
        expect(film.unheard, isFalse);
      });
    });

    test('says why once when the search stalls after the start', () {
      fakeAsync((a) {
        final film = Film()
          ..search = (_) => Future.delayed(
            const Duration(milliseconds: 400),
            () => throw const ThreadingException(ThreadingFailure.offline),
          );
        film.open(a);
        expect(film.started, isTrue);
        expect(film.notices, isEmpty);
        a.elapse(const Duration(milliseconds: 500));
        expect(film.notices, ["You're offline, so the video plays without new subtitles."]);
        // The same stall reported again (a quota update re-sends the state) is not said twice.
        film.m.setQuota(const Quota(signedIn: true, remaining: 20, total: 20));
        film.m.setContainerFps(25);
        expect(film.notices, hasLength(1));
        expect(film.plays, 1);
      });
    });

    test('says "pick the subtitles that fit" once when nothing matches the file exactly', () {
      fakeAsync((a) {
        final film = Film()
          ..search = (r) async => r.hash != null ? const [] : fixture('search-by-name.json');
        film.open(a);
        a.elapse(const Duration(milliseconds: 10));
        expect(film.started, isTrue);
        expect(film.notices, [kPickASubtitle]);
        expect(film.m.state.candidates, isNotEmpty);
      });
    });

    test('starts with the stall as its opening notice when the search fails in the same turn', () {
      // A machine driven straight into a stall before the film began (the cue's own rule).
      final stalled = ThreadingState(
        phase: LeaderPhase.searching,
        event: Stalled(
          at: LeaderPhase.searching,
          failure: ThreadingFailure.noApiKey,
          next: const [FallbackAction.signIn],
          sentence: sentenceFor(ThreadingFailure.noApiKey),
          stalledAt: DateTime.utc(2026, 12, 7),
        ),
      );
      final cue = leaderCue(stalled, started: false, attachedOnce: false, unheard: true);
      expect(cue.begin, isTrue);
      expect(cue.stall, isNotNull);
      expect(cue.attach, isA<NoSubtitle>());
      expect(cue.explicit, isFalse);
      expect(cue.heard, isTrue);
    });

    test("a search made by hand answers in the subtitle sheet, not in a notice", () {
      fakeAsync((a) {
        final film = Film()
          ..search = (r) async => r.hash != null ? const [] : fixture('search-by-name.json');
        film.open(a);
        a.elapse(const Duration(milliseconds: 10));
        expect(film.notices, hasLength(1)); // the film's own search has had its say
        // SessionNotifier.pick: a pick is a new choice, so the attach is armed again.
        film.attachedOnce = false;
        unawaited(film.m.pick(film.m.state.candidates.first));
        a.elapse(const Duration(milliseconds: 200));
        expect(film.m.state.phase, LeaderPhase.done);
        expect(film.attached.last.what, downloaded);
        expect(film.notices, hasLength(1));
      });
    });

    test('does not switch a late download on over a subtitle the viewer chose meanwhile', () {
      fakeAsync((a) {
        final film = Film()
          ..download = (p, h) => Future.delayed(
            const Duration(seconds: 3),
            () => const DownloadOutcome(attached: downloaded, remaining: 7),
          );
        film.open(a);
        a.elapse(const Duration(seconds: 1));
        film.attachedOnce = true; // SessionNotifier.selectSubtitle / subtitlesOff while playing
        a.elapse(const Duration(seconds: 3));
        expect(film.m.state.phase, LeaderPhase.done);
        expect(film.m.state.attached, downloaded); // kept: the subtitle menu can offer it
        expect(film.attached.map((x) => x.what), everyElement(isA<NoSubtitle>()));
        expect(film.notices, isEmpty);
      });
    });

    test('"play without subtitles" behind a playing film switches them off, quietly', () {
      fakeAsync((a) {
        final film = Film()..search = (_) => Completer<List<SubtitleCandidate>>().future;
        film.open(a);
        film.m.skip();
        expect(film.attached.last.what, isA<NoSubtitle>());
        expect(film.attached.last.explicit, isTrue);
        expect(film.notices, isEmpty);
        expect(film.plays, 1);
      });
    });
  });

  group('a film whose subtitles were already chosen', () {
    test('makes no search at all when the viewer picked a track of the file', () {
      fakeAsync((a) {
        final film = Film();
        film.open(a, choice: '3');
        a.elapse(const Duration(seconds: 20));
        expect(film.searches, isEmpty);
        expect(film.started, isTrue);
        expect(film.phases, [LeaderPhase.hashing, LeaderPhase.done]);
        expect(film.m.state.attached, isA<NoSubtitle>());
        expect(film.notices, isEmpty);
      });
    });

    test('makes no search when subtitles are off for the film or for its folder', () {
      fakeAsync((a) {
        final film = Film();
        film.open(a, choice: 'off');
        a.elapse(const Duration(seconds: 20));
        expect(film.searches, isEmpty);
        expect(film.started, isTrue);
      });
      fakeAsync((a) {
        final film = Film();
        film.open(a, folderOff: true);
        a.elapse(const Duration(seconds: 20));
        expect(film.searches, isEmpty);
        expect(film.started, isTrue);
      });
    });

    test('still attaches what is on this device', () {
      fakeAsync((a) {
        final film = Film()..existing = (_) async => beside;
        film.open(a, choice: '3');
        expect(film.m.state.attached, beside);
        expect(film.searches, isEmpty);
      });
    });

    test('searches by itself only when nothing was chosen', () {
      expect(searchesByItself(filmChoice: null, folderOff: false), isTrue);
      expect(searchesByItself(filmChoice: '3', folderOff: false), isFalse);
      expect(searchesByItself(filmChoice: 'off', folderOff: false), isFalse);
      expect(searchesByItself(filmChoice: null, folderOff: true), isFalse);
      expect(searchesByItself(filmChoice: '2', folderOff: true), isFalse);
    });
  });

  group('the rule, phase by phase', () {
    LeaderCue cueAt(LeaderPhase phase, {bool started = false}) => leaderCue(
      ThreadingState(phase: phase),
      started: started,
      attachedOnce: false,
      unheard: true,
    );

    test('holds the film while the device is still being looked at', () {
      for (final phase in [LeaderPhase.idle, LeaderPhase.hashing]) {
        final cue = cueAt(phase);
        expect(cue.begin, isFalse, reason: '$phase');
        expect(cue.attach, isNull, reason: '$phase');
        expect(cue.heard, isFalse, reason: '$phase');
      }
    });

    test('starts the film in every phase that involves the network', () {
      for (final phase in [LeaderPhase.searching, LeaderPhase.downloading, LeaderPhase.flash]) {
        final cue = cueAt(phase);
        expect(cue.begin, isTrue, reason: '$phase');
        expect(cue.attach, isA<NoSubtitle>(), reason: '$phase');
        expect(cue.explicit, isFalse, reason: '$phase');
        expect(cue.stall, isNull, reason: '$phase');
        expect(cue.added, isNull, reason: '$phase');
      }
    });

    test('does nothing more to a film that is already playing', () {
      for (final phase in [LeaderPhase.searching, LeaderPhase.downloading, LeaderPhase.flash]) {
        final cue = cueAt(phase, started: true);
        expect(cue.begin, isFalse, reason: '$phase');
        expect(cue.attach, isNull, reason: '$phase');
      }
    });

    test('starts on done and attaches what was decided', () {
      final cue = leaderCue(
        const ThreadingState(phase: LeaderPhase.done, attached: beside),
        started: false,
        attachedOnce: false,
        unheard: true,
      );
      expect(cue.begin, isTrue);
      expect(cue.attach, beside);
      expect(cue.explicit, isTrue);
      expect(cue.added, isNull); // it was there from the first frame: nothing to announce
      expect(cue.heard, isTrue);
    });

    test('announces only an external subtitle, only after the start, only for its own search', () {
      const done = ThreadingState(phase: LeaderPhase.done, attached: downloaded);
      expect(leaderCue(done, started: true, attachedOnce: false, unheard: true).added, downloaded);
      expect(leaderCue(done, started: true, attachedOnce: false, unheard: false).added, isNull);
      expect(leaderCue(done, started: true, attachedOnce: true, unheard: true).added, isNull);
      expect(
        leaderCue(
          const ThreadingState(phase: LeaderPhase.done),
          started: true,
          attachedOnce: false,
          unheard: true,
        ).added,
        isNull,
      );
    });
  });

  group('asking ahead for the next video', () {
    test('is worth it when this one searched online, or wears a downloaded subtitle', () {
      expect(searchAheadWorthwhile(const ThreadingState(), searchedOnline: true), isTrue);
      expect(
        searchAheadWorthwhile(
          const ThreadingState(phase: LeaderPhase.done, attached: downloaded),
          searchedOnline: false,
        ),
        isTrue,
      );
    });

    test('never starts requests in a folder that did not need any', () {
      expect(searchAheadWorthwhile(const ThreadingState(), searchedOnline: false), isFalse);
      expect(
        searchAheadWorthwhile(
          const ThreadingState(phase: LeaderPhase.done, attached: beside),
          searchedOnline: false,
        ),
        isFalse,
      );
      expect(
        searchAheadWorthwhile(
          const ThreadingState(
            phase: LeaderPhase.done,
            attached: EmbeddedSubtitle(mpvTrackId: '2', language: 'en'),
          ),
          searchedOnline: false,
        ),
        isFalse,
      );
    });
  });

  group('one place builds each search', () {
    test('by fingerprint', () {
      final parsed = parseName(name);
      final r = hashSearchRequest(hash, parsed: parsed, languages: const ['en', 'hi']);
      expect(r.hash, hash);
      expect(r.parsed, same(parsed));
      expect(r.query, isNull);
      expect(r.languages, ['en', 'hi']);
    });

    test('by name: the parsed title, or the raw name when it could not be read', () {
      final parsed = parseName(name);
      final sure = nameSearchRequest(parsed: parsed, displayName: name, languages: const ['en']);
      expect(sure.hash, isNull);
      expect(sure.parsed, same(parsed));
      expect(sure.query, isNull);

      final unsure = nameSearchRequest(
        parsed: parseName('movie.mkv'),
        displayName: 'movie.mkv',
        languages: const ['en'],
      );
      expect(unsure.parsed, isNull);
      expect(unsure.query, 'movie.mkv');

      final unparsed = nameSearchRequest(displayName: 'clip.mkv', languages: const ['en']);
      expect(unparsed.query, 'clip.mkv');
    });
  });
}
