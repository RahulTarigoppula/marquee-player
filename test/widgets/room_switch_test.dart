// How one room gives way to the next (lib/app.dart RoomSwitcher): into the player fast, with
// Home out of the tree before the film's first frames; back to Home in 240 ms.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/app.dart';
import 'package:marquee/state/open_flight.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/session.dart';
import 'package:marquee/theme/tokens.dart';
import 'package:marquee/ui/auditorium/auditorium_screen.dart';
import 'package:marquee/ui/lobby/lobby_screen.dart';
import 'package:marquee/ui/ticket_office/ticket_office_screen.dart';

import '../screens/harness.dart';
import 'shell_fakes.dart';

/// The switcher following the room, as the app shell has it.
class _Rooms extends ConsumerWidget {
  const _Rooms();

  @override
  Widget build(BuildContext context, WidgetRef ref) => RoomSwitcher(room: ref.watch(roomProvider));
}

Future<ProviderContainer> _open(WidgetTester t) async {
  t.view.physicalSize = kDesktop;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: screenOverrides(
        extra: [
          // No film is ever open here: the player's room is empty, as it is for a moment
          // while a real one opens.
          sessionProvider.overrideWith(StandInSession.new),
          firstPictureProvider.overrideWith(StandInFirstPicture.new),
        ],
      ),
      child: roomFor(const _Rooms()),
    ),
  );
  await t.pump(const Duration(milliseconds: 100));
  await t.pump(const Duration(milliseconds: 100));
  return ProviderScope.containerOf(t.element(find.byType(_Rooms)));
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 3));
}

/// Whether tickers run where [room] is (false: its animations are stopped).
bool _ticking(WidgetTester t, Finder room) =>
    TickerMode.getValuesNotifier(t.element(room)).value.enabled;

void main() {
  test('the timings', () {
    expect(kRoomToFilm, const Duration(milliseconds: 160));
    expect(Tokens.durBase, const Duration(milliseconds: 240));
  });

  testWidgets('200 ms after going to the player the Lobby is out of the tree', (t) async {
    final c = await _open(t);
    expect(find.byType(LobbyScreen), findsOneWidget);
    expect(find.byType(AuditoriumScreen), findsNothing);

    c.read(roomProvider.notifier).go(Room.auditorium);
    await t.pump();
    // The player's room is there at once; Home is on its way out above it, standing still.
    expect(find.byType(AuditoriumScreen), findsOneWidget);
    expect(find.byType(LobbyScreen), findsOneWidget);
    expect(_ticking(t, find.byType(LobbyScreen)), isFalse);
    expect(_ticking(t, find.byType(AuditoriumScreen)), isTrue);

    await t.pump(const Duration(milliseconds: 200));
    expect(find.byType(LobbyScreen), findsNothing);
    expect(find.byType(AuditoriumScreen), findsOneWidget);
    await _close(t);
  });

  testWidgets('the film drawing its first picture drops the Lobby at once', (t) async {
    final c = await _open(t);
    c.read(roomProvider.notifier).go(Room.auditorium);
    await t.pump();
    await t.pump(const Duration(milliseconds: 40));
    expect(find.byType(LobbyScreen), findsOneWidget);

    (c.read(firstPictureProvider.notifier) as StandInFirstPicture).drawn();
    await t.pump();
    expect(find.byType(LobbyScreen), findsNothing);
    await _close(t);
  });

  testWidgets('back to Home takes 240 ms', (t) async {
    final c = await _open(t);
    c.read(roomProvider.notifier).go(Room.auditorium);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byType(LobbyScreen), findsNothing);

    c.read(roomProvider.notifier).go(Room.lobby);
    await t.pump();
    expect(find.byType(LobbyScreen), findsOneWidget);
    expect(find.byType(AuditoriumScreen), findsOneWidget);
    await t.pump(const Duration(milliseconds: 200));
    expect(find.byType(AuditoriumScreen), findsOneWidget, reason: 'still fading at 200 ms');
    await t.pump(const Duration(milliseconds: 60));
    expect(find.byType(AuditoriumScreen), findsNothing);
    expect(find.byType(LobbyScreen), findsOneWidget);
    expect(_ticking(t, find.byType(LobbyScreen)), isTrue);
    await _close(t);
  });

  testWidgets('a room keeps its state while it arrives and settles', (t) async {
    final c = await _open(t);
    c.read(roomProvider.notifier).go(Room.ticketOffice);
    await t.pump();
    final arriving = t.state(find.byType(TicketOfficeScreen));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byType(LobbyScreen), findsNothing);
    expect(t.state(find.byType(TicketOfficeScreen)), same(arriving));
    await _close(t);
  });
}
