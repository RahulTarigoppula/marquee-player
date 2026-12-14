// The player's room as a whole, without a Player (libmpv is not loaded in a test): the film's
// picture is a flat colour, the engine and the session write down what they are asked. What
// is tested here is what the room does with a tap, a drag along the seek bar, a key, and a
// screen reader.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/engine/models/models.dart';
import 'package:marquee/platform/files.dart' show OpenedFile;
import 'package:marquee/player/engine.dart';
import 'package:marquee/player/preview.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/ui/auditorium/auditorium_screen.dart';
import 'package:marquee/ui/auditorium/controls/widgets.dart';
import 'package:marquee/ui/auditorium/layers.dart';
import 'package:marquee/ui/booth/picture_inset.dart';
import 'package:marquee/ui/components/film_gate.dart';
import 'package:marquee/ui/components/sync_rule.dart';
import 'package:media_kit/media_kit.dart' show SubtitleTrack;

import '../screens/harness.dart';

/// A player that is told what it is doing ([tell]) and writes down what it is asked. Anything
/// the room should not need fails loudly.
class _Engine implements PlayerEngine {
  PlaybackState now;
  final calls = <String>[];
  final _states = StreamController<PlaybackState>.broadcast(sync: true);
  _Engine(this.now);

  /// The film reports [state], as mpv would.
  void tell(PlaybackState state) {
    now = state;
    _states.add(state);
  }

  @override
  PlaybackState get snapshot => now;

  @override
  Stream<PlaybackState> get states => _states.stream;

  @override
  bool get isDisposed => false;

  @override
  String? externalIdFor(String path) => null;

  @override
  bool isExternal(String id) => false;

  @override
  Future<void> setOutputSize(int width, int height) async {}

  @override
  Future<void> setSubtitleCrop(double percent) async {}

  @override
  Future<void> playOrPause() async => calls.add('playOrPause');

  @override
  Future<void> seekBy(Duration delta) async => calls.add('seekBy ${delta.inSeconds}');

  @override
  Future<void> seekTo(Duration target) async => calls.add('seekTo ${target.inSeconds}');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('the room touched the player: ${invocation.memberName}');
}

/// The session as a fixed film, which writes down what the room asks of it.
class _Session extends SessionNotifier {
  final FilmSession film;
  final calls = <String>[];
  _Session(this.film);

  @override
  FilmSession? build() => film;

  @override
  Future<void> subtitlesOff() async => calls.add('subtitlesOff');

  @override
  Future<void> selectSubtitle(String id) async => calls.add('selectSubtitle $id');

  @override
  Future<void> setDelay(int ms) async => calls.add('setDelay $ms');

  @override
  void scrubStart() => calls.add('scrubStart');

  @override
  void scrub(Duration to) => calls.add('scrub');

  @override
  Future<void> scrubEnd(Duration to) async => calls.add('scrubEnd');

  @override
  SeekPreview? seekPreview() => null;
}

const _hour = Duration(hours: 1);

/// The film ten minutes into its hour.
PlaybackState _at(
  Duration position, {
  bool playing = true,
  String? subtitleId,
  List<SubtitleTrack> subtitles = const [],
}) => PlaybackState(
  position: position,
  duration: _hour,
  playing: playing,
  width: 1920,
  height: 1080,
  subtitleTracks: subtitles,
  subtitleId: subtitleId,
);

const _tenMinutes = Duration(minutes: 10);

/// Opens the room on a playing film. [desktop]: mouse and keyboard, else touch (a phone
/// held sideways, unless [size] says otherwise).
Future<(_Engine, _Session)> _open(
  WidgetTester t, {
  required bool desktop,
  PlaybackState? playback,
  Size? size,
}) async {
  t.view.physicalSize = size ?? (desktop ? kDesktop : kPhoneLandscape);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final engine = _Engine(playback ?? _at(_tenMinutes));
  final session = _Session(
    FilmSession(
      file: const OpenedFile(
        locator: r'D:\Films\The.Third.Man.1949.1080p.BluRay.x264.mkv',
        displayName: 'The.Third.Man.1949.1080p.BluRay.x264.mkv',
        sizeBytes: 1524713318,
      ),
      engine: engine,
      threading: const ThreadingState(phase: LeaderPhase.done),
      title: 'The Third Man',
      started: true,
    ),
  );
  await t.pumpWidget(
    ProviderScope(
      overrides: screenOverrides(
        // The touch guide has been seen: it would otherwise cover a phone's first film.
        settings: const Settings(gestureHintSeen: true),
        extra: [
          sessionProvider.overrideWith(() => session),
          filmPictureProvider.overrideWithValue(
            (engine, {required fit, required aspectRatio, required fill}) =>
                ColoredBox(color: fill),
          ),
        ],
      ),
      child: roomFor(AuditoriumScreen(desktop: desktop)),
    ),
  );
  await t.pump();
  engine.tell(engine.now);
  await t.pump();
  await t.pump(const Duration(milliseconds: 200));
  return (engine, session);
}

