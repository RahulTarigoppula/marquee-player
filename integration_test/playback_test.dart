// Real playback, end to end: libmpv decodes ffmpeg-made films in the real Windows app.
// The dev machine cannot build Flutter, so CI (.github/workflows/playback.yml) is where this
// runs:
//
//   bash scripts/make-playback-fixtures.sh            # needs ffmpeg; writes build/playback-fixtures
//   flutter test integration_test -d windows
//
// The fixture folder comes from --dart-define=FIXTURES=<dir>, then MARQUEE_FIXTURES, then
// build/playback-fixtures. Without it every test SKIPS (MARQUEE_REQUIRE_FIXTURES=1, set in CI,
// turns that into a failure so a broken fixture step can never look green).
//
// Everything waits in REAL time (libmpv runs on its own threads; fake async would never see it
// move), with generous timeouts: a hosted runner has no GPU and no sound card.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:marquee/app.dart';
import 'package:marquee/db/database.dart';
import 'package:marquee/engine/models/models.dart';
import 'package:marquee/engine/picture.dart';
import 'package:marquee/engine/picture_quality.dart';
import 'package:marquee/platform/marks.dart';
import 'package:marquee/player/engine.dart';
import 'package:marquee/state/notice.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/state/thumbnails.dart';
import 'package:marquee/ui/auditorium/auditorium_screen.dart';
import 'package:marquee/ui/lobby/lobby_screen.dart';
import 'package:media_kit/media_kit.dart' show NativePlayer;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

const _definedFixtures = String.fromEnvironment('FIXTURES');
const _film = 'marquee-test.mkv';
const _wait = Duration(seconds: 20);
const _perTest = Timeout(Duration(minutes: 4));

/// The folder that holds [_film], or null.
String? _findFixtures() {
  final env = Platform.environment['MARQUEE_FIXTURES'] ?? '';
  final candidates = <String>[
    if (_definedFixtures.isNotEmpty) _definedFixtures,
    if (env.isNotEmpty) env,
    p.join(Directory.current.path, 'build', 'playback-fixtures'),
  ];
  // The test exe sits in <repo>/build/windows/x64/runner/Debug: walk up to the repo.
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    candidates.add(p.join(dir.path, 'build', 'playback-fixtures'));
    dir = dir.parent;
  }
  for (final c in candidates) {
    final abs = p.normalize(p.absolute(c));
    if (File(p.join(abs, _film)).existsSync()) return abs;
  }
  return null;
}

/// mpv logs, frames and screenshots land here; CI uploads the folder.
final Directory _out = () {
  final env = Platform.environment['MARQUEE_TEST_OUT'] ?? '';
  final dir = Directory(
    env.isNotEmpty
        ? p.normalize(p.absolute(env))
        : p.join(Directory.systemTemp.path, 'marquee-playback-out'),
  );
  dir.createSync(recursive: true);
  return dir;
}();

void _say(String line) => debugPrint('[playback] $line');

/// Something worth a human's eye that is not this test's to fail on. The workflow lifts
/// every NOTE line into the run summary.
void _note(String line) => _say('NOTE: $line');

String _tell(PlayerEngine e) {
  if (e.isDisposed) return '(engine disposed)';
  final s = e.snapshot;
  final st = e.player.state;
  final audio = s.audioTracks.map((t) => '${t.id}:${t.language ?? '?'}').join(',');
  final subs = s.subtitleTracks.map((t) => '${t.id}:${t.language ?? '?'}').join(',');
  return 'position=${s.position} duration=${s.duration} playing=${s.playing} '
      'buffering=${st.buffering} completed=${st.completed} rate=${st.rate} '
      'picture=${s.width}x${s.height} aid=${s.audioId} sid=${s.subtitleId} '
      'audio=[$audio] subtitles=[$subs]';
}

