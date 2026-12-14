// Frames of films that were never shot, for the screenshot harness. Every card, the hero and
// the player show a film's picture; with a flat gradient standing in for it nobody can judge
// how a title, a scrim or the seek bar sits on a real one. These are drawn here, pixel by
// pixel, from a few rules (a sky, a horizon, a light, layered shapes, a little grain): no
// image files, nothing downloaded, and the same bytes on every run.
//
// Pure Dart on purpose (no Flutter imports): the pictures can be rendered and looked at with
// plain `dart run` on a machine that cannot run the Flutter tests.
import 'dart:math' as math;
import 'dart:typed_data';

/// The pictures there are. [nightStreet] is the dark frame (most of it near black, one small
/// light) and [office] the bright one (most of it near white): chrome has to read on both.
enum FilmScene {
  /// A wet street at night under one lamp, lit windows, a figure walking away.
  nightStreet,

  /// Green hills under a summer sky with clouds and a low sun.
  valley,

  /// A white office: ceiling lights, pale walls, a teal carpet. The bright frame.
  office,

  /// A dark corridor lit by orange and pink neon, shining on the floor.
  neon,

  /// The sun going down into the sea.
  seaDusk,

  /// Pines in mist, ridge behind ridge.
  forest,

  /// Red rock under a hard blue sky.
  canyon,

  /// A beach at noon: pale sand, bright water.
  beach,

  /// A city by day: glass towers and a grey street.
  cityDay,

  /// A room lit by warm lamps.
  lamplit,
}

/// One pixel's colour, each channel 0–255 (not yet clamped).
typedef _Rgb = (double, double, double);

_Rgb _hex(int c) =>
    (((c >> 16) & 0xFF).toDouble(), ((c >> 8) & 0xFF).toDouble(), (c & 0xFF).toDouble());

_Rgb _mix(_Rgb a, _Rgb b, double t) {
  final k = t.clamp(0.0, 1.0);
  return (a.$1 + (b.$1 - a.$1) * k, a.$2 + (b.$2 - a.$2) * k, a.$3 + (b.$3 - a.$3) * k);
}

/// Light adds: [b] at strength [k] on top of [a].
_Rgb _lit(_Rgb a, _Rgb b, double k) => (a.$1 + b.$1 * k, a.$2 + b.$2 * k, a.$3 + b.$3 * k);

_Rgb _dim(_Rgb a, double k) => (a.$1 * k, a.$2 * k, a.$3 * k);

