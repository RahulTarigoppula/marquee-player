// Stand-ins for the Library's screenshots and widget tests: the hidden folders as a plain list
// (no database behind them), and the Lobby with the reader's text size turned up.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:marquee/state/library.dart';
import 'package:marquee/ui/lobby/lobby_screen.dart';

/// The hidden folders as a value the test starts with; hiding and showing change it at once.
class FakeHiddenFolders extends HiddenFoldersNotifier {
  final List<String> first;
  FakeHiddenFolders([this.first = const []]);

  @override
  Future<List<String>> build() async => first;

  @override
  Future<void> hide(String path) async {
    final now = state.value ?? first;
    if (!now.contains(path)) state = AsyncData([...now, path]);
  }

  @override
  Future<void> show(String path) async {
    final now = state.value ?? first;
    state = AsyncData([
      for (final f in now)
        if (f != path) f,
    ]);
  }
}

/// The Lobby at [scale] times the usual text size (the system's "font size" setting).
class ScaledLobby extends StatelessWidget {
  final double scale;
  const ScaledLobby(this.scale, {super.key});

  @override
  Widget build(BuildContext context) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: const LobbyScreen(),
  );
}