/// Polls [ok] every 100 ms of real time (pumping a frame each turn) until it holds.
Future<void> _until(
  WidgetTester tester,
  String what,
  bool Function() ok, {
  Duration timeout = _wait,
  String Function()? state,
}) async {
  final sw = Stopwatch()..start();
  while (!ok()) {
    if (sw.elapsed > timeout) {
      fail('Timed out after ${timeout.inSeconds} s waiting for $what.\n${state?.call() ?? ''}');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Everything mpv says, verbosely, into `mpv-NAME.log` under [_out]. Never fails a test.
Future<void> _mpvLog(PlayerEngine e, String name) async {
  try {
    final native = e.player.platform;
    if (native is NativePlayer) {
      await native.setProperty('log-file', p.join(_out.path, 'mpv-$name.log'));
    }
  } on Object catch (err) {
    _say('no mpv log for $name: $err');
  }
}

/// A hosted runner has no sound card, and mpv DESELECTS the audio track when no device
/// opens, so `aid` would read "no" and audio switching could not be checked. The null
/// output keeps the track selected and the clock running. MARQUEE_TEST_AUDIO=1 plays aloud.
Future<void> _silentAudio(PlayerEngine e) async {
  if (Platform.environment['MARQUEE_TEST_AUDIO'] == '1') return;
  try {
    final native = e.player.platform;
    if (native is NativePlayer) await native.setProperty('ao', 'null');
  } on Object catch (err) {
    _say('could not select the null audio output: $err');
  }
}

/// One engine on one film, with a real `Video` on screen: [body] runs once libmpv has
/// loaded [path] (paused at 0), and `dispose()` must complete afterwards.
Future<void> _withEngine(
  WidgetTester tester,
  String name,
  String path,
  Future<void> Function(PlayerEngine e) body,
) async {
  final engine = PlayerEngine(hwdec: 'no'); // no GPU on the runner: software decode and render
  final errors = <String>[];
  final logs = engine.player.stream.log.listen((l) => errors.add(l.toString()));
  var passed = false;
  try {
    await _mpvLog(engine, name);
    await _silentAudio(engine);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: ColoredBox(
          color: const Color(0xFF000000),
          child: Video(
            controller: engine.controller,
            controls: NoVideoControls,
            wakelock: false,
            pauseUponEnteringBackgroundMode: false,
          ),
        ),
      ),
    );
    await engine.configure(const Settings());
    await engine.open(path);
    final loaded = await engine.whenLoaded(timeout: const Duration(seconds: 30));
    expect(
      loaded,
      isTrue,
      reason: 'libmpv did not load $path within 30 s.\n${_tell(engine)}\nmpv said: $errors',
    );
    _say('$name loaded: ${_tell(engine)}');
    await body(engine);
    passed = true;
  } finally {
    if (!passed) _say('$name FAILED at: ${_tell(engine)}\nmpv said: $errors');
    await logs.cancel();
    await tester.pumpWidget(const SizedBox.shrink());
    final disposed = await engine
        .dispose()
        .then((_) => true)
        .timeout(_wait, onTimeout: () => false);
    // Only when the body passed: a hung dispose must not hide the first failure.
    if (passed) expect(disposed, isTrue, reason: 'dispose() did not complete within 20 s');
  }
}

/// Plays from the start and proves the position moves, twice.
Future<void> _expectPlays(WidgetTester tester, PlayerEngine e) async {
  await e.play();
  await _until(
    tester,
    'playback to start',
    () => e.snapshot.position > const Duration(milliseconds: 300),
    state: () => _tell(e),
  );
  final then = e.snapshot.position;
  await _until(
    tester,
    'the position to keep advancing',
    () => e.snapshot.position > then + const Duration(milliseconds: 700),
    state: () => _tell(e),
  );
  expect(e.snapshot.playing, isTrue, reason: _tell(e));
}

bool _near(Duration a, Duration b, Duration within) => (a - b).abs() <= within;

/// [_until] for a question that has to be put to mpv (a property read is asynchronous).
Future<void> _untilAsked(
  WidgetTester tester,
  String what,
  Future<bool> Function() ok, {
  Duration timeout = _wait,
  FutureOr<String> Function()? state,
}) async {
  final sw = Stopwatch()..start();
  while (!await ok()) {
    if (sw.elapsed > timeout) {
      fail(
        'Timed out after ${timeout.inSeconds} s waiting for $what.\n${await state?.call() ?? ''}',
      );
    }
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// mpv's own `time-pos`, asked now: the frame on screen, never the place the engine shows
/// while a seek is on its way.
Future<Duration?> _timePos(PlayerEngine e) async {
  final s = double.tryParse(await e.property('time-pos') ?? '');
  return s == null ? null : Duration(microseconds: (s * 1e6).round());
}

/// Waits until mpv is at [target] (within [within]) with no seek still running.
Future<void> _landsAt(
  WidgetTester tester,
  PlayerEngine e,
  Duration target, {
  Duration within = const Duration(milliseconds: 150),
}) => _untilAsked(
  tester,
  'mpv to land within ${within.inMilliseconds} ms of $target',
  () async {
    final at = await _timePos(e);
    return at != null && _near(at, target, within) && await e.property('seeking') != 'yes';
  },
  state: () async =>
      'time-pos=${await _timePos(e)} seeking=${await e.property('seeking')} '
      '${_tell(e)}',
);

bool _sameValue(String? a, String b) {
  if (a == b) return true;
  final x = double.tryParse(a ?? ''), y = double.tryParse(b);
  return x != null && y != null && (x - y).abs() < 1e-6;
}

/// Expects mpv to hold every option in [options]. An option this libmpv refuses when it is
/// set directly is a NOTE, not a failure: the engine skips those by design, and which ones a
/// build knows is not this test's to decide.
Future<void> _expectOptions(PlayerEngine e, String what, Map<String, String> options) async {
  final native = e.player.platform as NativePlayer;
  for (final MapEntry(key: name, :value) in options.entries) {
    final got = await e.property(name);
    if (_sameValue(got, value)) continue;
    await native.setProperty(name, value);
    if (!_sameValue(await e.property(name), value)) {
      _note('this libmpv does not take $name=$value (it reads "$got"): skipped.');
      continue;
    }
    fail('$what: mpv takes $name=$value, but the engine left it at "$got".');
  }
}

/// Milliseconds from the first [from] at or after index [since] to the first [to] after it.
int? _spanSince(int since, Mark from, Mark to) {
  final marks = marksSoFar.skip(since).toList();
  final start = marks.indexWhere((m) => m.mark == from);
  if (start < 0) return null;
  for (final m in marks.skip(start + 1)) {
    if (m.mark == to) return m.ms - marks[start].ms;
  }
  return null;
}

/// Refuses every HTTP request made through dart:io (package:http included) and remembers it.
class _NoNetwork extends HttpOverrides {
  final attempts = <String>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) => _BlockedClient(attempts);
}

class _BlockedClient implements HttpClient {
  _BlockedClient(this._attempts);
  final List<String> _attempts;

  static const _requests = {
    #open, #openUrl, #get, #getUrl, #post, #postUrl, #put, #putUrl, //
    #delete, #deleteUrl, #head, #headUrl, #patch, #patchUrl,
  };

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (!_requests.contains(invocation.memberName)) return null; // close(), timeouts, …
    _attempts.add(invocation.positionalArguments.join(' '));
    return Future<HttpClientRequest>.error(
      const SocketException('The network is switched off in this test'),
    );
  }
}

const _shot = ValueKey('playback-shot');

/// The app as drawn right now, to [_out]/[name]. Best effort: a missing picture is not a
/// failed test.
Future<void> _saveShot(WidgetTester tester, String name) async {
  try {
    await tester.pump();
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_shot));
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) return;
    await File(p.join(_out.path, name)).writeAsBytes(bytes.buffer.asUint8List(), flush: true);
    _say('saved $name');
  } on Object catch (err) {
    _say('no screenshot $name: $err');
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The app must draw on its own between our polls, exactly as it does for a user.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  final fixtures = _findFixtures();
  if (fixtures == null) {
    const why =
        'No playback fixtures found (looked for $_film via --dart-define=FIXTURES, '
        'MARQUEE_FIXTURES and build/playback-fixtures). '
        'Run: bash scripts/make-playback-fixtures.sh';
    if (Platform.environment['MARQUEE_REQUIRE_FIXTURES'] == '1') {
      test('playback fixtures exist', () => fail(why));
    } else {
      test('playback (skipped: no fixtures)', () {}, skip: why);
    }
    return;
  }

  final mkv = p.join(fixtures, _film);
  final mp4 = p.join(fixtures, 'marquee-test.mp4');
  final hevc = p.join(fixtures, 'marquee-test-hevc.mkv');
  final sidecar = p.join(fixtures, 'marquee-test.en.srt');
  final long = p.join(fixtures, 'marquee-long.mkv');
  final longSidecar = p.join(fixtures, 'marquee-long.en.srt');
  _say('fixtures: $fixtures');
  _say('output:   ${_out.path}');

  group('engine', () {
    testWidgets('opens the MKV: length, picture, tracks, chapters', (tester) async {
      await _withEngine(tester, 'open-mkv', mkv, (e) async {
        expect(
          _near(
            e.snapshot.duration,
            const Duration(seconds: 12),
            const Duration(milliseconds: 600),
          ),
          isTrue,
          reason: 'the film is 12 s long. ${_tell(e)}',
        );
        await _until(
          tester,
          'both audio tracks and the embedded subtitle to be listed',
          () => e.snapshot.audioTracks.length >= 2 && e.snapshot.subtitleTracks.isNotEmpty,
          state: () => _tell(e),
        );
        final audio = e.snapshot.audioTracks.map((t) => (t.language ?? '').toLowerCase()).toList();
        expect(audio.any((l) => l.startsWith('en')), isTrue, reason: 'audio languages: $audio');
        expect(audio.any((l) => l.startsWith('hi')), isTrue, reason: 'audio languages: $audio');
        // The embedded track is the one titled "English" (the fixture script names it).
        final subs = e.snapshot.subtitleTracks;
        final embedded = subs.where((t) => t.title == 'English').toList();
        expect(embedded, hasLength(1), reason: 'no embedded subtitle listed. ${_tell(e)}');
        expect((embedded.single.language ?? '').toLowerCase(), startsWith('en'));
        if (subs.length > 1) {
          // mpv's own sub-auto found marquee-test.en.srt beside the film.
          _note(
            'libmpv loaded the sidecar by itself (${subs.length} subtitle tracks before any '
            'attach): a film with a sidecar will list that file twice once the app attaches it.',
          );
        }

        await _until(
          tester,
          'the picture size',
          () => e.snapshot.width > 0 && e.snapshot.height > 0,
          state: () => _tell(e),
        );
        expect((e.snapshot.width, e.snapshot.height), (640, 360), reason: _tell(e));

        final chapters = await e.chapters();
        final titles = chapters.map((c) => c.title).toList();
        expect(chapters, hasLength(3), reason: 'chapter titles: $titles');
        expect(titles.first, 'Intro');
        expect(chapters[1].startSeconds, closeTo(4, 0.1));
        expect(chapters[2].startSeconds, closeTo(8, 0.1));
      });
    }, timeout: _perTest);

    testWidgets('plays, seeks, changes speed and volume, reaches the end', (tester) async {
      await _withEngine(tester, 'transport', mkv, (e) async {
        expect(e.snapshot.playing, isFalse, reason: 'open() must leave the film paused');
        await _expectPlays(tester, e);

        await e.pause();
        await _until(tester, 'pause', () => !e.snapshot.playing, state: () => _tell(e));
        await e.seekTo(const Duration(seconds: 6));
        await _until(
          tester,
          'the absolute seek to land within a second of 0:06',
          () => _near(e.snapshot.position, const Duration(seconds: 6), const Duration(seconds: 1)),
          state: () => _tell(e),
        );
        await e.seekBy(const Duration(seconds: 3));
        await _until(
          tester,
          'the relative seek to land within a second of 0:09',
          () => _near(e.snapshot.position, const Duration(seconds: 9), const Duration(seconds: 1)),
          state: () => _tell(e),
        );

        await e.setVolume(50);
        await _until(
          tester,
          'the volume to read 50',
          () => e.player.state.volume == 50,
          state: () => _tell(e),
        );
        await e.setRate(2);
        await _until(
          tester,
          'the speed to read 2x',
          () => e.player.state.rate == 2,
          state: () => _tell(e),
        );

        // Three seconds of film at 2x: the end comes quickly, and the app needs to hear it
        // (Up next, "watched", the sleep timer). Last: media_kit clears the track list at EOF.
        await e.play();
        await _until(
          tester,
          'the end of the film',
          () => e.player.state.completed,
          timeout: const Duration(seconds: 30),
          state: () => _tell(e),
        );
      });
    }, timeout: _perTest);

    testWidgets('switches audio, attaches the sidecar, selects the embedded one', (tester) async {
      await _withEngine(tester, 'tracks', mkv, (e) async {
        await _expectPlays(tester, e);
        // Paused from here on: the film is 12 s long and media_kit empties the track list
        // when it ends, which a slow runner could reach mid-test.
        await e.pause();
        bool real(String? id) => id != null && id.isNotEmpty && id != 'no' && id != 'auto';
        await _until(
          tester,
          'mpv to name the audio track it chose',
          () => real(e.snapshot.audioId) && e.snapshot.audioTracks.length >= 2,
          state: () => _tell(e),
        );
        final first = e.snapshot.audioId!;
        final other = e.snapshot.audioTracks.firstWhere((t) => t.id != first);
        await e.selectAudio(other.id);
        await _until(
          tester,
          'audio track ${other.id} (${other.language}) to be selected',
          () => e.snapshot.audioId == other.id,
          state: () => _tell(e),
        );
        await e.selectAudio(first);
        await _until(
          tester,
          'audio track $first to be selected again',
          () => e.snapshot.audioId == first,
          state: () => _tell(e),
        );

        await _until(
          tester,
          'the embedded subtitle to be listed',
          () => e.snapshot.subtitleTracks.isNotEmpty,
          state: () => _tell(e),
        );
        // Everything listed before we attach: the embedded track first, and the sidecar too if
        // mpv's sub-auto already found it beside the film.
        final before = e.snapshot.subtitleTracks.map((t) => t.id).toList();
        // media_kit lets mpv pick a subtitle on its own: start from "off".
        await e.selectSubtitle('no');
        await _until(tester, 'subtitles off', () => !e.snapshot.hasSubtitle, state: () => _tell(e));

        await e.attachSubtitle(sidecar);
        await _until(
          tester,
          'the sidecar to be the selected subtitle',
          () =>
              e.snapshot.hasSubtitle &&
              e.snapshot.subtitleTracks.length == before.length + 1 &&
              !before.contains(e.snapshot.subtitleId),
          state: () => _tell(e),
        );
        final external = e.snapshot.subtitleId;

        // The same file again selects the existing track; it must not add a second one.
        await e.selectSubtitle('no');
        await _until(tester, 'subtitles off', () => !e.snapshot.hasSubtitle, state: () => _tell(e));
        await e.attachSubtitle(sidecar);
        await _until(
          tester,
          'the sidecar to be selected again',
          () => e.snapshot.subtitleId == external,
          state: () => _tell(e),
        );
        expect(e.snapshot.subtitleTracks, hasLength(before.length + 1), reason: _tell(e));

        await e.selectSubtitle(before.first);
        await _until(
          tester,
          'the embedded subtitle to be selected',
          () => e.snapshot.subtitleId == before.first,
          state: () => _tell(e),
        );
      });
    }, timeout: _perTest);

    testWidgets('writes a frame as a JPEG', (tester) async {
      await _withEngine(tester, 'screenshot', mkv, (e) async {
        await _expectPlays(tester, e);
        await e.pause();
        final target = File(p.join(_out.path, 'frame.jpg'));
        if (target.existsSync()) target.deleteSync();
        final said = await e.screenshotTo(target.path);
        // The file is the contract (Lobby thumbnails, the screenshot key)…
        await _until(
          tester,
          'mpv to write ${target.path}',
          () => target.existsSync() && target.lengthSync() > 0,
          timeout: const Duration(seconds: 10),
          state: () => 'screenshotTo returned $said. ${_tell(e)}',
        );
        _say('frame.jpg: ${target.lengthSync()} bytes');
        // …and the answer must agree with it, or a saved frame is reported as a failure.
        expect(said, isTrue, reason: 'the file was written but screenshotTo returned false');
      });
    }, timeout: _perTest);

    testWidgets('plays the MP4', (tester) async {
      await _withEngine(tester, 'mp4', mp4, (e) async {
        expect(
          _near(
            e.snapshot.duration,
            const Duration(seconds: 12),
            const Duration(milliseconds: 600),
          ),
          isTrue,
          reason: _tell(e),
        );
        await _until(
          tester,
          'both audio tracks',
          () => e.snapshot.audioTracks.length >= 2,
          state: () => _tell(e),
        );
        await _expectPlays(tester, e);
        _say('mp4 chapters: ${(await e.chapters()).map((c) => c.title).toList()}');
      });
    }, timeout: _perTest);

    testWidgets('plays HEVC', (tester) async {
      if (!File(hevc).existsSync()) {
        markTestSkipped('No HEVC fixture: the ffmpeg that made the fixtures has no libx265.');
        return;
      }
      await _withEngine(tester, 'hevc', hevc, (e) async {
        await _expectPlays(tester, e);
        await _until(tester, 'the picture size', () => e.snapshot.width > 0, state: () => _tell(e));
        expect((e.snapshot.width, e.snapshot.height), (640, 360), reason: _tell(e));
      });
    }, timeout: _perTest);

    // ── 2.3: the controls answer at once, jumps go by keyframe, the picture is drawn at the
    //    size it is shown. Everything below asserts on mpv's properties and on timing marks,
    //    never on pixels: the runner renders in software. ──

    // The 60 s film when it is there (a keyframe every 2 s); the 12 s one has one a second.
    final hasLongFilm = File(long).existsSync();
    final seekFilm = hasLongFilm ? long : mkv;

    testWidgets('a run of jumps shows its target at once and lands on it exactly', (tester) async {
      await _withEngine(tester, 'seek-plan', seekFilm, (e) async {
        expect(marksSoFar.any((m) => m.mark == Mark.fileLoaded), isTrue, reason: 'no load mark');
        final step = Duration(seconds: hasLongFilm ? 5 : 1);
        final begin = Duration(milliseconds: hasLongFilm ? 10500 : 1500);

        // Paused: one frame is on screen, so it must be the exact one.
        final shown = <Duration>[];
        final states = e.states.listen((s) => shown.add(s.position));
        final sought = e.seekTo(begin);
        expect(e.snapshot.position, begin, reason: 'the clock waits for mpv');
        await sought;
        await tester.pump();
        expect(shown, contains(begin), reason: 'no snapshot went out with the new place');
        await _landsAt(tester, e, begin);
        await _until(
          tester,
          'the engine to show mpv\'s own position again',
          () => e.snapshot.position == e.player.state.position,
          state: () => _tell(e),
        );

        final from = e.snapshot.position;
        final target = from + step * 5;
        final since = marksSoFar.length;
        for (var i = 1; i <= 5; i++) {
          unawaited(e.seekBy(step));
          expect(e.snapshot.position, from + step * i, reason: 'jump $i did not add up at once');
          await tester.pump(const Duration(milliseconds: 60));
        }
        await _landsAt(tester, e, target);
        await _until(
          tester,
          'media_kit to report the landing',
          () => _near(e.player.state.position, target, const Duration(milliseconds: 150)),
          state: () => _tell(e),
        );
        expect(e.snapshot.playing, isFalse, reason: 'a jump must not start a paused film');
        final marks = marksSoFar.skip(since).map((m) => m.mark).toList();
        expect(marks, contains(Mark.seekIssued));
        expect(marks, contains(Mark.seekLanded));
        _say('paused run of five: marks ${marks.map((m) => m.name).join(' ')}');
        await states.cancel();

        // Playing: the time from the jump to the first new picture.
        await e.play();
        await _until(tester, 'playback', () => e.snapshot.playing, state: () => _tell(e));
        await tester.pump(const Duration(milliseconds: 600));
        final playingSince = marksSoFar.length;
        final sw = Stopwatch()..start();
        int? positionMs;
        final ticks = e.player.stream.position.listen((_) => positionMs ??= sw.elapsedMilliseconds);
        final before = e.player.state.position;
        unawaited(e.seekBy(step));
        expect(e.snapshot.position, before + step);
        await _until(
          tester,
          'the jump to land while playing',
          () => _spanSince(playingSince, Mark.seekIssued, Mark.seekLanded) != null,
          state: () => _tell(e),
        );
        await ticks.cancel();
        final pictureMs = _spanSince(playingSince, Mark.seekIssued, Mark.seekLanded)!;
        _say(
          'seekBy while playing: position moved after $positionMs ms, picture after $pictureMs ms',
        );
        if (pictureMs > 150) {
          _note('a jump took $pictureMs ms to its first picture on this runner (budget 150 ms).');
        }
        expect(pictureMs, lessThan(3000), reason: 'a keyframe seek on a 360p film took seconds');
        await _until(
          tester,
          'playback to carry on from the target',
          () => e.player.state.position > before + step && e.snapshot.playing,
          state: () => _tell(e),
        );
        await e.pause();
      });
    }, timeout: _perTest);

    testWidgets('the picture follows a drag, and the film stays paused', (tester) async {
      await _withEngine(tester, 'scrub', seekFilm, (e) async {
        final unit = hasLongFilm ? 10 : 2;
        final since = marksSoFar.length;
        final seen = <Duration>{};
        for (var i = 1; i <= 5; i++) {
          final target = Duration(milliseconds: i * unit * 1000 + 700);
          await e.scrubTo(target);
          await tester.pump(const Duration(milliseconds: 150));
          await _untilAsked(
            tester,
            'the keyframe for $target',
            () async => await e.property('seeking') != 'yes',
            state: () => _tell(e),
          );
          final at = await _timePos(e);
          if (at == null) fail('mpv reported no position while scrubbing. ${_tell(e)}');
          expect(at, lessThanOrEqualTo(target), reason: 'a keyframe seek lands before its target');
          expect(target - at, lessThan(const Duration(seconds: 3)), reason: 'scrubbed to $target');
          seen.add(at);
        }
        expect(seen.length, greaterThanOrEqualTo(4), reason: 'the picture did not follow: $seen');
        expect(e.snapshot.playing, isFalse, reason: 'scrubbing must not start the film');
        expect(
          marksSoFar.skip(since).where((m) => m.mark == Mark.seekIssued),
          isEmpty,
          reason: 'a drag must not fill the log with marks',
        );
        // Letting go is the caller's exact seek.
        final end = Duration(milliseconds: 3 * unit * 1000 + 300);
        await e.seekTo(end);
        await _landsAt(tester, e, end);
      });
    }, timeout: _perTest);

    testWidgets('draws at the size asked for, and takes it back from media_kit', (tester) async {
      if (!Platform.isWindows || !PlayerEngine.screenSizeOutput) {
        markTestSkipped(
          'Drawing at screen size is off: re-creating the texture in quick succession crashed '
          'media_kit on this runner (see PlayerEngine.setOutputSize).',
        );
        return;
      }
      await _withEngine(tester, 'output-size', seekFilm, (e) async {
        // The texture only changes size when mpv draws a frame: keep them coming.
        await e.setLoopFile(true);
        await _expectPlays(tester, e);
        Size? texture() => e.controller.rect.value?.size;
        Future<int?> osd(String side) async => int.tryParse(await e.property('osd-$side') ?? '');
        await _until(
          tester,
          'the first picture',
          () => (texture()?.width ?? 0) > 1,
          state: () => 'texture=${texture()} ${_tell(e)}',
        );
        // media_kit starts at the film's own size.
        final own = texture()!;
        final ownWidth = own.width.round(), ownHeight = own.height.round();
        _say('the film\'s own size: $ownWidth x $ownHeight');
        expect(marksSoFar.any((m) => m.mark == Mark.firstPicture), isTrue);

        Future<void> expectDrawnAt(int width, int height) async {
          await _until(
            tester,
            'the texture to be $width x $height',
            () => texture() == Size(width.toDouble(), height.toDouble()),
            state: () => 'texture=${texture()} ${_tell(e)}',
          );
          // The texture is what Flutter is handed; `osd-width` is mpv saying what it drew
          // into. A build may report nothing there, so a disagreement is a NOTE for a human.
          final asked = Stopwatch()..start();
          while (asked.elapsed < const Duration(seconds: 5)) {
            if (await osd('width') == width && await osd('height') == height) return;
            await tester.pump(const Duration(milliseconds: 50));
          }
          _note(
            'the texture is $width x $height but mpv reports osd-width x osd-height = '
            '${await osd('width')} x ${await osd('height')}.',
          );
        }

        await e.setOutputSize(1280, 720);
        await expectDrawnAt(1280, 720);

        // A window being resized: many sizes in a row become one new texture.
        final sizes = <Size>[];
        final sw = Stopwatch()..start();
        int? settledMs;
        void record() {
          final s = texture();
          if (s == null) return;
          sizes.add(s);
          if (s == const Size(960, 540)) settledMs ??= sw.elapsedMilliseconds;
        }

        e.controller.rect.addListener(record);
        sw.reset();
        // (No frame between them here, so a slow runner cannot split the burst.)
        for (final w in [1200, 1100, 1000, 960]) {
          unawaited(e.setOutputSize(w, w * 9 ~/ 16));
        }
        await expectDrawnAt(960, 540);
        _say('resize settled after $settledMs ms; textures made: $sizes');
        expect(sizes, [const Size(960, 540)], reason: 'the sizes on the way were not skipped');
        if ((settledMs ?? 0) > 300) {
          _note('a resize took $settledMs ms to settle on this runner (budget 300 ms).');
        }

        // What media_kit does by itself on every new `video-params` (a new film, a file whose
        // picture changes): it sends the film's own size to the native side, and its Dart
        // side goes on believing 960 x 540. The engine must notice and ask again.
        sizes.clear();
        final handle = await e.player.handle;
        await const MethodChannel('com.alexmercerind/media_kit_video').invokeMethod<void>(
          'VideoOutputManager.SetSize',
          {'handle': handle.toString(), 'width': '$ownWidth', 'height': '$ownHeight'},
        );
        await _until(
          tester,
          'the engine to take 960 x 540 back',
          () => sizes.contains(own) && sizes.last == const Size(960, 540),
          state: () => 'textures since: $sizes ${_tell(e)}',
        );
        await expectDrawnAt(960, 540);

        // Zero puts the film's own size back.
        await e.setOutputSize(0, 0);
        await expectDrawnAt(ownWidth, ownHeight);
        expect(e.snapshot.playing, isTrue, reason: 'resizing must not stop the film');

        // The same thing for real: a quarter turn changes mpv's video-params, media_kit swaps
        // the film's sides and sends that size by itself. Which libmpv reports the viewer's
        // turn there cannot be read from here, so what happens is a NOTE, not a verdict.
        await e.setOutputSize(960, 540);
        await expectDrawnAt(960, 540);
        sizes.clear();
        await e.applyPicture(PictureAdjust(rotation: 90));
        final turned = Size(own.height, own.width);
        final turn = Stopwatch()..start();
        while (turn.elapsed < const Duration(seconds: 8) &&
            !(sizes.contains(turned) && sizes.last == const Size(960, 540))) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final swapped = (e.snapshot.width, e.snapshot.height) == (ownHeight, ownWidth);
        if (!swapped) {
          _note(
            'after a quarter turn the engine still reports ${e.snapshot.width} x '
            '${e.snapshot.height}: the picture layer must swap the sides itself for outputSize().',
          );
        } else if (texture() != const Size(960, 540)) {
          _note(
            'after a quarter turn the texture is ${texture()} instead of 960 x 540 '
            '(textures since the turn: $sizes).',
          );
        } else {
          _say('a quarter turn: textures $sizes, back at the size asked for');
        }
        e.controller.rect.removeListener(record);
      });
    }, timeout: _perTest);

    testWidgets('Balanced dithers and scales properly; Fast is media_kit again', (tester) async {
      await _withEngine(tester, 'quality', mkv, (e) async {
        final platform = Platform.isAndroid ? PicturePlatform.android : PicturePlatform.windows;
        // configure() applied the default.
        expect(const Settings().pictureQuality, PictureQuality.balanced);
        expect(e.pictureQuality, PictureQuality.balanced);
        await _expectOptions(
          e,
          'Balanced, from configure()',
          pictureQualityOptions(PictureQuality.balanced, platform),
        );
        _say('balanced: dither=${await e.property('dither')} scale=${await e.property('scale')}');

        await e.applyPictureQuality(PictureQuality.fast);
        await _expectOptions(e, 'Fast', pictureQualityOptions(PictureQuality.fast, platform));
        // The two the 2.3 picture issue names, read plainly.
        expect(await e.property('dither'), 'no');
        if (!Platform.isAndroid) expect(await e.property('scale'), 'bilinear');

        await e.applyPictureQuality(PictureQuality.best);
        await _expectOptions(e, 'Best', pictureQualityOptions(PictureQuality.best, platform));

        await e.applyPictureQuality(PictureQuality.balanced);
        await _expectOptions(
          e,
          'Balanced again',
          pictureQualityOptions(PictureQuality.balanced, platform),
        );
        if (Platform.isWindows) {
          await _expectOptions(e, 'configure()', {'hr-seek-framedrop': 'yes'});
        }
        // The film still plays with all of it on (software rendering here: this says the
        // options are accepted, not that they are fast).
        await _expectPlays(tester, e);
        final lowered = <PictureQuality>[];
        final sub = e.qualityLowered.listen(lowered.add);
        await tester.pump(const Duration(seconds: 1));
        await sub.cancel();
        expect(lowered, isEmpty, reason: 'no step down before ten seconds of evidence');
      });
    }, timeout: _perTest);

    testWidgets('hardware decoding switches on a playing film and it plays on', (tester) async {
      await _withEngine(tester, 'hwdec', seekFilm, (e) async {
        await e.setLoopFile(true);
        await _expectPlays(tester, e);
        Future<void> playsOn(String what) async {
          final then = e.player.state.position;
          final started = Stopwatch()..start();
          await _until(
            tester,
            'the film to play on $what',
            // Looping: a position behind `then` is the film having started again.
            () =>
                started.elapsedMilliseconds > 400 &&
                (e.player.state.position > then + const Duration(milliseconds: 700) ||
                    e.player.state.position < then),
            state: () => _tell(e),
          );
          expect(e.snapshot.playing, isTrue, reason: _tell(e));
        }

        await e.setHwdec(true);
        expect(await e.property('hwdec'), 'auto-safe');
        await playsOn('with hardware decoding asked for');
        // No GPU on a hosted runner: mpv falls back by itself, and says what it uses.
        _say('hwdec=auto-safe → hwdec-current=${await e.property('hwdec-current')}');
        await e.setHwdec(false);
        expect(await e.property('hwdec'), 'no');
        await playsOn('with hardware decoding off again');
      });
    }, timeout: _perTest);

    testWidgets('mpv draws the subtitles itself on Windows', (tester) async {
      await _withEngine(tester, 'subtitle-owner', mkv, (e) async {
        await e.attachSubtitle(sidecar);
        await _until(tester, 'the sidecar', () => e.snapshot.hasSubtitle, state: () => _tell(e));
        if (Platform.isAndroid) return; // there Flutter draws plain text subtitles
        expect(e.drawsSubtitlesInFlutter, isFalse);
        expect(e.subtitleCue.isEmpty, isTrue);
        expect(await e.property('sub-visibility'), 'yes');
      });
    }, timeout: _perTest);
  });

  testWidgets(
    'app: a film with a sidecar starts without the network, and resumes where it stopped',
    timeout: const Timeout(Duration(minutes: 6)),
    (tester) async {
      // The long film when it is there (a 12 s clip is "watched" the moment it is closed, so
      // it can prove a resume ROW but never a resume).
      final hasLong = File(long).existsSync() && File(longSidecar).existsSync();
      final film = hasLong ? long : mkv;
      final subtitle = hasLong ? longSidecar : sidecar;

      FlutterSecureStorage.setMockInitialValues({}); // never the runner's credential store
      final network = _NoNetwork();
      HttpOverrides.global = network;
      final db = MarqueeDatabase(NativeDatabase.memory());
      await db.writeSettings(const Settings(hwdec: 'no'));
      final thumbs = await Directory(p.join(_out.path, 'thumbs')).create(recursive: true);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          thumbnailDirProvider.overrideWith((ref) async => thumbs),
        ],
      );
      final session = container.read(sessionProvider.notifier);
      PlayerEngine? engine() => container.read(sessionProvider)?.engine;
      String tell() {
        final s = container.read(sessionProvider);
        final e = s?.engine;
        return 'room=${container.read(roomProvider)} started=${s?.started} error=${s?.error} '
            'threading=${s?.threading.phase} attached=${s?.threading.attached.runtimeType} '
            'notice=${container.read(noticeProvider)?.text} network=${network.attempts}\n'
            '${e == null ? '(no engine)' : _tell(e)}';
      }

      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const RepaintBoundary(key: _shot, child: MarqueeApp()),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(container.read(roomProvider), Room.lobby);
        expect(find.byType(LobbyScreen), findsOneWidget);

        // ── first showing ──
        await session
            .openLocator(film)
            .timeout(
              const Duration(seconds: 60),
              onTimeout: () => fail('openLocator did not return within 60 s. ${tell()}'),
            );
        expect(container.read(roomProvider), Room.auditorium, reason: tell());
        await _mpvLog(engine()!, 'app-first');
        await _until(
          tester,
          'the film to start (threading done)',
          () => container.read(sessionProvider)?.started ?? false,
          timeout: const Duration(seconds: 30),
          state: tell,
        );
        final first = container.read(sessionProvider)!;
        expect(first.error, isNull, reason: tell());
        final attached = first.threading.attached;
        if (attached is! ExternalSubtitle) fail('The sidecar was not picked. ${tell()}');
        expect(p.equals(attached.path, subtitle), isTrue, reason: 'attached ${attached.path}');
        expect(attached.provider, SubtitleProvider.sidecar);
        expect(network.attempts, isEmpty, reason: 'a sidecar must cost zero requests');
        final hash = first.threading.hash;
        expect(hash, isNotNull, reason: 'the fixture is over 128 KiB, so it has a moviehash');

        await _until(
          tester,
          'the position to advance',
          () => first.engine.snapshot.position > const Duration(seconds: 1),
          timeout: const Duration(seconds: 30),
          state: tell,
        );
        await _until(
          tester,
          'libmpv to show the sidecar',
          () => first.engine.snapshot.hasSubtitle,
          state: tell,
        );
        expect(find.byType(AuditoriumScreen), findsOneWidget);
        expect(find.byType(Video), findsWidgets);
        final listed = first.engine.snapshot.subtitleTracks.length;
        if (listed > 1) {
          _note('the film with one sidecar lists $listed subtitle tracks in the Auditorium.');
        }

        if (hasLong) {
          await first.engine.seekTo(const Duration(seconds: 15));
          await _until(
            tester,
            'playback to carry on after the seek to 0:15',
            () {
              final at = first.engine.snapshot.position;
              return at > const Duration(seconds: 16) && at < const Duration(seconds: 28);
            },
            timeout: const Duration(seconds: 30),
            state: tell,
          );
        }
        await _saveShot(tester, 'auditorium.png');

        // ── house lights up ──
        await session.close().timeout(
          const Duration(seconds: 30),
          onTimeout: () => fail('close() did not complete within 30 s. ${tell()}'),
        );
        expect(container.read(roomProvider), Room.lobby);
        expect(container.read(sessionProvider), isNull);
        expect(first.engine.isDisposed, isTrue, reason: 'closing must dispose the player');
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(LobbyScreen), findsOneWidget);
        await _saveShot(tester, 'lobby-after.png');

        final saved = await db.resumeFor(hash!);
        expect(saved, isNotNull, reason: 'closing a started film must save where it was');
        _say('resume row: ${saved!.positionMs} / ${saved.durationMs} ms');
        if (hasLong) {
          expect(saved.durationMs, closeTo(60000, 1500));
          expect(saved.positionMs, inInclusiveRange(15000, 29000));
          expect(saved.resumable, isTrue);
        }

        // ── second showing: libmpv opens AT the saved position ──
        await session
            .openLocator(film)
            .timeout(
              const Duration(seconds: 60),
              onTimeout: () => fail('the second openLocator did not return within 60 s. ${tell()}'),
            );
        expect(container.read(roomProvider), Room.auditorium, reason: tell());
        await _mpvLog(engine()!, 'app-second');
        await _until(
          tester,
          'the second showing to start',
          () => container.read(sessionProvider)?.started ?? false,
          timeout: const Duration(seconds: 30),
          state: tell,
        );
        final second = container.read(sessionProvider)!;
        await _until(
          tester,
          'the second showing to report a position',
          () => second.engine.snapshot.position > Duration.zero,
          timeout: const Duration(seconds: 30),
          state: tell,
        );
        if (hasLong) {
          // The FIRST position it reports: a film that started at 0:00 would get here too,
          // given 15 seconds.
          expect(
            second.engine.snapshot.position,
            greaterThan(Duration(milliseconds: saved.positionMs - 2000)),
            reason: 'the film did not open at its resume point. ${tell()}',
          );
          final notice = container.read(noticeProvider)?.text ?? '';
          if (!notice.startsWith('Resumed at')) {
            _note('resumed, but the notice reads "$notice" instead of "Resumed at …".');
          }
        }
        expect(network.attempts, isEmpty, reason: 'the second showing made a request');
        await session.close().timeout(const Duration(seconds: 30));
        expect(container.read(roomProvider), Room.lobby);

        // Last, so that it cannot hide anything above: the Lobby frame mpv wrote on close.
        final id = await db.mediaIdFor(film);
        expect(id, isNotNull, reason: 'the film has no library row');
        final frame = File(thumbnailPath(thumbs, id!));
        if (hasLong) {
          expect(frame.existsSync(), isTrue, reason: 'no Lobby frame at ${frame.path}');
          expect(frame.lengthSync(), greaterThan(0));
        }
      } finally {
        _say('app test ended at: ${tell()}');
        // Whatever happened, leave no player behind for the next test.
        try {
          await session.close(toLobby: false).timeout(_wait);
        } on Object catch (err) {
          _say('closing the session failed: $err');
        }
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        await db.close();
        HttpOverrides.global = null;
      }
    },
  );
}
