// The search by the file's fingerprint and the search by its name go out at the same time:
// when nothing matches exactly, the rows found by name are already there.
//
// A file of its own: threading_test.dart is mirrored by the TypeScript suite and must keep
// the same test names on both sides (scripts/check-parity.mjs).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:marquee/engine/filename.dart';
import 'package:marquee/engine/hash.dart';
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
const attachedSub = ExternalSubtitle(
  path: 'x.en.srt',
  language: 'en',
  provider: SubtitleProvider.openSubtitles,
  syncedByHash: true,
);
const half = Duration(milliseconds: 500);

class Harness {
  Future<MovieHash> Function() hashOf = () async => hash;
  Future<List<SubtitleCandidate>> Function(SearchRequest) byHash = (_) async =>
      fixture('search-hash-hit.json');
  Future<List<SubtitleCandidate>> Function(SearchRequest) byName = (_) async =>
      fixture('search-by-name.json');
  final searches = <SearchRequest>[];
  final downloads = <String>[];
  final states = <ThreadingState>[];
  late final ThreadingMachine m = ThreadingMachine(
    ports: ThreadingPorts(
      hash: () => hashOf(),
      findExisting: (_) async => null,
      search: (r) {
        searches.add(r);
        return r.hash != null ? byHash(r) : byName(r);
      },
      download: (p, h) async {
        downloads.add(p.candidate.id);
        return const DownloadOutcome(attached: attachedSub, remaining: 7);
      },
    ),
    quota: const Quota(signedIn: true, remaining: 8, total: 10),
    onChange: states.add,
  );

  void open(FakeAsync a) {
    unawaited(m.open(displayName: name, sizeBytes: 1524000000, parsed: parseName(name)));
    a.flushMicrotasks();
  }

  Stalled get stall => m.state.event! as Stalled;
}

Future<T> after<T>(Duration d, T Function() answer) => Future.delayed(d, answer);

