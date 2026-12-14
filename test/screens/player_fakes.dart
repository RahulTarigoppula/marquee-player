// Stand-ins for the tests of the player's menus, the subtitle panel and the drawn subtitles:
// an open video without a Player (libmpv is not loaded in a test), a session that writes down
// what it was asked, and a small "player" that lays the picture out the way the real one
// does (in what the subtitle panel leaves of the room).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:marquee/engine/models/models.dart';
import 'package:marquee/engine/sub_text.dart';
import 'package:marquee/platform/files.dart' show OpenedFile;
import 'package:marquee/player/engine.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/theme/tokens.dart';
import 'package:marquee/ui/auditorium/controls/system_subtitles.dart';
import 'package:marquee/ui/booth/booth_sheet.dart';
import 'package:marquee/ui/booth/picture_inset.dart';

/// What the menus, the panel and the drawn subtitles read from the player. Anything else
/// fails loudly.
class FakePlayerEngine implements PlayerEngine {
  final PlaybackState playback;
  final Map<String, String> external;
  SubtitleCue _cue;
  final _cues = StreamController<SubtitleCue>.broadcast();

  FakePlayerEngine({
    this.playback = const PlaybackState(),
    this.external = const {},
    SubtitleCue cue = SubtitleCue.empty,
  }) : _cue = cue;

  @override
  PlaybackState get snapshot => playback;

  @override
  Stream<PlaybackState> get states => Stream.value(playback);

  @override
  String? externalIdFor(String path) => external[path];

  @override
  bool isExternal(String id) => external.containsValue(id);

  @override
  bool get isDisposed => false;

  @override
  SubtitleCue get subtitleCue => _cue;

  @override
  Stream<SubtitleCue> get subtitleCues => _cues.stream;

  /// The next line comes up, as mpv would report it.
  void show(SubtitleCue cue) {
    _cue = cue;
    _cues.add(cue);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('a test touched the player: ${invocation.memberName}');
}

/// The session as a fixed value, which writes down what the menus ask of it.
class RecordingSession extends SessionNotifier {
  final FilmSession? film;
  RecordingSession(this.film);

  final picked = <ScoredCandidate>[];
  final hardwareDecoding = <bool>[];
  final rates = <double>[];

  @override
  FilmSession? build() => film;

  @override
  Future<void> pick(ScoredCandidate c) async => picked.add(c);

  @override
  Future<void> setHardwareDecoding(bool on) async => hardwareDecoding.add(on);

  @override
  Future<void> setRate(double rate) async => rates.add(rate);
}

/// [boothOpenProvider] already open (or shut), and still a switch.
class FixedToggle extends ToggleNotifier {
  final bool first;
  FixedToggle(this.first);

  @override
  bool build() => first;
}

/// The subtitle panel asked to open at [first].
class FixedBoothStart extends BoothStartNotifier {
  final BoothSection first;
  FixedBoothStart(this.first);

  @override
  BoothSection build() => first;
}

const kFakeFilmPath = r'D:\Films\The.Third.Man.1949.1080p.BluRay.x264.mkv';

/// An open, playing video.
FilmSession fakeFilm({
  ThreadingState threading = const ThreadingState(phase: LeaderPhase.done),
  PlaybackState playback = const PlaybackState(),
  Map<String, String> external = const {},
  int delayMs = 0,
  int audioDelayMs = 0,
  SubtitleCue cue = SubtitleCue.empty,
}) => FilmSession(
  file: const OpenedFile(
    locator: kFakeFilmPath,
    displayName: 'The.Third.Man.1949.1080p.BluRay.x264.mkv',
    sizeBytes: 1524713318,
  ),
  engine: FakePlayerEngine(playback: playback, external: external, cue: cue),
  threading: threading,
  title: 'The Third Man',
  delayMs: delayMs,
  audioDelayMs: audioDelayMs,
  started: true,
);

/// A subtitle the search found.
ScoredCandidate foundSubtitle(
  String id,
  String language, {
  String? release,
  int downloads = 0,
  bool exact = false,
  bool hearingImpaired = false,
  bool machine = false,
  SubtitleProvider provider = SubtitleProvider.openSubtitles,
}) => ScoredCandidate(
  candidate: SubtitleCandidate(
    provider: provider,
    id: id,
    language: language,
    release: release,
    downloadCount: downloads,
    hearingImpaired: hearingImpaired,
    moviehashMatch: exact,
    machineTranslated: machine,
  ),
  score: exact ? 1 : 0.5,
  reasons: const [],
  autoPick: exact,
);

/// The line on screen in the pictures: two lines, one word of it italic.
const kFakeCue = SubtitleCue([
  SubtitleLine([SubtitleRun('I never knew the old Vienna')]),
  SubtitleLine([SubtitleRun('before the war, with its '), SubtitleRun('glamour', italic: true)]),
]);

const kFakePictureKey = ValueKey('fake-picture');
const kFakeSubtitleKey = ValueKey('fake-subtitle');

/// The player as far as the subtitle panel is concerned: a 16:9 picture ([film]) with a drawn
/// subtitle on it, laid out in what [pictureInsetProvider] leaves of the room (animated, as
/// the real screen does), and the panel's host over it.
class FakePlayer extends ConsumerWidget {
  final Widget film;
  final SubtitleCue cue;
  final Settings settings;
  const FakePlayer({
    super.key,
    required this.film,
    this.cue = kFakeCue,
    this.settings = const Settings(),
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inset = ref.watch(pictureInsetProvider);
    return ColoredBox(
      color: Tokens.pictureBg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedPadding(
            duration: Tokens.durBase,
            curve: Tokens.easeOut,
            padding: inset,
            child: Center(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  key: kFakePictureKey,
                  fit: StackFit.expand,
                  children: [
                    film,
                    SubtitleCueView.of(
                      settings,
                      key: kFakeSubtitleKey,
                      cue: cue,
                      filmAspect: 16 / 9,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const BoothHost(),
        ],
      ),
    );
  }
}
