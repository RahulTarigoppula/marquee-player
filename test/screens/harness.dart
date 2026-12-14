// Screenshot harness: real fonts, fixed clock, faked providers. Used by screenshots_test.dart
// (tag `screenshot`), which CI renders with `--update-goldens` and publishes to the
// `screenshots` branch — the only way to look at the Flutter UI from a machine that cannot run it.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/db/database.dart';
import 'package:marquee/engine/models/media.dart';
import 'package:marquee/engine/models/settings.dart';
import 'package:marquee/player/thumbnailer.dart' show FrameProbe;
import 'package:marquee/state/library.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/state/thumbnails.dart';
import 'package:marquee/theme/house.dart';
import 'package:marquee/theme/tokens.dart';

import 'fake_frames.dart';

export 'fake_frames.dart' show FilmScene;

const kDesktop = Size(1280, 800);
const kPhone = Size(412, 915);
const kPhoneLandscape = Size(915, 412);

/// 21:30 on a Saturday: night sky, deterministic copy.
final kNight = DateTime(2026, 10, 17, 21, 30);
final kDay = DateTime(2026, 10, 17, 13, 10);

bool _fontsLoaded = false;

Future<void> loadAppFonts() async {
  if (_fontsLoaded) return;
  _fontsLoaded = true;
  const families = {
    'Big Shoulders Display': ['assets/fonts/BigShouldersDisplay-Variable.ttf'],
    'Geist': ['assets/fonts/Geist-Variable.ttf'],
    'Geist Mono': ['assets/fonts/GeistMono-Variable.ttf'],
    'Noto Sans': ['assets/fonts/NotoSans-Regular.ttf', 'assets/fonts/NotoSans-Bold.ttf'],
  };
  for (final MapEntry(key: family, value: files) in families.entries) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(rootBundle.load(f));
    }
    await loader.load();
  }
}

class FakeSettings extends SettingsNotifier {
  final Settings initial;
  FakeSettings([this.initial = const Settings()]);
  @override
  Future<Settings> build() async => initial;
  @override
  Future<void> save(Settings s) async => state = AsyncData(s);
}

/// A small, believable library for the Lobby.
List<LobbyCard> sampleLibrary() {
  final now = DateTime(2026, 10, 17, 21);
  return [
    LobbyCard(
      id: 1,
      locator: '/films/The.Third.Man.1949.1080p.BluRay.x264.mkv',
      displayName: 'The.Third.Man.1949.1080p.BluRay.x264.mkv',
      title: 'The Third Man',
      year: 1949,
      container: 'matroska,webm',
      durationMs: 104 * 60000,
      resumeFraction: 0.42,
      subtitleLanguage: 'en',
      delayMs: 150,
      lastPlayedAt: now,
    ),
    LobbyCard(
      id: 2,
      locator: '/films/Spirited.Away.2001.1080p.mkv',
      displayName: 'Spirited.Away.2001.1080p.mkv',
      title: 'Spirited Away',
      year: 2001,
      container: 'matroska,webm',
      durationMs: 125 * 60000,
      resumeFraction: 0,
      finished: true,
      subtitleLanguage: 'en',
      lastPlayedAt: now.subtract(const Duration(days: 1)),
    ),
    LobbyCard(
      id: 3,
      locator: '/shows/Severance.S02E03.1080p.WEB.h264.mkv',
      displayName: 'Severance.S02E03.1080p.WEB.h264.mkv',
      title: 'Severance',
      container: 'matroska,webm',
      durationMs: 48 * 60000,
      resumeFraction: 0.81,
      subtitleLanguage: 'hi',
      lastPlayedAt: now.subtract(const Duration(days: 2)),
    ),
    LobbyCard(
      id: 4,
      locator: '/films/holiday_2024_beach.mp4',
      displayName: 'holiday_2024_beach.mp4',
      container: 'mov,mp4,m4a,3gp,3g2,mj2',
      durationMs: 6 * 60000,
      resumeFraction: 0,
      lastPlayedAt: now.subtract(const Duration(days: 9)),
    ),
    LobbyCard(
      id: 5,
      locator: '/films/Chungking.Express.1994.720p.mkv',
      displayName: 'Chungking.Express.1994.720p.mkv',
      title: 'Chungking Express',
      year: 1994,
      container: 'matroska,webm',
      durationMs: 102 * 60000,
      resumeFraction: 0.12,
      subtitleLanguage: 'en',
      delayMs: -300,
      lastPlayedAt: now.subtract(const Duration(days: 12)),
    ),
  ];
}