double _smooth(double lo, double hi, double x) {
  final t = ((x - lo) / (hi - lo)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

double _fract(double x) => x - x.floorToDouble();

/// A fixed "random" number in 0..1 for a lattice point: the same on every run and machine.
double _hash(int x, int y, int seed) {
  var n = x * 374761393 + y * 668265263 + seed * 1442695041;
  n = (n ^ (n >> 13)) * 1274126177;
  n ^= n >> 16;
  return (n & 0xFFFFFF) / 0x1000000;
}

/// Smooth noise in 0..1.
double _noise(double x, double y, int seed) {
  final xi = x.floor(), yi = y.floor();
  final fx = x - xi, fy = y - yi;
  final sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy);
  final a = _hash(xi, yi, seed), b = _hash(xi + 1, yi, seed);
  final c = _hash(xi, yi + 1, seed), d = _hash(xi + 1, yi + 1, seed);
  return a + (b - a) * sx + (c - a) * sy + (a - b - c + d) * sx * sy;
}

/// Three octaves of [_noise]: clouds, rock, the outline of a ridge.
double _fbm(double x, double y, int seed) =>
    (_noise(x, y, seed) +
        0.5 * _noise(x * 2, y * 2, seed + 1) +
        0.25 * _noise(x * 4, y * 4, seed + 2)) /
    1.75;

/// Distance from (u, v) to (x, y) in units of the frame's height (the frame is 16:9).
double _far(double u, double v, double x, double y) {
  final dx = (u - x) * 16 / 9, dy = v - y;
  return math.sqrt(dx * dx + dy * dy);
}

// ───────────────────────────── open country ─────────────────────────────

/// Sky, sun, clouds and ridges one behind another; or, with [water], a sea to the horizon.
class _Land {
  final int skyTop, skyLow, sun, haze;
  final double sunX, sunY, horizon, clouds;

  /// Far to near.
  final List<int> ridges;

  /// How jagged the ridge lines are: 1 = rolling hills, 6 = treetops.
  final double rough;
  final int? water;
  const _Land({
    required this.skyTop,
    required this.skyLow,
    required this.sun,
    required this.haze,
    required this.sunX,
    required this.sunY,
    required this.ridges,
    this.horizon = 0.56,
    this.clouds = 0,
    this.rough = 1,
    this.water,
  });

  _Rgb at(double u, double v, int seed) {
    final sunC = _hex(sun);
    var c = _mix(_hex(skyTop), _hex(skyLow), v / horizon);
    if (clouds > 0) {
      final puff = _smooth(0.5, 0.78, _fbm(u * 4 + seed * 1.7, v * 9, seed + 7));
      c = _mix(c, _mix(_hex(0xFFFFFF), sunC, 0.25), puff * clouds * (1 - 0.6 * v / horizon));
    }
    final d = _far(u, v, sunX, sunY);
    c = _lit(c, sunC, math.exp(-d * d * 26) * 0.55);
    if (d < 0.045) c = _lit(c, _hex(0xFFFFFF), _smooth(0.045, 0.036, d)); // the disc itself

    final sea = water;
    if (sea != null && v > horizon) {
      final depth = (v - horizon) / (1 - horizon);
      c = _mix(_mix(_hex(sea), _hex(skyLow), 0.45), _dim(_hex(sea), 0.55), depth);
      // The sun's road on the water: a column that widens toward the viewer, broken by waves.
      final wave =
          0.5 + 0.5 * math.sin(v * 260 / (0.25 + depth) + _noise(u * 30, v * 40, seed) * 5);
      final spread = 0.02 + 0.16 * depth;
      final road = math.exp(-math.pow((u - sunX) / spread, 2).toDouble());
      c = _lit(c, sunC, road * wave * 0.6 * (1 - 0.5 * depth));
      c = _dim(c, 0.92 + 0.16 * _noise(u * 90, v * 300, seed + 3));
    }

    for (var i = 0; i < ridges.length; i++) {
      final nearness = ridges.length == 1 ? 1.0 : i / (ridges.length - 1);
      final line = horizon - 0.07 + nearness * 0.30;
      final reach = 0.13 - nearness * 0.04;
      final shape = _fbm(u * (2.2 + i * 1.3) * rough + seed * 0.61 + i * 5, 0.5, seed + i * 11);
      final top = line - reach * shape;
      if (v <= top) continue;
      var r = _hex(ridges[i]);
      r = _dim(r, 1 - 0.3 * ((v - top) / 0.3).clamp(0.0, 1.0)); // darker toward its foot
      r = _dim(r, 0.9 + 0.2 * _fbm(u * 40, v * 60, seed + 20 + i)); // grass, rock
      r = _mix(r, _hex(haze), 0.5 * (1 - nearness)); // distance fades into the air
      c = r;
    }
    return c;
  }
}

// ───────────────────────────── a street ─────────────────────────────

/// A skyline in two rows over a road, with a street lamp and someone walking away.
class _City {
  final int skyTop, skyLow, far, near, window, ground, lamp;

  /// The share of windows that are lit (night) or catch the sky (day).
  final double lit;
  final bool night;
  const _City({
    required this.skyTop,
    required this.skyLow,
    required this.far,
    required this.near,
    required this.window,
    required this.ground,
    required this.lamp,
    required this.lit,
    required this.night,
  });

  static const double _horizon = 0.66;

  _Rgb _block(_Rgb wall, double u, double v, double top, int column, double cells, int seed) {
    // Windows in a grid, with a margin of wall around each.
    final cx = _fract(u * cells), cy = _fract((v - top) * cells * 1.1);
    final lives = _hash((u * cells).floor(), ((v - top) * cells * 1.1).floor(), seed + column);
    final pane = cx > 0.28 && cx < 0.72 && cy > 0.25 && cy < 0.7;
    if (pane && lives > 1 - lit) return _mix(wall, _hex(window), night ? 0.55 + 0.4 * lives : 0.7);
    return _dim(wall, 0.92 + 0.16 * _noise(u * 200, v * 120, seed));
  }

  _Rgb at(double u, double v, int seed) {
    const lampX = 0.72, lampY = 0.30;
    final lampC = _hex(lamp);
    var c = _mix(_hex(skyTop), _hex(skyLow), v / _horizon);
    if (night) {
      if (v < 0.42 && _hash((u * 640).floor(), (v * 360).floor(), seed + 5) > 0.9975) {
        c = _lit(c, _hex(0xFFFFFF), 0.7);
      }
    } else {
      final puff = _smooth(0.52, 0.8, _fbm(u * 3 + seed, v * 8, seed + 7));
      c = _mix(c, _hex(0xFFFFFF), puff * 0.7 * (1 - v / _horizon));
    }

    if (v < _horizon) {
      final k = (u * 17 + seed * 0.3).floor();
      final top = _horizon - 0.16 - 0.30 * _hash(k, 1, seed);
      if (v > top) c = _mix(_block(_hex(far), u, v, top, k, 95, seed), _hex(skyLow), 0.22);
      final k2 = (u * 6.5 + 0.4 + seed * 0.7).floor();
      final top2 = _horizon - 0.34 - 0.30 * _hash(k2, 2, seed);
      final stands = _hash(k2, 3, seed) > 0.38;
      if (stands && v > top2) c = _block(_hex(near), u, v, top2, k2, 42, seed + 9);
    } else {
      final depth = (v - _horizon) / (1 - _horizon);
      c = _mix(_dim(_hex(ground), 1.25), _dim(_hex(ground), 0.7), depth);
      // Cobbles, wider toward the viewer; and by night the lamp lying on the wet road.
      c = _dim(c, 0.8 + 0.4 * _noise(u * 70 / (0.4 + depth), v * 160 / (0.4 + depth), seed + 2));
      if (night) {
        final streak = math.exp(-math.pow((u - lampX) / (0.03 + 0.07 * depth), 2).toDouble());
        final ripple = 0.55 + 0.45 * _noise(u * 40, v * 220, seed + 4);
        c = _lit(c, lampC, streak * ripple * 0.5 * (1 - 0.6 * depth));
      }
    }

    // The lamp: a post, a lantern and the air it lights.
    final d = _far(u, v, lampX, lampY);
    if ((u - lampX).abs() < 0.0035 && v > lampY && v < _horizon + 0.04) c = _dim(c, 0.25);
    if (night) {
      c = _lit(c, lampC, math.exp(-d * d * 55) * 0.75 + math.exp(-d * 9) * 0.10);
      if (d < 0.022) c = _mix(c, _mix(lampC, _hex(0xFFFFFF), 0.6), _smooth(0.022, 0.012, d));
    } else if (d < 0.018) {
      c = _dim(c, 0.4);
    }

    // Someone walking away down the middle of the road, and their shadow.
    final px = 0.44 + (seed % 5) * 0.012;
    const feet = _horizon + 0.11;
    final body = math.pow((u - px) / 0.011, 2) + math.pow((v - (feet - 0.062)) / 0.062, 2);
    final head = _far(u, v, px, feet - 0.135);
    if (body < 1 || head < 0.014) c = _dim(_hex(near), 0.35);
    final shadow =
        math.pow((u - px + (v - feet) * 0.5) / 0.02, 2) + math.pow((v - feet - 0.05) / 0.055, 2);
    if (shadow < 1 && v > feet) c = _dim(c, 0.55);
    return c;
  }
}

// ───────────────────────────── a room ─────────────────────────────

/// A room in one-point perspective: a far wall, two side walls, a ceiling with lights and a
/// floor. [strip] turns the ceiling lights off and runs bands of coloured light down the
/// walls instead.
class _Room {
  final int ceiling, wall, back, floor, light;
  final int? strip, strip2;
  const _Room({
    required this.ceiling,
    required this.wall,
    required this.back,
    required this.floor,
    required this.light,
    this.strip,
    this.strip2,
  });

  _Rgb at(double u, double v, int seed) {
    const halfW = 0.17, up = 0.16, down = 0.21, eye = 0.46;
    final vx = 0.5 + ((seed % 7) - 3) * 0.022; // each seed stands somewhere else
    final du = u - vx, dv = v - eye;
    final tx = du.abs() / halfW, ty = dv < 0 ? -dv / up : dv / down;
    final t = math.max(tx, ty);
    final neon = strip != null;
    final lightC = _hex(light);
    _Rgb c;
    if (t <= 1) {
      // The far wall, with a door in it: dark in an office, the way out (and bright) in a corridor.
      c = _hex(back);
      final door = du.abs() < 0.042 && dv > -0.045;
      if (door) c = neon ? _mix(c, lightC, 0.9) : _dim(c, 0.62);
      if (neon) c = _lit(c, lightC, 0.25 * math.exp(-du * du * 300));
    } else {
      final depth = 1 / t; // 1 at the far wall, toward 0 beside the viewer
      final across = du / t, height = dv / t; // where on the far wall this line of sight began
      if (tx >= ty) {
        c = _dim(_hex(wall), (du < 0 ? 0.80 : 0.92) + 0.10 * depth);
        if (neon) {
          final a = math.exp(-math.pow((height + 0.06) / 0.022, 2).toDouble());
          final b = math.exp(-math.pow((height - 0.09) / 0.016, 2).toDouble());
          c = _lit(c, _hex(du < 0 ? strip! : (strip2 ?? strip!)), a * 1.1 + b * 0.5);
          c = _lit(c, _hex(du < 0 ? strip! : (strip2 ?? strip!)), 0.10);
        } else if (_fract(depth * 5 + seed * 0.13) < 0.05) {
          c = _dim(c, 0.86); // the joins between wall panels
        }
      } else if (dv < 0) {
        c = _dim(_hex(ceiling), 0.86 + 0.14 * depth);
        if (!neon && across.abs() < 0.085 && _fract(depth * 4.5 + 0.15) < 0.42) {
          c = _mix(c, lightC, 0.95);
        }
      } else {
        c = _dim(_hex(floor), 0.62 + 0.42 * depth);
        if (_fract(depth * 7) < 0.045 || _fract(across * 28 + 0.5) < 0.035) c = _dim(c, 0.88);
        if (neon) {
          // The strips again, upside down in a polished floor.
          final edge = math.pow(across.abs() / halfW, 3).toDouble();
          c = _lit(c, _hex(du < 0 ? strip! : (strip2 ?? strip!)), 0.5 * edge);
          c = _lit(c, lightC, 0.35 * math.exp(-math.pow(across / 0.05, 2).toDouble()) * depth);
        } else {
          c = _lit(c, lightC, 0.10 * math.exp(-math.pow(across / 0.08, 2).toDouble()));
        }
      }
    }
    if (!neon) {
      // Desks in the middle of the floor and someone standing at one of them.
      final desks =
          (du.abs() < 0.085 && dv > 0.13 && dv < 0.20) ||
          ((du.abs() - 0.14).abs() < 0.045 && dv > 0.20 && dv < 0.30);
      if (desks) c = _mix(_dim(_hex(floor), 0.42), _hex(0x202428), 0.5);
      final px = vx + 0.115;
      final body = math.pow((u - px) / 0.013, 2) + math.pow((v - (eye + 0.115)) / 0.075, 2);
      if (body < 1 || _far(u, v, px, eye + 0.02) < 0.017) c = _hex(0x1C2226);
    }
    return c;
  }
}

// ───────────────────────────── the pictures ─────────────────────────────

const _valley = _Land(
  skyTop: 0x4F93D4,
  skyLow: 0xC6E4F4,
  sun: 0xFFF1C9,
  haze: 0xB9D3E6,
  sunX: 0.24,
  sunY: 0.20,
  clouds: 0.85,
  ridges: [0x6F93B5, 0x4E8B4B, 0x2D6A36],
);
const _seaDusk = _Land(
  skyTop: 0x33305E,
  skyLow: 0xF2925A,
  sun: 0xFFD08A,
  haze: 0xC98A72,
  sunX: 0.62,
  sunY: 0.53,
  horizon: 0.58,
  clouds: 0.5,
  ridges: [],
  water: 0x2B3A66,
);
const _forest = _Land(
  skyTop: 0x9FB2B4,
  skyLow: 0xD5DDD8,
  sun: 0xF4F1E2,
  haze: 0xC2CECB,
  sunX: 0.7,
  sunY: 0.16,
  horizon: 0.5,
  rough: 6,
  ridges: [0x5E7C76, 0x3C5F55, 0x24443B, 0x122A24],
);
const _canyon = _Land(
  skyTop: 0x2F6FC0,
  skyLow: 0xA9CFEA,
  sun: 0xFFF6DD,
  haze: 0xD9A98A,
  sunX: 0.8,
  sunY: 0.14,
  rough: 2.4,
  ridges: [0xC98058, 0xB3562F, 0x7A2F1B],
);
const _beach = _Land(
  skyTop: 0x58A8E6,
  skyLow: 0xD8F0FA,
  sun: 0xFFFBE6,
  haze: 0xE6EEF0,
  sunX: 0.5,
  sunY: 0.12,
  horizon: 0.46,
  clouds: 0.4,
  ridges: [0xEAD9B0],
  rough: 0.5,
  water: 0x2FA7C4,
);
const _nightStreet = _City(
  skyTop: 0x05060B,
  skyLow: 0x1A2030,
  far: 0x0E121B,
  near: 0x07080D,
  window: 0xE8C88A,
  ground: 0x0D0D12,
  lamp: 0xF0CF8E,
  lit: 0.16,
  night: true,
);
const _cityDay = _City(
  skyTop: 0x5E9BD6,
  skyLow: 0xCFE3F1,
  far: 0x8FA3B4,
  near: 0x4C5A68,
  window: 0xBFDDF0,
  ground: 0x6B6E73,
  lamp: 0x2A2E33,
  lit: 0.6,
  night: false,
);
const _office = _Room(
  ceiling: 0xE6EBEC,
  wall: 0xF2F5F5,
  back: 0xFAFBFB,
  floor: 0x5E8C86,
  light: 0xFFFFFF,
);
const _neon = _Room(
  ceiling: 0x0B1512,
  wall: 0x12261F,
  back: 0x0E1B17,
  floor: 0x0A1210,
  light: 0xC8FFE0,
  strip: 0xFF7A59,
  strip2: 0xFF4FA3,
);
const _lamplit = _Room(
  ceiling: 0x4A3424,
  wall: 0x8A6242,
  back: 0xA87C54,
  floor: 0x3A2618,
  light: 0xFFD9A0,
);

_Rgb _sceneAt(FilmScene scene, double u, double v, int seed) => switch (scene) {
  FilmScene.nightStreet => _nightStreet.at(u, v, seed),
  FilmScene.valley => _valley.at(u, v, seed),
  FilmScene.office => _office.at(u, v, seed),
  FilmScene.neon => _neon.at(u, v, seed),
  FilmScene.seaDusk => _seaDusk.at(u, v, seed),
  FilmScene.forest => _forest.at(u, v, seed),
  FilmScene.canyon => _canyon.at(u, v, seed),
  FilmScene.beach => _beach.at(u, v, seed),
  FilmScene.cityDay => _cityDay.at(u, v, seed),
  FilmScene.lamplit => _lamplit.at(u, v, seed),
};

/// [scene] as [width] × [height] pixels, four bytes each (red, green, blue, 255), row by row.
/// [seed] gives another take of the same place (the next episode: the camera has moved, the
/// hills are other hills). The lens darkens the corners a little and the film has grain, as
/// a real frame does.
Uint8List filmFrameRgba(FilmScene scene, int width, int height, {int seed = 0}) {
  final out = Uint8List(width * height * 4);
  var i = 0;
  for (var y = 0; y < height; y++) {
    final v = (y + 0.5) / height;
    for (var x = 0; x < width; x++) {
      final u = (x + 0.5) / width;
      var (r, g, b) = _sceneAt(scene, u, v, seed);
      final dx = u - 0.5, dy = v - 0.5;
      final lens = 1 - 0.5 * (dx * dx + dy * dy);
      final grain = (_hash(x, y, seed + 99) - 0.5) * 7;
      r = r * lens + grain;
      g = g * lens + grain;
      b = b * lens + grain;
      out[i++] = r.round().clamp(0, 255);
      out[i++] = g.round().clamp(0, 255);
      out[i++] = b.round().clamp(0, 255);
      out[i++] = 255;
    }
  }
  return out;
}

/// The mean brightness of a frame from [filmFrameRgba], 0 (black) to 1 (white).
double frameBrightness(Uint8List rgba) {
  var sum = 0.0;
  for (var i = 0; i < rgba.length; i += 4) {
    sum += 0.2126 * rgba[i] + 0.7152 * rgba[i + 1] + 0.0722 * rgba[i + 2];
  }
  return sum / (rgba.length / 4) / 255;
}
