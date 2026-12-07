// MethodChannel('marquee/display') → DisplayChannel.kt: the phone screen's refresh rate while
// a film plays. Android only; a no-op elsewhere (Windows: changing the desktop's mode is not
// this app's business).
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

const _display = MethodChannel('marquee/display');

class DisplayModeChannel {
  /// An instance member so a test can stand in for a phone.
  bool get supported => Platform.isAndroid;

  /// The refresh rates the screen offers at its present resolution. Empty when it cannot be
  /// asked: nothing is changed then.
  Future<List<double>> rates() async {
    if (!supported) return const [];
    try {
      final list = await _display.invokeListMethod<Object?>('modes');
      return [
        for (final rate in list ?? const <Object?>[])
          if (rate is num) rate.toDouble(),
      ];
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const []; // a build without the channel (widget tests)
    }
  }

  /// Asks the screen for [rate] (one of [rates]); null hands the choice back to the system.
  /// False when the screen has no such mode or refused: the film plays at the rate it had.
  Future<bool> setRefreshRate(double? rate) async {
    if (!supported) return false;
    try {
      return await _display.invokeMethod<bool>('setRefreshRate', {'rate': rate}) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