// ───────────────────────────── fake film frames ─────────────────────────────

/// A frame is written as wide as the app's own are (lib/player/thumbnailer.dart), so a card
/// and Home's main picture are as sharp or as soft here as with a real one.
const int _frameWidth = 640, _frameHeight = 360;

/// The picture each played film shows (media ids of [sampleLibrary]; 4 keeps its title card).
/// 1 is the dark frame and 3 the bright one: see [FilmScene].
const Map<int, (FilmScene, int)> _playedScenes = {
  1: (FilmScene.nightStreet, 0), // The Third Man
  2: (FilmScene.valley, 0), // Spirited Away
  3: (FilmScene.office, 3), // Severance, episode 3
  5: (FilmScene.neon, 0), // Chungking Express
};

/// The picture a file in the device library shows. A film has the same picture as its played
/// card, each episode of a show is another take of the same place, and anything else takes
/// the next scene in turn.
(FilmScene, int) _sceneFor(String name, int index) {
  final n = name.toLowerCase();
  final episode = int.tryParse(RegExp(r's\d+e(\d+)').firstMatch(n)?.group(1) ?? '') ?? 0;
  if (n.contains('third.man')) return (FilmScene.nightStreet, 0);
  if (n.contains('spirited')) return (FilmScene.valley, 0);
  if (n.contains('chungking')) return (FilmScene.neon, 0);
  if (n.contains('severance')) return (FilmScene.office, episode);
  if (n.contains('paprika')) return (FilmScene.seaDusk, 0);
  if (n.contains('beach')) return (FilmScene.beach, 0);
  if (n.contains('birthday')) return (FilmScene.lamplit, 0);
  return (FilmScene.values[index % FilmScene.values.length], index);
}

/// Each picture is drawn once per test file, however many tests ask for it.
final Map<(FilmScene, int), Uint8List> _framePngs = {};

/// [scene] as the bytes of a PNG file. Pure Dart, so no engine call is needed to make one.
Uint8List _framePng(FilmScene scene, int seed) => _framePngs.putIfAbsent((scene, seed), () {
  final rgba = filmFrameRgba(scene, _frameWidth, _frameHeight, seed: seed);
  final scanlines = Uint8List((_frameWidth * 3 + 1) * _frameHeight);
  var o = 0;
  for (var y = 0; y < _frameHeight; y++) {
    scanlines[o++] = 0; // filter: none
    for (var x = 0; x < _frameWidth; x++) {
      final i = (y * _frameWidth + x) * 4;
      scanlines[o++] = rgba[i];
      scanlines[o++] = rgba[i + 1];
      scanlines[o++] = rgba[i + 2];
    }
  }
  return _png(_frameWidth, _frameHeight, scanlines);
});

/// Writes stand-in frames for media ids 1, 2, 3 and 5 (4 keeps its title card) into a temp
/// folder, as the Auditorium would. They are pictures, not flat colour (see fake_frames.dart):
/// PNGs named .jpg like the real ones (decoders sniff the bytes).
Directory fakeThumbnails() {
  final dir = Directory.systemTemp.createTempSync('marquee-thumbs');
  for (final MapEntry(key: id, value: (scene, seed)) in _playedScenes.entries) {
    File(thumbnailPath(dir, id)).writeAsBytesSync(_framePng(scene, seed));
  }
  return dir;
}

/// A film's picture as a widget that fills its box, for a room that plays one (the player
/// has no thumbnail file to read: its picture is the video). Drawn and decoded here with real
/// async, so call it BEFORE [shoot]:
///
///     final film = await fakeFilmPicture(t, scene: FilmScene.office);
///     await shoot(t, 'name', Stack(children: [film, controls]));
Future<Widget> fakeFilmPicture(
  WidgetTester tester, {
  FilmScene scene = FilmScene.nightStreet,
  int seed = 0,
  int width = 960,
  int height = 540,
  BoxFit fit = BoxFit.cover,
}) async {
  final image = await tester.runAsync(() {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      filmFrameRgba(scene, width, height, seed: seed),
      width,
      height,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return done.future;
  });
  addTearDown(image!.dispose);
  return SizedBox.expand(
    child: RawImage(image: image, fit: fit, filterQuality: FilterQuality.medium),
  );
}