void main() {
  group('fingerprint and name at the same time', () {
    test('asks both the moment the search starts', () {
      fakeAsync((a) {
        final h = Harness()
          ..byHash = ((_) => Completer<List<SubtitleCandidate>>().future)
          ..byName = (_) => Completer<List<SubtitleCandidate>>().future;
        h.open(a);
        expect(h.m.state.phase, LeaderPhase.searching);
        expect(h.searches.map((r) => r.hash), [hash, null]);
        expect(h.searches.last.parsed!.title, 'The Third Man');
      });
    });

    test('lists the rows found by name after one round trip, not two', () {
      fakeAsync((a) {
        final h = Harness()
          ..byHash = ((_) => after(half, () => const <SubtitleCandidate>[]))
          ..byName = (_) => after(half, () => fixture('search-by-name.json'));
        final t0 = clock.now();
        h.open(a);
        a.elapse(const Duration(milliseconds: 490));
        expect(h.m.state.stalled, isFalse);
        a.elapse(const Duration(milliseconds: 20));
        expect(h.m.state.stalled, isTrue);
        expect(h.stall.sentence, kPickASubtitle);
        expect(h.stall.stalledAt.difference(t0), half);
        expect(h.m.state.candidates, isNotEmpty);
        expect(h.searches, hasLength(2));
        expect(h.downloads, isEmpty);
        // The name has been searched: that rung is not offered again.
        expect(h.stall.next, isNot(contains(FallbackAction.filenameSearch)));
      });
    });

    test('downloads the exact match once and does not wait for the search by name', () {
      fakeAsync((a) {
        final h = Harness()..byName = (_) => Completer<List<SubtitleCandidate>>().future;
        h.open(a);
        a.elapse(const Duration(milliseconds: 100));
        expect(h.m.state.phase, LeaderPhase.done);
        expect(h.downloads, ['1234567']);
        expect(h.m.state.attached, attachedSub);
        // At most two searches and one download for one opening.
        expect(h.searches, hasLength(2));
      });
    });

    test('ignores a search by name that fails beside an exact match', () {
      fakeAsync((a) {
        final h = Harness()
          ..byName = (_) async => throw const ThreadingException(ThreadingFailure.rateLimited);
        h.open(a);
        a.elapse(const Duration(milliseconds: 100));
        expect(h.m.state.phase, LeaderPhase.done);
        expect(h.downloads, hasLength(1));
        expect(h.states.any((s) => s.event is Stalled), isFalse);
      });
    });

    test('ignores a search by name that answers after the exact match was attached', () {
      fakeAsync((a) {
        final h = Harness()..byName = (_) => after(half, () => fixture('search-by-name.json'));
        h.open(a);
        a.elapse(const Duration(milliseconds: 100));
        expect(h.m.state.phase, LeaderPhase.done);
        final rows = h.m.state.candidates.length;
        a.elapse(const Duration(seconds: 1));
        expect(h.m.state.phase, LeaderPhase.done);
        expect(h.m.state.candidates, hasLength(rows));
      });
    });

    test('waits for the rows by name when the fingerprint answers first with nothing exact', () {
      fakeAsync((a) {
        final h = Harness()
          ..byHash = ((_) async => const [])
          ..byName = (_) => after(half, () => fixture('search-by-name.json'));
        h.open(a);
        a.elapse(const Duration(milliseconds: 400));
        expect(h.m.state.stalled, isFalse);
        expect(h.m.state.phase, LeaderPhase.searching);
        a.elapse(const Duration(milliseconds: 200));
        expect(h.stall.sentence, kPickASubtitle);
        expect(h.m.state.candidates, isNotEmpty);
      });
    });

    test('stalls with "no subtitles" when the name search fails and nothing matched', () {
      fakeAsync((a) {
        final h = Harness()
          ..byHash = ((_) async => const [])
          ..byName = (_) async => throw const ThreadingException(ThreadingFailure.offline);
        h.open(a);
        a.elapse(const Duration(milliseconds: 50));
        expect(h.stall.failure, ThreadingFailure.noResults);
        expect(h.stall.sentence, 'No subtitles found for this video.');
        expect(h.m.state.candidates, isEmpty);
      });
    });

    test('stalls at once when the fingerprint search fails, with the name rung still on offer', () {
      fakeAsync((a) {
        final h = Harness()
          ..byHash = ((_) async => throw const ThreadingException(ThreadingFailure.offline))
          ..byName = (_) => after(half, () => fixture('search-by-name.json'));
        h.open(a);
        a.elapse(const Duration(milliseconds: 10));
        expect(h.stall.failure, ThreadingFailure.offline);
        expect(h.stall.next, contains(FallbackAction.filenameSearch));
        // Its late answer changes nothing: the stall stands as it was said.
        a.elapse(const Duration(seconds: 1));
        expect(h.stall.failure, ThreadingFailure.offline);
        expect(h.m.state.candidates, isEmpty);
      });
    });

    test('both time out together: eight seconds, not sixteen', () {
      fakeAsync((a) {
        final h = Harness()
          ..byHash = ((_) => Completer<List<SubtitleCandidate>>().future)
          ..byName = (_) => Completer<List<SubtitleCandidate>>().future;
        h.open(a);
        a.elapse(kSearchDeadline - const Duration(milliseconds: 10));
        expect(h.m.state.stalled, isFalse);
        a.elapse(const Duration(milliseconds: 20));
        expect(h.stall.failure, ThreadingFailure.timeout);
      });
      fakeAsync((a) {
        final h = Harness()
          ..byHash = ((_) async => const [])
          ..byName = (_) => Completer<List<SubtitleCandidate>>().future;
        h.open(a);
        a.elapse(kSearchDeadline + const Duration(milliseconds: 10));
        // The name search gave up at the same deadline: no rows, and no second wait.
        expect(h.stall.failure, ThreadingFailure.noResults);
      });
    });

    test('drops a late answer by name once the viewer has moved on', () {
      fakeAsync((a) {
        final h = Harness()
          ..byHash = ((_) async => const [])
          ..byName = (_) => after(half, () => fixture('search-by-name.json'));
        h.open(a);
        a.elapse(const Duration(milliseconds: 100));
        h.m.skip();
        a.elapse(const Duration(seconds: 1));
        expect(h.m.state.phase, LeaderPhase.done);
        expect(h.m.state.stalled, isFalse);
        expect(h.m.state.candidates, isEmpty);
      });
    });

    test('a file with no fingerprint makes the one search by name', () {
      fakeAsync((a) {
        final h = Harness()..hashOf = () async => throw const FileTooSmall(100);
        h.open(a);
        a.elapse(const Duration(milliseconds: 50));
        expect(h.searches.single.hash, isNull);
        expect(h.stall.sentence, kPickASubtitle);
      });
    });

    test('a retry asks both again', () {
      fakeAsync((a) {
        var offline = true;
        final h = Harness();
        h.byHash = (_) async {
          if (offline) throw const ThreadingException(ThreadingFailure.offline);
          return fixture('search-hash-hit.json');
        };
        h.open(a);
        a.elapse(const Duration(milliseconds: 10));
        expect(h.m.state.stalled, isTrue);
        offline = false;
        unawaited(h.m.retry());
        a.elapse(const Duration(milliseconds: 100));
        expect(h.searches.map((r) => r.hash), [hash, null, hash, null]);
        expect(h.m.state.phase, LeaderPhase.done);
        expect(h.downloads, hasLength(1));
      });
    });
  });
}
