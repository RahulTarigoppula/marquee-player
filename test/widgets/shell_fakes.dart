// Stand-ins for the app-shell tests (the room switcher, the opening flight, the opening
// countdown's timing, the screen's refresh rate): an open film without a Player (libmpv is not
// loaded in a test), and a session that is simply told what it holds.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:marquee/engine/models/models.dart';
import 'package:marquee/platform/files.dart' show OpenedFile;
import 'package:marquee/player/engine.dart';
import 'package:marquee/state/open_flight.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/theme/house.dart';
import 'package:marquee/theme/tokens.dart';

/// A player that answers only what the shell asks of it, and fails loudly on anything else.
/// It has no picture to wait for: `controller` is one of the things it does not have.
class StandInEngine implements PlayerEngine {
  final double? fps;
  StandInEngine({this.fps});

  @override
  bool get isDisposed => false;

  @override
  Future<double?> containerFps() async => fps;

  @override
  PlaybackState get snapshot => const PlaybackState();

  @override
  Stream<PlaybackState> get states => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('a shell test touched the player: ${invocation.memberName}');
}

/// The session as a value the test sets.
class StandInSession extends SessionNotifier {
  final FilmSession? first;
  StandInSession([this.first]);

  @override
  FilmSession? build() => first;

  void show(FilmSession? film) => state = film;
}

/// Settings as a value: no database behind them.
class StandInSettings extends SettingsNotifier {
  final Settings first;
  StandInSettings([this.first = const Settings()]);

  @override
  Future<Settings> build() async => first;

  @override
  Future<void> save(Settings s) async => state = AsyncData(s);
}

/// "The film has drawn its first picture", said by the test.
class StandInFirstPicture extends FirstPictureNotifier {
  @override
  bool build() => false;

  void drawn() => state = true;
}

/// A film that is still getting ready (the countdown's state) unless [started].
FilmSession standInFilm({
  bool started = false,
  double? fps,
  LeaderPhase phase = LeaderPhase.searching,
}) => FilmSession(
  file: const OpenedFile(
    locator: r'D:\Films\The.Third.Man.1949.1080p.BluRay.x264.mkv',
    displayName: 'The.Third.Man.1949.1080p.BluRay.x264.mkv',
    sizeBytes: 1524713318,
  ),
  engine: StandInEngine(fps: fps),
  threading: ThreadingState(phase: phase, phaseStartedAt: DateTime(2026, 10, 17, 21, 30)),
  title: 'The Third Man',
  started: started,
);

/// A room with the house lights and nothing else. Motion is on unless [reducedMotion].
Widget shellRoom(Widget child, {bool reducedMotion = false, bool matinee = false}) {
  final palette = matinee ? Tokens.matinee : Tokens.auditorium;
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: marqueeTheme(palette, matinee: matinee),
    home: House(
      palette: palette,
      matinee: matinee,
      house: const AlwaysStoppedAnimation(1),
      reducedMotion: reducedMotion,
      child: Material(
        type: MaterialType.transparency,
        child: ColoredBox(color: palette.bg, child: child),
      ),
    ),
  );
}