/// The film reports [state], and the room has drawn what that changes. Two frames: the
/// report reaches the room after the first.
Future<void> _tell(WidgetTester t, _Engine engine, PlaybackState state) async {
  engine.tell(state);
  await t.pump();
  await t.pump();
}

/// Takes the room away, and its timers with it.
Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 3));
}

bool _controlsShown(WidgetTester t) =>
    t.widget<AnimatedOpacity>(find.byKey(kAuditoriumControlsKey)).opacity == 1;

void main() {
  group('chapterStep', () {
    const chapters = [
      Chapter(index: 0, startSeconds: 0, title: 'Opening'),
      Chapter(index: 1, startSeconds: 300, title: 'The Porter'),
      Chapter(index: 2, startSeconds: 900),
    ];

    test('forward goes to the next chapter, and nowhere from the last', () {
      expect(chapterStep(chapters, 10, forward: true)!.index, 1);
      expect(chapterStep(chapters, 300, forward: true)!.index, 2);
      expect(chapterStep(chapters, 1000, forward: true), isNull);
    });

    test('back goes to the start of this chapter, or of the one before when just begun', () {
      expect(chapterStep(chapters, 400, forward: false)!.index, 1);
      expect(chapterStep(chapters, 301, forward: false)!.index, 0);
      expect(chapterStep(chapters, 2, forward: false)!.index, 0);
    });

    test('a film without chapters has nowhere to go', () {
      expect(chapterStep(const [], 400, forward: true), isNull);
      expect(chapterStep(const [], 400, forward: false), isNull);
    });
  });

  testWidgets('a tap shows the controls in the next frame; a second tap takes it back', (t) async {
    final (engine, _) = await _open(t, desktop: false);
    expect(_controlsShown(t), isTrue);
    // Left alone, a playing film's controls go.
    await t.pump(const Duration(milliseconds: 2500));
    expect(_controlsShown(t), isFalse);

    // The right third, clear of every control.
    const right = Offset(800, 200);
    await t.tapAt(right);
    await t.pump();
    expect(_controlsShown(t), isTrue, reason: 'no 300 ms wait for a second tap');

    // A second tap in the same place: a double tap. It seeks, and the controls the first
    // tap brought up go back to being hidden.
    await t.pump(const Duration(milliseconds: 100));
    await t.tapAt(right);
    await t.pump();
    expect(engine.calls, ['seekBy 10']);
    expect(_controlsShown(t), isFalse);
    expect(find.text('+10 s'), findsOneWidget);

    // The other way round: showing, a double tap on the left third leaves them showing.
    await t.pump(const Duration(milliseconds: 1500));
    await t.tapAt(right);
    await t.pump(const Duration(milliseconds: 500));
    expect(_controlsShown(t), isTrue);
    const left = Offset(100, 200);
    await t.tapAt(left);
    await t.pump();
    expect(_controlsShown(t), isFalse);
    await t.pump(const Duration(milliseconds: 100));
    await t.tapAt(left);
    await t.pump();
    expect(engine.calls, ['seekBy 10', 'seekBy -10']);
    expect(_controlsShown(t), isTrue);
    await _close(t);
  });

  testWidgets('the playhead stays where the seek bar was let go until the film gets there', (
    t,
  ) async {
    final (engine, session) = await _open(t, desktop: true);
    double shown() => t.widget<FilmGate>(find.byType(FilmGate)).position;
    bool playButton() => t.widget<PlayButton>(find.byType(PlayButton)).playing;
    expect(shown(), 600);
    expect(playButton(), isTrue);

    // Drag from near the start to the middle of the bar: half an hour in.
    final gate = t.getRect(find.byType(FilmGate));
    final finger = await t.startGesture(Offset(gate.left + 20, gate.bottom - 4));
    await finger.moveBy(const Offset(40, 0));
    await finger.moveTo(Offset(gate.center.dx, gate.bottom - 4));
    await t.pump();
    expect(shown(), closeTo(1800, 30));
    expect(session.calls.first, 'scrubStart');
    expect(session.calls, contains('scrub'));

    // The session pauses the film for the drag: the play button does not flip.
    await _tell(t, engine, _at(_tenMinutes, playing: false));
    expect(playButton(), isTrue);
    expect(shown(), closeTo(1800, 30));

    await finger.up();
    await t.pump();
    expect(session.calls.last, 'scrubEnd');
    // The film has not moved yet: the playhead must not go back to ten minutes meanwhile.
    expect(shown(), closeTo(1800, 30));
    await _tell(t, engine, _at(_tenMinutes, playing: false));
    await t.pump(const Duration(milliseconds: 300));
    expect(shown(), closeTo(1800, 30));
    expect(playButton(), isTrue);

    // It lands and plays on: from here the playhead is the film's own again.
    await _tell(t, engine, _at(const Duration(minutes: 30)));
    expect(shown(), 1800);
    await _tell(t, engine, _at(const Duration(minutes: 30, seconds: 12)));
    expect(shown(), 1812);
    expect(playButton(), isTrue);
    await _tell(t, engine, _at(const Duration(minutes: 30, seconds: 12), playing: false));
    expect(playButton(), isFalse);
    await _close(t);
  });

  testWidgets('a seek the film never answers gives the playhead back after two seconds', (t) async {
    final (engine, _) = await _open(t, desktop: true, playback: _at(_tenMinutes, playing: false));
    double shown() => t.widget<FilmGate>(find.byType(FilmGate)).position;
    final gate = t.getRect(find.byType(FilmGate));
    await t.tapAt(Offset(gate.center.dx, gate.bottom - 4));
    await t.pump();
    expect(engine.calls.single, startsWith('seekTo '));
    expect(shown(), closeTo(1800, 30));
    await t.pump(const Duration(milliseconds: 1900));
    expect(shown(), closeTo(1800, 30));
    await t.pump(const Duration(milliseconds: 200));
    expect(shown(), 600);
    await _close(t);
  });

  testWidgets('a tap with the subtitle timing rule open puts the rule away, not the controls', (
    t,
  ) async {
    // A phone held upright: there the picture has room left to tap between the top bar and
    // the open rule. (Held sideways the two bars' scrims, which take the touches that land
    // on them, nearly meet once the rule is open.)
    final (_, session) = await _open(t, desktop: false, size: kPhone);
    // K: the subtitles one step later, and the rule opens to show it.
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(session.calls.single, startsWith('setDelay '));
    expect(find.byType(SyncRule), findsOneWidget);
    // Left alone, the controls stay for as long as the rule is open.
    await t.pump(const Duration(seconds: 4));
    expect(_controlsShown(t), isTrue);
    expect(find.byType(SyncRule), findsOneWidget);

    // The picture, well below the top bar and above the play button in the middle. The rule
    // takes room under the picture while it is mounted: it must never be left there behind
    // hidden controls.
    const picture = Offset(206, 250);
    expect(t.getRect(find.byType(SyncRule)).top, greaterThan(picture.dy + 100));
    await t.tapAt(picture);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byType(SyncRule), findsNothing);
    expect(_controlsShown(t), isTrue);
    final room = ProviderScope.containerOf(t.element(find.byType(AuditoriumScreen)));
    expect(room.read(pictureInsetProvider), EdgeInsets.zero);

    // The next tap is the usual one: the controls go.
    await t.tapAt(picture);
    await t.pump();
    expect(_controlsShown(t), isFalse);
    expect(find.byType(SyncRule), findsNothing);
    await _close(t);
  });

  testWidgets('with a screen reader the controls stay, and the picture says what it is', (t) async {
    t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      accessibleNavigation: true,
    );
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final semantics = t.ensureSemantics();
    await _open(t, desktop: false);
    await t.pump(const Duration(seconds: 5));
    expect(_controlsShown(t), isTrue);
    expect(find.bySemanticsLabel('Video'), findsOneWidget);
    await _close(t);
    semantics.dispose();
  });

  testWidgets('V turns the subtitles off, and V again brings the same ones back', (t) async {
    const tracks = [SubtitleTrack('1', null, 'en'), SubtitleTrack('2', null, 'fr')];
    final (engine, session) = await _open(
      t,
      desktop: true,
      playback: _at(_tenMinutes, subtitles: tracks, subtitleId: '2'),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.keyV);
    await t.pump();
    expect(session.calls, ['subtitlesOff']);
    expect(find.text('Subtitles off'), findsOneWidget);

    await _tell(t, engine, _at(_tenMinutes, subtitles: tracks, subtitleId: 'no'));
    await t.sendKeyEvent(LogicalKeyboardKey.keyV);
    await t.pump();
    expect(session.calls, ['subtitlesOff', 'selectSubtitle 2']);
    expect(find.text('French'), findsOneWidget);
    await _close(t);
  });
}