Uint8List _png(int w, int h, Uint8List scanlines) {
  final out = BytesBuilder()..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String type, List<int> data) {
    final body = Uint8List.fromList([...type.codeUnits, ...data]);
    out
      ..add(_u32(data.length))
      ..add(body)
      ..add(_u32(_crc32(body)));
  }

  chunk('IHDR', [..._u32(w), ..._u32(h), 8, 2, 0, 0, 0]); // 8-bit RGB
  chunk('IDAT', ZLibCodec().encode(scanlines));
  chunk('IEND', const []);
  return out.toBytes();
}

List<int> _u32(int v) => [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];

final List<int> _crcTable = List.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// Scrolls the Lobby until [target] is built and on screen. The grid is lazy: a card below
/// the fold does not exist until the page scrolls to it, so `ensureVisible` alone cannot find it.
Future<void> scrollTo(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(target, 240, scrollable: find.byType(Scrollable).first);
  await tester.ensureVisible(target);
}

/// Decodes every frame in [dir] into the image cache with real async, BEFORE the room is
/// pumped: inside the fake-async test zone a file read never completes, so a card would show
/// its title card forever. Uses the same provider the cards draw ([thumbnailImage]).
///
/// A card decodes its frame at the width it is drawn at, one of a few fixed steps
/// ([kThumbnailDecodeWidths]), and each step is its own entry in the image cache: every one
/// is decoded here, so whatever size a card, a list row or Home's main picture asks for is
/// already there.
Future<void> _precacheFrames(WidgetTester tester, Directory dir) async {
  // Seventeen frames at eight widths is more than the cache's usual 100 MB allows for.
  final cache = PaintingBinding.instance.imageCache;
  if (cache.maximumSizeBytes < _frameCacheBytes) cache.maximumSizeBytes = _frameCacheBytes;
  await tester.runAsync(() async {
    for (final f in dir.listSync().whereType<File>()) {
      for (final width in kThumbnailDecodeWidths) {
        final done = Completer<void>();
        final stream = thumbnailImage(
          f,
          width: width.toDouble(),
          max: kHeroDecodeWidth,
        ).resolve(ImageConfiguration.empty);
        void finish() {
          if (!done.isCompleted) done.complete();
        }

        final listener = ImageStreamListener((_, _) => finish(), onError: (_, _) => finish());
        stream.addListener(listener);
        await done.future.timeout(const Duration(seconds: 10), onTimeout: () {});
        stream.removeListener(listener);
      }
    }
  });
}

const int _frameCacheBytes = 512 << 20;

// ───────────────────────────── the device library ─────────────────────────────

/// The device library as a fixed value: no scan, no permission dialog, no folder picker.
class FakeDeviceLibrary extends DeviceLibraryNotifier {
  final DeviceLibrary initial;
  FakeDeviceLibrary(this.initial);
  @override
  Future<DeviceLibrary> build() async => initial;
  @override
  Future<void> refresh() async {}
  @override
  Future<void> requestAccess() async {}
  @override
  void wentAway() {}
  @override
  void cameBack() {}
  @override
  void applyProbe(String locator, FrameProbe probe) {}
  @override
  Future<void> addLibraryFolder(String path) async {}
  @override
  Future<void> removeLibraryFolder(String path) async {}
  @override
  Future<bool> pickAndAddFolder() async => false;
  @override
  Future<void> forgetResume(LobbyCard card) async {}
}

class FakeLobbyView extends LobbyViewNotifier {
  final LobbyView initial;
  FakeLobbyView(this.initial);
  @override
  Future<LobbyView> build() async => initial;
  @override
  void setTab(LobbyTab tab) =>
      state = AsyncData(LobbyView(tab: tab, allVideos: state.value?.allVideos ?? false));
  @override
  void setAllVideos(bool all) =>
      state = AsyncData(LobbyView(tab: state.value?.tab ?? LobbyTab.home, allVideos: all));
}

