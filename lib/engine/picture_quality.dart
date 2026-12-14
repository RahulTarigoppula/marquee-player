// What each "Picture quality" step asks of mpv, and when a film that drops frames gives a
// step back.
//
// media_kit switches mpv's quality options off for every player, on a desktop GPU as on a
// phone: bilinear scaling, no dithering, no HDR peak detection. Without dithering a 10-bit film
// is cut to 8 bits in visible bands (skies, fog, dark rooms), which is the cheapest thing to
// put right, so Balanced is the default and Fast is what media_kit left.
//
// Every step names the same switches, so going from any step to any other leaves nothing of
// the old one behind. No interpolation and no display-resample here: frames reach the screen
// through Flutter, and mpv cannot time them to the display.
import 'models/settings.dart';

/// Where the picture is drawn. On Windows mpv scales the picture to the window itself, so the
/// scalers matter; on Android mpv's surface is the film's own size and they do nothing.
enum PicturePlatform { windows, android }

/// The mpv options for [quality] on [platform], in the order to set them.
Map<String, String> pictureQualityOptions(PictureQuality quality, PicturePlatform platform) {
  final windows = platform == PicturePlatform.windows;
  final balanced = quality != PictureQuality.fast;
  final best = quality == PictureQuality.best;
  return {
    // Dithering: one texture read per pixel, and the end of banding on 10-bit films.
    'dither': balanced ? 'fruit' : 'no',
    if (balanced) 'dither-depth': '8',
    if (windows) ...{
      // Two extra passes; `ewa_lanczossharp` reads 16 and more texels per pixel.
      'scale': best ? 'ewa_lanczossharp' : (balanced ? 'spline36' : 'bilinear'),
      'cscale': best ? 'ewa_lanczossharp' : (balanced ? 'spline36' : 'bilinear'),
      'dscale': balanced ? 'mitchell' : 'bilinear',
      'correct-downscaling': balanced ? 'yes' : 'no',
      'linear-downscaling': balanced ? 'yes' : 'no',
      'sigmoid-upscaling': balanced ? 'yes' : 'no',
      'tone-mapping': balanced ? 'bt.2390' : 'auto',
    },
    // The HDR peak measured from the picture, not only read from the file's tags (which are
    // often wrong). It needs compute shaders: on a phone that is asked for at Best only.
    'hdr-compute-peak': (windows ? balanced : best) ? 'yes' : 'no',
    // Debanding softens the banding a low-bitrate encode already has: 4 to 8 reads per pixel.
    'deband': best ? 'yes' : 'no',
    if (best) ...{
      'deband-iterations': windows ? '2' : '1',
      'deband-threshold': '35',
      'deband-range': '20',
      'deband-grain': '5',
    },
  };
}

/// How often the count of dropped frames is read while a film plays.
const Duration kFrameDropEvery = Duration(seconds: 5);

/// More than this many frames dropped…
const int kFrameDropLimit = 12;

/// …over this many readings in a row (two gaps of [kFrameDropEvery]: ten seconds).
const int kFrameDropReadings = 3;

/// Whether a reading of mpv's `frame-drop-count` says anything about this device's speed.
/// Not while the film is paused or filling its buffer, not at any speed but 1×, not right
/// after a jump (frames skipped on the way to it), and not while nobody can see the picture
/// ([seen] false: the screen is off or another app is in front, with the sound playing on).
/// Frames nobody is shown may be dropped wholesale, and a viewer who was only listening
/// must not come back to a lowered picture.
bool frameDropReadingCounts({
  required bool playing,
  required bool buffering,
  required double rate,
  required bool jumped,
  required bool seen,
}) => playing && !buffering && rate == 1.0 && !jumped && seen;

/// The safety net that lets Balanced be the default: feed it mpv's `frame-drop-count` every
/// [kFrameDropEvery]; it says when the device has shown that it cannot keep up.
class FrameDropWatch {
  final _readings = <int>[];

  /// [count] is the counter as read now, or null when the reading means nothing (the film is
  /// paused, plays faster or slower than 1×, has just jumped, or mpv gave no number). True
  /// when more than [kFrameDropLimit] frames were dropped over the last ten seconds of plain
  /// playback: step the quality down one level. The watch then starts again from nothing, so
  /// the lower level gets its own ten seconds.
  bool add(int? count) {
    // A counter that went backwards belongs to a new decoder or output: start again.
    if (count == null || (_readings.isNotEmpty && count < _readings.last)) {
      _readings.clear();
      if (count == null) return false;
    }
    _readings.add(count);
    if (_readings.length > kFrameDropReadings) _readings.removeAt(0);
    if (_readings.length < kFrameDropReadings) return false;
    if (_readings.last - _readings.first <= kFrameDropLimit) return false;
    _readings.clear();
    return true;
  }

  void reset() => _readings.clear();
}
