// The size mpv should draw the picture at (Windows).
//
// media_kit makes mpv's render target the film's own size and lets Flutter stretch it to the
// window with bilinear filtering: a 1080p film on a 4K monitor is soft, a 4K film in a small
// window shimmers and wastes three quarters of the GPU's work, and subtitles on an old 480p
// file are blurred four times over. Asked for the size the picture really has on screen, in
// physical pixels, mpv's own scalers and libass work at the screen's resolution instead.
//
// Pure rules, no Flutter and no mpv: the picture layer calls [outputSize] from its
// `LayoutBuilder` and hands the answer to `PlayerEngine.setOutputSize`, which uses
// [outputSizeState] to see whether media_kit kept it.
import '../engine/playback.dart' show PictureFit;

/// No side of the render target is ever larger than this (a GPU texture limit on old
/// hardware, and more than any screen in use).
const int kOutputMaxSide = 4096;

/// media_kit's software renderer (no GPU, or hardware acceleration switched off) never makes
/// a target larger than this, whatever it is asked for.
const int kSoftwareOutputMaxWidth = 1920;
const int kSoftwareOutputMaxHeight = 1080;

/// A window being dragged asks for a new size on every frame; the texture is made again only
/// once the size has been still for this long (the old one is stretched meanwhile).
const Duration kOutputSizeDebounce = Duration(milliseconds: 150);

/// The size of the picture as shown, in physical pixels: after the fit and before clipping.
/// Null while the room or the film has no size yet.
///
/// * [roomWidth] × [roomHeight]: the space the picture layer has, in logical pixels (the
///   `LayoutBuilder` constraints).
/// * [devicePixelRatio]: `MediaQuery.devicePixelRatioOf(context)`.
/// * [filmWidth] × [filmHeight]: the film's display size as it is shown,
///   `PlaybackState.width` / `height`. media_kit swaps the two whenever mpv's
///   `video-params/rotate` is a quarter turn, and mpv adds the viewer's own turn
///   (`video-rotate`) to the file's there, so a turned picture needs nothing more here. (The
///   Windows playback test writes a NOTE if a libmpv build ever reports otherwise.)
/// * [fit]: `fit` gives the size that fits inside the room; `fill` the size that covers it
///   (the part outside the room is clipped by Flutter, mpv still draws it); `wide`, `classic`
///   and `stretch` the height shown with the film's OWN aspect, because Flutter keeps doing
///   that one-axis stretch itself.
///
/// Both sides are even (video scalers and 4:2:0 chroma like even targets), at least 2 and at
/// most [kOutputMaxSide]; a picture larger than that is scaled down whole, keeping its shape.
({int width, int height})? outputSize({
  required double roomWidth,
  required double roomHeight,
  required double devicePixelRatio,
  required int filmWidth,
  required int filmHeight,
  required PictureFit fit,
}) {
  bool usable(double v) => v.isFinite && v > 0;
  if (!usable(roomWidth) || !usable(roomHeight) || !usable(devicePixelRatio)) return null;
  if (filmWidth <= 0 || filmHeight <= 0) return null;
  final w = roomWidth * devicePixelRatio;
  final h = roomHeight * devicePixelRatio;
  final aspect = filmWidth / filmHeight;
  final double shownHeight;
  switch (fit) {
    case PictureFit.fit:
      shownHeight = w / h > aspect ? h : w / aspect;
    case PictureFit.fill:
      shownHeight = w / h > aspect ? w / aspect : h;
    case PictureFit.wide || PictureFit.classic:
      // The forced shape is fitted inside the room; its height is the picture's height.
      final forced = fit.forcedAspect!;
      shownHeight = w / h > forced ? h : w / forced;
    case PictureFit.stretch:
      shownHeight = h;
  }
  var width = shownHeight * aspect;
  var height = shownHeight;
  final over = (width > height ? width : height) / kOutputMaxSide;
  if (over > 1) {
    width /= over;
    height /= over;
  }
  return (width: _even(width), height: _even(height));
}

int _even(double v) {
  final n = (v / 2).round() * 2;
  return n < 2 ? 2 : (n > kOutputMaxSide ? kOutputMaxSide : n);
}

/// [size] as media_kit's software renderer can make it. That renderer caps the width and the
/// height separately, which bends any picture that is over on one side only; here the picture
/// is brought inside the cap whole.
({int width, int height}) softwareOutputSize(({int width, int height}) size) {
  final over = [
    size.width / kSoftwareOutputMaxWidth,
    size.height / kSoftwareOutputMaxHeight,
  ].reduce((a, b) => a > b ? a : b);
  if (over <= 1) return size;
  final width = _even(size.width / over);
  final height = _even(size.height / over);
  return (
    width: width > kSoftwareOutputMaxWidth ? kSoftwareOutputMaxWidth : width,
    height: height > kSoftwareOutputMaxHeight ? kSoftwareOutputMaxHeight : height,
  );
}

/// What became of a size that was asked for.
enum OutputSizeState {
  /// The render target is the size asked for.
  settled,

  /// It is that size cut down to the software renderer's limit: media_kit is drawing without
  /// the GPU. Ask again with [softwareOutputSize].
  capped,

  /// It is something else: in practice the film's own size, which media_kit sends again by
  /// itself whenever the film's picture changes. Ask again.
  lost,
}

/// How often in a row a size that keeps getting lost is asked for again.
const int kOutputSizeRetries = 3;

/// Compares the render target media_kit reports ([width] × [height]) with the one [wanted].
OutputSizeState outputSizeState({
  required int width,
  required int height,
  required ({int width, int height}) wanted,
}) {
  if (width == wanted.width && height == wanted.height) return OutputSizeState.settled;
  final cappedWidth = wanted.width > kSoftwareOutputMaxWidth
      ? kSoftwareOutputMaxWidth
      : wanted.width;
  final cappedHeight = wanted.height > kSoftwareOutputMaxHeight
      ? kSoftwareOutputMaxHeight
      : wanted.height;
  return width == cappedWidth && height == cappedHeight
      ? OutputSizeState.capped
      : OutputSizeState.lost;
}