/// The frames that "exist" are the `<key>.jpg` files of the frame folder, known from the start.
class FakeLibraryThumbs extends LibraryThumbsNotifier {
  final Set<String> keys;
  FakeLibraryThumbs(this.keys);
  @override
  LibraryThumbs build() => LibraryThumbs(keys, const {}, loaded: true);
}

class _NoThumbRequests implements LibraryThumbRequests {
  const _NoThumbRequests();
  @override
  void request(LibraryItem item) {}
  @override
  void cancel(LibraryItem item) {}
}

/// A believable device library: films, a season of a show, phone clips and downloads. The
/// Windows flavour lives in folders on D: and C:; the Android one in MediaStore. Half of it
/// has been played (see [sampleLibraryHistory]); two arrived this week.
List<LibraryItem> sampleDeviceLibrary({bool android = false}) {
  final now = DateTime(2026, 10, 17, 21);
  const gb = 1024 * 1024 * 1024, mb = 1024 * 1024;
  var id = 100;
  LibraryItem video(
    String windowsFolder,
    String androidFolder,
    String name, {
    required int size,
    int? minutes,
    int? width,
    int? height,
    required int daysAgo,
  }) {
    id++;
    final modified = now.subtract(Duration(days: daysAgo, hours: 3));
    final durationMs = minutes == null ? null : minutes * 60000 + 14000;
    if (!android) {
      return LibraryItem.fromPath(
        '$windowsFolder\\$name',
        sizeBytes: size,
        modifiedAt: modified,
        durationMs: durationMs,
        width: width,
        height: height,
      );
    }
    return LibraryItem(
      locator: 'content://media/external/video/media/$id',
      name: name,
      folderPath: androidFolder,
      folderName: androidFolder.split('/').last,
      sizeBytes: size,
      durationMs: durationMs,
      width: width,
      height: height,
      modifiedAt: modified,
    );
  }

  const films = r'D:\Films', show = r'D:\Shows\Severance';
  const clips = r'C:\Users\me\Videos\Holiday', downloads = r'C:\Users\me\Downloads';
  LibraryItem film(String name, double gigabytes, int minutes, int w, int h, int daysAgo) => video(
    films,
    'Movies',
    name,
    size: (gigabytes * gb).round(),
    minutes: minutes,
    width: w,
    height: h,
    daysAgo: daysAgo,
  );
  return [
    film('The.Third.Man.1949.1080p.BluRay.x264.mkv', 1.9, 104, 1920, 1080, 40),
    film('Spirited.Away.2001.1080p.mkv', 2.3, 125, 1920, 1038, 90),
    film('Chungking.Express.1994.720p.mkv', 1.1, 102, 1280, 720, 61),
    film('Paprika.2006.2160p.UHD.BluRay.x265.mkv', 14.2, 90, 3840, 2160, 2),
    for (var e = 1; e <= 6; e++)
      video(
        show,
        'Movies/Severance',
        'Severance.S02E0$e.1080p.WEB.h264.mkv',
        size: (1.2 * gb).round() + e * 37 * mb,
        minutes: 44 + e * 2,
        width: 1920,
        height: 1080,
        daysAgo: e == 6 ? 1 : 30 - e * 4,
      ),
    video(
      clips,
      'DCIM/Camera',
      'holiday_2024_beach.mp4',
      size: 220 * mb,
      minutes: 6,
      width: 1920,
      height: 1080,
      daysAgo: 120,
    ),
    video(
      clips,
      'DCIM/Camera',
      'birthday cake.mov',
      size: 890 * mb,
      minutes: 2,
      width: 3840,
      height: 2160,
      daysAgo: 12,
    ),
    video(
      downloads,
      'Download',
      'How.To.Splice.Film.720p.WEB-DL.mp4',
      size: 310 * mb,
      minutes: 18,
      width: 1280,
      height: 720,
      daysAgo: 15,
    ),
    // Never probed: no length, no picture size, no frame.
    video(downloads, 'Download', 'screen recording 12 Oct.mp4', size: 48 * mb, daysAgo: 5),
  ];
}

