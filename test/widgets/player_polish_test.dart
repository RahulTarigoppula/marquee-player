// The player's plain-words pieces: the subtitle timing rule with its Earlier / Later buttons,
// the menu's track names, the "Up next" card that only shows the session's countdown, and the
// picture of the touch gestures.
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/theme/house.dart';
import 'package:marquee/theme/tokens.dart';
import 'package:marquee/ui/auditorium/controls/controls_bar.dart';
import 'package:marquee/ui/auditorium/controls/widgets.dart';
import 'package:marquee/ui/auditorium/menu_panel.dart'
    show attachedSubtitleLabel, delayLabel, trackName;
import 'package:marquee/ui/components/film_gate.dart';
import 'package:marquee/ui/components/sync_rule.dart';

Widget room(Widget child) => MaterialApp(
  home: House(
    palette: Tokens.auditorium,
    matinee: false,
    house: const AlwaysStoppedAnimation(1),
    reducedMotion: true,
    child: Scaffold(body: Center(child: child)),
  ),
);

/// A sync rule that keeps its own value, as the session does for the real one.
class _Rule extends StatefulWidget {
  final int start;
  final ValueChanged<int> onValue;
  const _Rule({required this.start, required this.onValue});

  @override
  State<_Rule> createState() => _RuleState();
}

class _RuleState extends State<_Rule> {
  late int _ms = widget.start;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 400,
    child: SyncRule(
      delayMs: _ms,
      onChanged: (v) {
        setState(() => _ms = v);
        widget.onValue(v);
      },
    ),
  );
}

