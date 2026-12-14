// The room the picture gives up while something is open beside or under it.
//
// The subtitle panel offers the look and the timing of the subtitle; opened over the lower
// middle of the picture it covered the very line it was changing. So the panel takes a side
// (or, on an upright phone, the room under the picture) and says here how much of the room
// that is: the player lays the picture out in what is left, and the whole frame, with its
// subtitle, stays in sight. The subtitle timing rule over the picture does the same on a
// phone.
//
// Where the panel goes is decided here too ([boothLayout]), from the room's size alone, so
// the panel and the picture can never disagree about it.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// From this width a room that is wider than tall has a side to spare: the panel is a column
/// down the right edge.
const double kBoothSideMinWidth = 720;

/// That column's width.
const double kBoothSideWidth = 380;

/// A room shorter than this is a phone held sideways (the same line the player's menus draw,
/// `kShortRoom`): the panel takes half the width, top to bottom.
const double kBoothShortRoom = 480;

/// The player's top bar: a side panel in a tall room starts under it, so Back and the
/// title's buttons stay in reach.
const double kBoothTopBar = 56;

/// The gap kept between the picture and a sheet under it.
const double kBoothGap = 8;

/// With the keyboard up on a small phone the room under the picture can be too little to
/// type in: the sheet then takes this much (or all there is) and covers part of the picture.
const double _kSheetLeast = 240;

/// Where the subtitle panel sits in a room, and what the picture gives up for it.
@immutable
class BoothLayout {
  /// A column down the right edge; false: a sheet from the bottom edge.
  final bool side;

  /// The column's width, or the widest a sheet may be.
  final double width;

  /// A column's distance from the top of the room.
  final double top;

  /// The most a sheet may take of the room's height.
  final double maxHeight;

  /// What the picture gives up while the panel is open.
  final EdgeInsets inset;

  const BoothLayout({
    required this.side,
    required this.width,
    required this.top,
    required this.maxHeight,
    required this.inset,
  });

  /// The rectangle the panel may fill in a room of [room] (a sheet may be shorter: it is as
  /// tall as what is in it, and grows from the bottom edge).
  Rect panelRect(Size room, {double keyboard = 0}) => side
      ? Rect.fromLTRB(room.width - width, top, room.width, room.height)
      : Rect.fromLTRB(
          (room.width - width) / 2,
          room.height - keyboard - maxHeight,
          (room.width + width) / 2,
          room.height - keyboard,
        );

  /// Where the picture's own room is: [room] less [inset].
  Rect pictureRoom(Size room) => inset.deflateRect(Offset.zero & room);
}

/// The panel's place in a room of [room].
///
/// * A phone held sideways: the right half, top to bottom; the picture keeps the left half.
/// * A room that is wider than tall and at least [kBoothSideMinWidth] wide (a window, a
///   tablet on its side): a [kBoothSideWidth] column under the top bar.
/// * A smaller room that is wider than tall (a small window): the right half, under the bar.
/// * An upright room (a phone, and a tablet held upright, where a column would leave the
///   picture a third of the width): a sheet under the picture. The picture moves to the top of the room
///   ([padTop] is the status bar) and the sheet is never taller than what a 16:9 picture
///   leaves under it, less [kBoothGap].
///
/// [keyboard] is the on-screen keyboard's height: a sheet stands on it.
BoothLayout boothLayout(Size room, {double padTop = 0, double keyboard = 0}) {
  final wide = room.width > room.height;
  if (wide && room.height < kBoothShortRoom) {
    final w = (room.width / 2).floorToDouble();
    return BoothLayout(
      side: true,
      width: w,
      top: 0,
      maxHeight: room.height,
      inset: EdgeInsets.only(right: w),
    );
  }
  if (wide) {
    final w = room.width >= kBoothSideMinWidth ? kBoothSideWidth : (room.width / 2).floorToDouble();
    final top = padTop + kBoothTopBar;
    return BoothLayout(
      side: true,
      width: w,
      top: top,
      maxHeight: room.height - top,
      inset: EdgeInsets.only(right: w),
    );
  }
  final picture = room.width * 9 / 16;
  final free = math.max(room.height - padTop - keyboard, 0.0);
  final under = free - picture - kBoothGap;
  return BoothLayout(
    side: false,
    width: math.min(room.width, 560),
    top: 0,
    maxHeight: math.max(under, math.min(free, _kSheetLeast)),
    inset: EdgeInsets.only(bottom: math.max(room.height - padTop - picture, 0.0)),
  );
}

/// What the picture gives up right now: zero with nothing open, `EdgeInsets.only(right: …)`
/// beside the subtitle panel, `EdgeInsets.only(bottom: …)` above a sheet or the timing rule.
/// The player pads the picture by it (animated); nothing else should write to it but the
/// panel and the rule.
class PictureInsetNotifier extends Notifier<EdgeInsets> {
  EdgeInsets _panel = EdgeInsets.zero;
  EdgeInsets _rule = EdgeInsets.zero;

  @override
  EdgeInsets build() => EdgeInsets.zero;

  /// The subtitle panel's share (zero when it is shut).
  void setPanel(EdgeInsets inset) {
    _panel = inset;
    _publish();
  }

  /// The subtitle timing rule's share (zero when it is shut).
  void setRule(EdgeInsets inset) {
    _rule = inset;
    _publish();
  }

  // The two are never open together for long (opening the panel is a step away from the
  // rule); while they are, each side gives up the larger of the two.
  void _publish() {
    if (!ref.mounted) return;
    final next = EdgeInsets.fromLTRB(
      math.max(_panel.left, _rule.left),
      math.max(_panel.top, _rule.top),
      math.max(_panel.right, _rule.right),
      math.max(_panel.bottom, _rule.bottom),
    );
    if (next != state) state = next;
  }
}

final pictureInsetProvider = NotifierProvider<PictureInsetNotifier, EdgeInsets>(
  PictureInsetNotifier.new,
);