/// The play history that matches [sampleDeviceLibrary] by locator: two films in progress, one
/// watched, and the first three episodes of the season (two watched, the third part-way).
List<LobbyCard> sampleLibraryHistory({bool android = false}) {
  final items = sampleDeviceLibrary(android: android);
  final now = DateTime(2026, 10, 17, 21);
  LibraryItem named(String start) => items.firstWhere((i) => i.name.startsWith(start));
  LobbyCard card(
    int id,
    String start,
    String title, {
    int? year,
    double fraction = 0,
    bool finished = false,
    int daysAgo = 0,
  }) {
    final item = named(start);
    return LobbyCard(
      id: id,
      locator: item.locator,
      displayName: item.name,
      title: title,
      year: year,
      container: 'matroska,webm',
      durationMs: item.durationMs,
      resumeFraction: fraction,
      finished: finished,
      subtitleLanguage: 'en',
      lastPlayedAt: now.subtract(Duration(days: daysAgo)),
    );
  }

  return [
    card(1, 'The.Third.Man', 'The Third Man', year: 1949, fraction: 0.42),
    card(3, 'Severance.S02E03', 'Severance', fraction: 0.81, daysAgo: 1),
    card(2, 'Spirited.Away', 'Spirited Away', year: 2001, finished: true, daysAgo: 2),
    card(6, 'Severance.S02E02', 'Severance', finished: true, daysAgo: 3),
    card(7, 'Severance.S02E01', 'Severance', finished: true, daysAgo: 4),
    card(5, 'Chungking', 'Chungking Express', year: 1994, fraction: 0.12, daysAgo: 12),
  ];
}

/// Writes device-library frames (`<thumbKey>.jpg`) for [items] into [dir], beside the played
/// frames of [fakeThumbnails]. Items without a known length keep their title card, as a file
/// the thumbnailer has not reached yet would.
void fakeLibraryThumbnails(Directory dir, List<LibraryItem> items) {
  for (var i = 0; i < items.length; i++) {
    if (items[i].durationMs == null) continue;
    final (scene, seed) = _sceneFor(items[i].name, i);
    File(libraryThumbPath(dir, thumbKey(items[i]))).writeAsBytesSync(_framePng(scene, seed));
  }
}

// ───────────────────────────── the room ─────────────────────────────

/// Overrides that keep every plugin and the database out of a screenshot. [thumbnails] is the
/// frame folder (see [fakeThumbnails] and [fakeLibraryThumbnails]); an empty temp folder by
/// default. The device library is a fixed value too ([deviceLibrary]; an empty folder library
/// with no folders by default), shown on the tab [lobbyView] names. [deviceLanguages] is what
/// the phone or PC is set to (the language pickers list those right after the chosen ones).
List<Override> screenOverrides({
  List<LobbyCard> library = const [],
  Settings settings = const Settings(),
  Directory? thumbnails,
  DeviceLibrary? deviceLibrary,
  List<String> libraryFolders = const [],
  List<String> librarySuggestions = const [],
  LobbyView lobbyView = const LobbyView(),
  List<String> deviceLanguages = const ['en-US'],
  List<Override> extra = const [],
}) {
  FlutterSecureStorage.setMockInitialValues({});
  final db = MarqueeDatabase(NativeDatabase.memory());
  final thumbs = thumbnails ?? Directory.systemTemp.createTempSync('marquee-thumbs');
  final device = deviceLibrary ?? const DeviceLibrary(source: LibrarySource.folders, scanned: true);
  final frames = {
    for (final f in thumbs.listSync().whereType<File>())
      if (f.path.endsWith('.jpg')) f.uri.pathSegments.last.replaceAll('.jpg', ''),
  };
  return [
    databaseProvider.overrideWithValue(db),
    libraryProvider.overrideWith((ref) => Stream.value(library)),
    settingsProvider.overrideWith(() => FakeSettings(settings)),
    deviceLanguagesProvider.overrideWithValue(deviceLanguages),
    thumbnailDirProvider.overrideWith((ref) async => thumbs),
    librarySourceProvider.overrideWithValue(device.source),
    deviceLibraryProvider.overrideWith(() => FakeDeviceLibrary(device)),
    libraryFoldersProvider.overrideWith((ref) => Stream.value(libraryFolders)),
    librarySuggestionsProvider.overrideWith((ref) async => librarySuggestions),
    lobbyViewProvider.overrideWith(() => FakeLobbyView(lobbyView)),
    libraryThumbDirProvider.overrideWith((ref) async => thumbs),
    libraryThumbsProvider.overrideWith(() => FakeLibraryThumbs(frames)),
    libraryThumbQueueProvider.overrideWithValue(const _NoThumbRequests()),
    ...extra,
  ];
}