void main() {
  test('says the subtitle delay as a sentence', () {
    expect(syncSentence(0), 'Subtitles are in time with the video.');
    expect(syncSentence(350), 'Subtitles show 0.35 s later.');
    expect(syncSentence(-300), 'Subtitles show 0.30 s earlier.');
    expect(syncSentence(2000), 'Subtitles show 2.00 s later.');
  });

  testWidgets('Earlier and Later move the subtitles one step, Reset puts them back', (t) async {
    var value = 350;
    await t.pumpWidget(room(_Rule(start: 350, onValue: (v) => value = v)));
    expect(find.text('Subtitles show 0.35 s later.'), findsOneWidget);

    await t.tap(find.text('Later'));
    await t.pump();
    expect(value, 400);
    expect(find.text('Subtitles show 0.40 s later.'), findsOneWidget);

    await t.tap(find.text('Earlier'));
    await t.pump();
    await t.tap(find.text('Earlier'));
    await t.pump();
    expect(value, 300);

    await t.tap(find.text('Reset'));
    await t.pump();
    expect(value, 0);
    expect(find.text('Subtitles are in time with the video.'), findsOneWidget);
    // Nothing to reset once the subtitles are back in time.
    expect(find.text('Reset'), findsNothing);
  });

  testWidgets('a held Later keeps stepping, and letting go adds nothing', (t) async {
    var value = 0;
    await t.pumpWidget(room(_Rule(start: 0, onValue: (v) => value = v)));
    final finger = await t.startGesture(t.getCenter(find.text('Later')));
    await t.pump(const Duration(milliseconds: 450)); // past the wait before it repeats
    expect(value, 0);
    await t.pump(const Duration(milliseconds: 130));
    expect(value, 50);
    await t.pump(const Duration(milliseconds: 120));
    expect(value, 100);
    await finger.up();
    await t.pump();
    expect(value, 100);
    // An ordinary tap afterwards is one step again.
    await t.tap(find.text('Later'));
    await t.pump();
    expect(value, 150);
  });

  testWidgets('Later stops at the end of the range', (t) async {
    var value = 2000;
    await t.pumpWidget(room(_Rule(start: 2000, onValue: (v) => value = v)));
    await t.tap(find.text('Later'));
    await t.pump();
    expect(value, 2000);
    await t.tap(find.text('Earlier'));
    await t.pump();
    expect(value, 1950);
  });

  test('names a track by its language in words', () {
    expect(trackName('en', 'Forced', fallback: 'Track 1'), 'English · Forced');
    expect(trackName('ja', null, fallback: 'Track 2'), 'Japanese');
    // A title that only repeats the language is not said twice.
    expect(trackName('en', 'English', fallback: 'Track 3'), 'English');
    expect(trackName(null, 'Commentary', fallback: 'Track 4'), 'Commentary');
    // "Undetermined" is not a language to show; a track with nothing to say gets its number.
    expect(trackName('und', '', fallback: 'Track 5'), 'Track 5');
    expect(attachedSubtitleLabel('en', sidecar: false), 'English · downloaded');
    expect(attachedSubtitleLabel('hi', sidecar: true), 'Hindi · next to the video');
    expect(delayLabel(350), '+0.35 s');
  });

  testWidgets('the Up next card shows the time left and never starts the film itself', (t) async {
    final start = DateTime(2026, 10, 17, 21, 30);
    var now = start;
    var played = 0, cancelled = 0;
    await withClock(Clock(() => now), () async {
      await t.pumpWidget(
        room(
          UpNextCard(
            name: 'Severance S02E04',
            at: start.add(const Duration(seconds: 6)),
            onPlay: () => played++,
            onCancel: () => cancelled++,
          ),
        ),
      );
      expect(find.text('Up next in 6 s'), findsOneWidget);
      expect(find.text('Severance S02E04'), findsOneWidget);

      now = start.add(const Duration(milliseconds: 4200));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Up next in 2 s'), findsOneWidget);

      // Past the moment: the session starts the film, not the card.
      now = start.add(const Duration(seconds: 9));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Up next'), findsOneWidget);
      expect(played, 0);

      await t.tap(find.text('Cancel'));
      expect(cancelled, 1);
      await t.tap(find.text('Play now'));
      expect(played, 1);

      // Drop the card (and its display timer) before the test ends.
      await t.pumpWidget(const SizedBox.shrink());
    });
  });

  testWidgets('the gesture guide lists only what this phone does, and a tap sends it away', (
    t,
  ) async {
    var done = 0;
    await t.pumpWidget(room(GestureGuide(seekStep: 15, onDone: () => done++)));
    expect(find.text('Back 15 s'), findsOneWidget);
    expect(find.text('Forward 15 s'), findsOneWidget);
    expect(find.text('Brightness'), findsOneWidget);
    expect(find.text('Go back or forward'), findsOneWidget);
    // The seek bar's small steps are explained here and nowhere else.
    expect(find.text('On the seek bar: slide up for small steps'), findsOneWidget);
    expect(kFineSeekHint, 'On the seek bar: slide up for small steps');

    await t.tap(find.text('Got it'));
    expect(done, 1);
    // Anywhere else on it does the same.
    await t.tapAt(const Offset(6, 6));
    expect(done, 2);

    await t.pumpWidget(room(GestureGuide(brightness: false, swipeToSeek: false, onDone: () {})));
    expect(find.text('Brightness'), findsNothing);
    expect(find.text('Go back or forward'), findsNothing);
    expect(find.text('Volume'), findsOneWidget);
    expect(find.text('Back 10 s'), findsOneWidget);
  });

  // A phone's play button is in the middle of the picture whatever is either side of it.
  for (final (name, previous, next) in [
    ('neither', false, false),
    ('next only', false, true),
    ('previous only', true, false),
    ('both', true, true),
  ]) {
    testWidgets('the play button is in the middle of the room with $name', (t) async {
      t.view.physicalSize = const Size(640, 360);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        room(
          AuditoriumControls(
            data: ControlsData(
              title: 'Frieren S01E05',
              position: 62,
              duration: 1440,
              playing: true,
              desktop: false,
              hasPrevious: previous,
              hasNext: next,
            ),
            actions: _withNeighbours(),
          ),
        ),
      );
      expect(find.byType(PlayButton), findsOneWidget);
      expect(t.getCenter(find.byType(PlayButton)).dx, closeTo(320, 0.5));
      expect(find.byTooltip('Previous file'), previous ? findsOneWidget : findsNothing);
      expect(find.byTooltip('Next file'), next ? findsOneWidget : findsNothing);
    });
  }

  testWidgets('the captions button counts what was found, until a subtitle is showing', (t) async {
    t.view.physicalSize = const Size(640, 360);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Widget bar({required bool hasSubtitle, bool busy = false}) => room(
      AuditoriumControls(
        data: ControlsData(
          title: 'Frieren S01E05',
          position: 62,
          duration: 1440,
          desktop: false,
          hasSubtitle: hasSubtitle,
          subtitleOffers: 3,
          subtitlesBusy: busy,
        ),
        actions: ControlsActions.none(),
      ),
    );
    await t.pumpWidget(bar(hasSubtitle: false));
    expect(find.byTooltip('Subtitles (S): 3 found online'), findsOneWidget);
    expect(find.descendant(of: find.byType(CtlBadge), matching: find.text('3')), findsOneWidget);

    await t.pumpWidget(bar(hasSubtitle: true));
    expect(find.byTooltip('Subtitles (S)'), findsOneWidget);
    expect(find.descendant(of: find.byType(CtlBadge), matching: find.text('3')), findsNothing);

    // A search still running says so instead of a number.
    await t.pumpWidget(bar(hasSubtitle: false, busy: true));
    expect(find.byTooltip('Subtitles (S): looking for subtitles'), findsOneWidget);
    expect(find.descendant(of: find.byType(CtlBadge), matching: find.text('3')), findsNothing);
  });

  testWidgets('a phone shows its two times at the ends of the seek bar', (t) async {
    t.view.physicalSize = const Size(640, 360);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var toggled = 0;
    await t.pumpWidget(
      room(
        AuditoriumControls(
          data: const ControlsData(
            title: 'Frieren S01E05',
            position: 62,
            duration: 1440,
            desktop: false,
            showRemaining: true,
          ),
          actions: ControlsActions(
            onBack: () {},
            onPlayPause: () {},
            onMute: () {},
            onFullscreen: () {},
            onToggleSync: () {},
            onSeekBy: (_) {},
            onSeek: (_) {},
            onScrub: (_) {},
            onScrubEnd: () {},
            onVolume: (_) {},
            onMenu: (_) {},
            onToggleClock: () => toggled++,
          ),
        ),
      ),
    );
    final gate = t.getRect(find.byType(FilmGate));
    expect(t.getCenter(find.text('1:02')).dx, lessThan(gate.left));
    expect(t.getCenter(find.text('-22:58')).dx, greaterThan(gate.right));
    // The one clock of the desktop bar is not drawn as well.
    expect(find.text('1:02 / -22:58'), findsNothing);
    await t.tap(find.text('-22:58'));
    expect(toggled, 1);
  });

  testWidgets('a double tap washes its side and says the running total', (t) async {
    await t.pumpWidget(room(const SeekWash(forward: true, total: 20)));
    expect(find.text('+20 s'), findsOneWidget);
    await t.pumpWidget(room(const SeekWash(forward: false, total: 30, serial: 1)));
    expect(find.text('-30 s'), findsOneWidget);
  });
}

/// A phone's actions with a previous and a next video to go to.
ControlsActions _withNeighbours() => ControlsActions(
  onBack: () {},
  onPlayPause: () {},
  onMute: () {},
  onFullscreen: () {},
  onToggleSync: () {},
  onSeekBy: (_) {},
  onSeek: (_) {},
  onScrub: (_) {},
  onScrubEnd: () {},
  onVolume: (_) {},
  onMenu: (_) {},
  onPrevious: () {},
  onNext: () {},
);