/// Wraps [child] the way `HouseLights` does, without the window bar and plugins.
Widget roomFor(Widget child, {bool matinee = false}) {
  final palette = matinee ? Tokens.matinee : Tokens.auditorium;
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: marqueeTheme(palette, matinee: matinee),
    home: House(
      palette: palette,
      matinee: matinee,
      house: const AlwaysStoppedAnimation(1),
      reducedMotion: true,
      child: Material(
        type: MaterialType.transparency,
        child: ColoredBox(color: palette.bg, child: child),
      ),
    ),
  );
}

/// How long a room is given to finish arriving before [shoot]'s `act` runs. The longest
/// one-shot animation is the marquee title's warm-up: 60 ms a letter (capped at 24 letters)
/// plus 320 ms, so 1.76 s. Caught earlier, the title is photographed half lit and reads as
/// dim grey, which is not what anyone ever sees.
const Duration kShotEntrance = Duration(milliseconds: 2000);

/// How long the picture waits after the last change (the room's last frame, or `act`): past
/// every implicit animation in the kit (120 to 480 ms), so a button is never caught on the
/// first frame of a colour tween.
const Duration kShotSettle = Duration(milliseconds: 600);

/// Advances the room by [total] in 100 ms frames. In steps, not one jump: a value that
/// arrives on one frame can start an animation on the next. Never `pumpAndSettle`: some
/// rooms never come to rest (the opening countdown's sweep, an "Up next" count) and it would
/// time out.
Future<void> settleShot(WidgetTester tester, [Duration total = kShotSettle]) async {
  const step = Duration(milliseconds: 100);
  for (var t = Duration.zero; t < total; t += step) {
    await tester.pump(step);
  }
}

/// Renders [child] at [size] and compares it with (or, with --update-goldens, writes)
/// `goldens/<name>.png`. [platform] makes the room believe it runs there (desktop-only hints
/// such as "drag a file here"); [thumbnails] is decoded up front so frames show.
///
/// The picture is taken with real shadows and with every animation at rest (see
/// [kShotEntrance] and [kShotSettle]), so it can be trusted for contrast and elevation. An
/// `act` needs no pump of its own after its last step: [shoot] settles the room after it.
Future<void> shoot(
  WidgetTester tester,
  String name,
  Widget child, {
  Size size = kDesktop,
  DateTime? at,
  List<Override> overrides = const [],
  bool matinee = false,
  TargetPlatform? platform,
  Directory? thumbnails,
  Future<void> Function(WidgetTester tester)? act,
}) async {
  await loadAppFonts();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (thumbnails != null) {
    await _precacheFrames(tester, thumbnails);
    // Decoded now, so the files have done their work: a run of every screenshot would
    // otherwise leave hundreds of megabytes of them in the temp folder.
    addTearDown(() {
      try {
        thumbnails.deleteSync(recursive: true);
      } on FileSystemException {
        // Still open somewhere, or already gone: the system clears its temp folder itself.
      }
    });
  }
  debugDefaultTargetPlatformOverride = platform;
  // flutter_test paints every BoxShadow as a hard-edged solid shape, so each floating panel
  // (a menu, a pill, a sheet) grew a dark "ghost" a few pixels below it. Real shadows for the
  // picture; the flag goes back before the test ends, because the binding checks that it did.
  final shadowsWereDisabled = debugDisableShadows;
  debugDisableShadows = false;
  try {
    await withClock(Clock.fixed(at ?? kNight), () async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: overrides,
          child: RepaintBoundary(
            key: const ValueKey('shot'),
            child: roomFor(child, matinee: matinee),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await settleShot(tester, kShotEntrance);
      if (act != null) await act(tester);
      await settleShot(tester);
      await expectLater(find.byKey(const ValueKey('shot')), matchesGoldenFile('goldens/$name.png'));
    });
    // Drop the tree (and any repeating animation timers) before the test ends.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  } finally {
    debugDisableShadows = shadowsWereDisabled;
    debugDefaultTargetPlatformOverride = null;
  }
}
