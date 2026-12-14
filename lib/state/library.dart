// The device library: every video on the device (Windows: the user's library folders; Android:
// MediaStore), kept beside the play history in the Lobby. The Lobby's first frame never waits
// for it: the last scan is shown at once from a small cache, and a fresh scan runs behind it
// on app start, on refresh, when the folders change and after a minute away.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/database.dart' show MarkUndo, WatchedMark, kLobbyRailLimit;
import '../engine/hash.dart';
import '../engine/library.dart';
import '../engine/models/media.dart';
import '../engine/models/settings.dart';
import '../platform/cloud_files.dart';
import '../platform/files.dart' show OpenedFile, chunkReaderFor;
import '../platform/library_scan.dart';
import '../player/thumbnailer.dart';
import 'notice.dart';
import 'providers.dart';
import 'session.dart';
import 'thumbnails.dart';

export '../engine/library.dart';
export '../platform/library_scan.dart' show VideoAccess;

const _cacheKey = 'library_cache';
const _askedKey = 'library_permission_asked';
const _viewKey = 'lobby_view';

/// Back in the app after this long away: look for new videos.
const Duration kRescanAfterAway = Duration(minutes: 1);

/// "Marked as watched" can be taken back for this long (the notice's Undo).
const Duration kMarkUndoWindow = Duration(seconds: 6);

/// Marking more videos than this that have never been opened says so first: each one is read
/// (two small pieces) to know which film it is, and a slow disk takes a moment.
const int kMarkQuietly = 12;

/// A cache smaller than this (a few hundred videos) is decoded and encoded where it stands:
/// starting an isolate would take longer than the work. Anything larger goes off the UI
/// isolate, where five thousand rows would otherwise cost several frames right after the
/// first one.
const int _inlineCacheChars = 48 * 1024;
const int _inlineCacheRows = 300;

// Top-level and not async on purpose: a closure handed to another isolate takes everything in
// its scope along, and here that is the text (or the rows) and nothing else.
Future<List<LibraryItem>?> _decodeCache(String text) => text.length < _inlineCacheChars
    ? Future.value(decodeLibraryCacheText(text))
    : Isolate.run(() => decodeLibraryCacheText(text), debugName: 'library cache');

Future<String> _encodeCache(List<LibraryItem> items) {
  // Only what the cache keeps crosses over, not a library of twenty thousand.
  final rows = items.length > kLibraryCacheLimit ? items.sublist(0, kLibraryCacheLimit) : items;
  return rows.length < _inlineCacheRows
      ? Future.value(encodeLibraryCacheText(rows))
      : Isolate.run(() => encodeLibraryCacheText(rows), debugName: 'library cache');
}

/// Where the library comes from on this device.
enum LibrarySource {
  /// Folders the user chose (Windows).
  folders,

  /// The system's video collection, behind the video permission (Android).
  mediaStore,
}

/// Overridden in tests to draw the other platform's states.
final librarySourceProvider = Provider<LibrarySource>(
  (ref) => Platform.isAndroid ? LibrarySource.mediaStore : LibrarySource.folders,
);

/// The user's library folders (Windows paths), oldest first.
final libraryFoldersProvider = StreamProvider<List<String>>(
  (ref) => ref.watch(databaseProvider).watchFolders(),
);

/// Videos and Downloads, when they exist and are not library folders yet: the first-run
/// one-tap suggestions.
final librarySuggestionsProvider = FutureProvider<List<String>>((ref) async {
  if (ref.watch(librarySourceProvider) != LibrarySource.folders) return const [];
  final have = {
    for (final f in ref.watch(libraryFoldersProvider).value ?? const <String>[]) f.toLowerCase(),
  };
  return [
    for (final s in await suggestedLibraryFolders())
      if (!have.contains(s.toLowerCase())) s,
  ];
});

class DeviceLibrary {
  final LibrarySource source;
  final List<LibraryItem> items;

  /// Android only; a folder library is always [VideoAccess.granted].
  final VideoAccess access;

  /// The system's permission dialog has been answered with a no: Android may not show it
  /// again, so the Lobby offers the file picker instead of asking twice.
  final bool asked;
  final bool scanning;

  /// A scan (or the cache of an earlier one) has answered: an empty list means "no videos",
  /// not "not looked yet".
  final bool scanned;

  const DeviceLibrary({
    required this.source,
    this.items = const [],
    this.access = VideoAccess.granted,
    this.asked = false,
    this.scanning = false,
    this.scanned = false,
  });

  /// Android, first run: the videos are one system question away, and it has not been asked
  /// (or was never answered with a no). Home's "Show my videos" shows while this is true.
  bool get canAsk => source == LibrarySource.mediaStore && access == VideoAccess.denied && !asked;

  DeviceLibrary copyWith({
    List<LibraryItem>? items,
    VideoAccess? access,
    bool? asked,
    bool? scanning,
    bool? scanned,
  }) => DeviceLibrary(
    source: source,
    items: items ?? this.items,
    access: access ?? this.access,
    asked: asked ?? this.asked,
    scanning: scanning ?? this.scanning,
    scanned: scanned ?? this.scanned,
  );
}

class DeviceLibraryNotifier extends AsyncNotifier<DeviceLibrary> {
  Timer? _first;
  Timer? _probeFlush;
  final _probes = <String, FrameProbe>{};
  int _scanSeq = 0;
  DateTime? _leftAt;

  /// A rescan was due while a film was playing: it runs when the film closes.
  bool _stale = false;

  @override
  Future<DeviceLibrary> build() async {
    final source = ref.watch(librarySourceProvider);
    ref.onDispose(() {
      _first?.cancel();
      _probeFlush?.cancel();
    });
    // Listeners first, before anything is awaited.
    if (source == LibrarySource.folders) {
      // A folder added or removed (here or in Settings) rescans. The first load is not a
      // change: the start-up scan below covers it.
      ref.listen(libraryFoldersProvider, (prev, next) {
        if (prev?.value != null && next.value != null && !_same(prev!.value!, next.value!)) {
          unawaited(refresh());
        }
      });
    }
    ref.listen(sessionProvider.select((s) => s != null), (_, playing) {
      if (!playing && _stale) unawaited(refresh());
    });
    List<LibraryItem>? cached;
    var asked = false;
    try {
      final db = ref.read(databaseProvider);
      final text = await db.readStateText(_cacheKey);
      cached = text == null ? null : await _decodeCache(text);
      asked = await db.readState(_askedKey) == true;
    } on Object {
      cached = null; // an unreadable cache is no cache: the scan below fills the library
    }
    var access = VideoAccess.granted;
    if (source == LibrarySource.mediaStore) {
      try {
        access = await videoPermission();
      } on Object {
        access = VideoAccess.denied;
      }
    }

    // After the frame that shows the cache, never before it.
    _first = Timer(const Duration(milliseconds: 250), () => unawaited(refresh()));
    return DeviceLibrary(
      source: source,
      items: access == VideoAccess.denied ? const [] : (cached ?? const []),
      access: access,
      asked: asked,
      scanning: true,
      scanned: cached != null,
    );
  }

  static bool _same(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Looks again. Never throws: a scan that fails leaves the library as it was. The newest
  /// call wins; an older scan still running is ignored when it lands.
  Future<void> refresh() async {
    final seq = ++_scanSeq;
    _stale = false;
    final DeviceLibrary before;
    try {
      before = await future;
    } on Object {
      return;
    }
    if (seq != _scanSeq || !ref.mounted) return;
    state = AsyncData((state.value ?? before).copyWith(scanning: true));
    List<LibraryItem>? found;
    var access = before.access;
    try {
      if (before.source == LibrarySource.mediaStore) {
        access = await videoPermission();
        found = access == VideoAccess.denied ? const [] : await scanMediaStore();
      } else {
        found = await scanFolders(await ref.read(libraryFoldersProvider.future));
      }
    } on Object {
      found = null;
    }
    if (seq != _scanSeq || !ref.mounted) return;
    final now = state.value ?? before;
    if (found == null) {
      state = AsyncData(now.copyWith(scanning: false, access: access));
      return;
    }
    final items = carryProbes(found, now.items);
    final changed = !sameLibrary(items, now.items);
    // An unchanged scan keeps the SAME list, so nothing downstream regroups or resorts.
    state = AsyncData(
      now.copyWith(
        items: changed ? items : now.items,
        access: access,
        scanning: false,
        scanned: true,
      ),
    );
    if (changed) {
      unawaited(_saveCache(items));
      final thumbs = ref.read(libraryThumbsProvider);
      unawaited(
        ref.read(libraryThumbsProvider.notifier).prune({
          for (final i in items) thumbKey(i),
          // A frame from before 2.3 stays until its video's new one has been made.
          for (final i in items)
            if (!thumbs.has(thumbKey(i))) legacyThumbKey(i),
        }),
      );
    }
  }

  Future<void> _saveCache(List<LibraryItem> items) async {
    try {
      final db = ref.read(databaseProvider);
      await db.writeStateText(_cacheKey, await _encodeCache(items));
    } on Object {
      // The next start-up scans without a head start.
    }
  }

  /// Android: shows the system dialog (when Android still allows one) and scans on a yes.
  Future<void> requestAccess() async {
    final DeviceLibrary before;
    try {
      before = await future;
    } on Object {
      return;
    }
    final access = await requestVideoPermission();
    if (!ref.mounted) return;
    final asked = access == VideoAccess.denied;
    // Refused twice, Android stops showing the question: the button would do nothing at all.
    if (asked && before.asked) {
      ref
          .read(noticeProvider.notifier)
          .show(
            'Android no longer asks. Allow videos for Marquee in Settings, Apps, Marquee, '
            'Permissions.',
            duration: const Duration(seconds: 8),
          );
    }
    state = AsyncData((state.value ?? before).copyWith(access: access, asked: asked));
    try {
      await ref.read(databaseProvider).writeState(_askedKey, asked);
    } on Object {
      // Remembered for this run only.
    }
    if (access != VideoAccess.denied) await refresh();
  }

  /// Home's "Show my videos" on a phone: the Library tab comes to the front at once and the
  /// system's question is asked over it; a yes fills the tab by itself.
  Future<void> showMyVideos() async {
    ref.read(lobbyViewProvider.notifier).setTab(LobbyTab.library);
    await requestAccess();
  }

  /// The app lost the foreground (or the window its focus).
  void wentAway() => _leftAt ??= clock.now();

  /// Back in front: look again after [kRescanAfterAway]. Android re-reads the permission
  /// either way (it may have been changed in the system settings a moment ago).
  void cameBack() {
    final left = _leftAt;
    _leftAt = null;
    final cur = state.value;
    if (left == null || cur == null) return;
    final longAway = clock.now().difference(left) >= kRescanAfterAway;
    if (ref.read(sessionProvider) != null) {
      _stale = _stale || longAway;
      // The scan waits for the film to close. The permission does not: it is one cheap
      // question, and a yes or a no given in the system settings a moment ago would otherwise
      // go unnoticed until the app had been away for a minute with no film open.
      if (cur.source == LibrarySource.mediaStore) unawaited(_recheckAccess(cur.access));
      return;
    }
    if (longAway) {
      unawaited(refresh());
    } else if (cur.source == LibrarySource.mediaStore) {
      unawaited(_recheckAccess(cur.access));
    }
  }

  Future<void> _recheckAccess(VideoAccess had) async {
    final VideoAccess access;
    try {
      access = await videoPermission();
    } on Object {
      return;
    }
    if (!ref.mounted || access == had) return;
    if (ref.read(sessionProvider) == null) {
      await refresh();
      return;
    }
    // A film is playing: say what is true now, and look for the videos when it closes.
    _stale = true;
    final cur = state.value;
    if (cur == null) return;
    state = AsyncData(
      cur.copyWith(access: access, items: access == VideoAccess.denied ? const [] : null),
    );
  }

  /// What the thumbnailer learned about a file (the Windows scan knows names and sizes only).
  /// Batched: frames arrive a few a second, the list should not be rebuilt for each.
  void applyProbe(String locator, FrameProbe probe) {
    if (probe.durationMs == null && probe.width == null && probe.height == null) return;
    _probes[locator] = probe;
    // Each flush re-sorts the list and re-writes the start-up cache on the UI isolate: batch
    // a good many frames' worth, not every three seconds of a long thumbnail run.
    _probeFlush ??= Timer(const Duration(seconds: 20), _flushProbes);
  }

  void _flushProbes() {
    _probeFlush = null;
    final cur = state.value;
    if (cur == null || _probes.isEmpty || !ref.mounted) return;
    final probes = Map.of(_probes);
    _probes.clear();
    final items = [
      for (final i in cur.items)
        switch (probes[i.locator]) {
          final p? => i.withProbe(durationMs: p.durationMs, width: p.width, height: p.height),
          null => i,
        },
    ];
    state = AsyncData((state.value ?? cur).copyWith(items: items));
    unawaited(_saveCache(items));
  }

  // ───────────────────────────── folders (Windows) ─────────────────────────────

  /// Adds a library folder; the scan follows by itself. A folder already in the list (in any
  /// letter case, with or without a trailing slash) is not added twice.
  Future<void> addLibraryFolder(String path) async {
    var clean = path.trim();
    while (clean.length > 3 && (clean.endsWith(r'\') || clean.endsWith('/'))) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (clean.isEmpty) return;
    final db = ref.read(databaseProvider);
    final have = await db.libraryFolders();
    if (have.any((f) => f.toLowerCase() == clean.toLowerCase())) return;
    await db.addFolder(clean);
  }

  Future<void> removeLibraryFolder(String path) => ref.read(databaseProvider).removeFolder(path);

  /// The system folder picker, then [addLibraryFolder]. False when nothing was added.
  Future<bool> pickAndAddFolder() async {
    final path = await pickLibraryFolder();
    if (path == null) return false;
    await addLibraryFolder(path);
    return true;
  }

  /// "Play from the start": forget where [card] stopped, so the film opens at the beginning.
  Future<void> forgetResume(LobbyCard card) async {
    final hash = card.hash;
    if (hash == null) return;
    await ref.read(databaseProvider).saveResume(hash, 0, card.durationMs ?? 0);
  }

  // ───────────────────────────── hidden folders ─────────────────────────────

  /// Puts a folder away: its videos leave the Library's lists (and its search), nothing else
  /// changes. A folder that is open is closed first.
  Future<void> hideFolder(String path) async {
    if (ref.read(libraryBrowseProvider).folder == path) {
      ref.read(libraryBrowseProvider.notifier).closeFolder();
    }
    await ref.read(hiddenFoldersProvider.notifier).hide(path);
  }

  /// Brings a hidden folder back (Settings › Library, and the Undo of [hideFolder]).
  Future<void> showFolder(String path) => ref.read(hiddenFoldersProvider.notifier).show(path);

  // ───────────────────────────── watched, by hand ─────────────────────────────

  /// Marks [items] as watched without playing them, and says so with an Undo. The ones that
  /// already are watched are left alone. Returns how many were marked.
  ///
  /// A video the history has never seen is read first (two 64 KiB pieces, never on the UI
  /// isolate's time) to know which film it is: watched is remembered per film, not per path,
  /// so it survives a move or a rename. One that cannot be read (gone, in the cloud only,
  /// too small to tell apart) is not marked, and the notice says so.
  Future<int> markWatched(List<LibraryItem> items) async {
    final notice = ref.read(noticeProvider.notifier);
    final db = ref.read(databaseProvider);
    final history = ref.read(libraryHistoryProvider);
    final todo = [
      for (final i in items)
        if (!(history[historyKey(i.locator)]?.finished ?? false)) i,
    ];
    if (todo.isEmpty) return 0;
    final unread = todo.where((i) => history[historyKey(i.locator)]?.hash == null).length;
    if (unread > kMarkQuietly) {
      notice.show(
        'Marking ${todo.length} videos as watched…',
        duration: const Duration(minutes: 1),
      );
    }
    final marks = <WatchedMark>[];
    // A few at a time: fast on any disk, and never a burst of fifty open files.
    for (var at = 0; at < todo.length; at += 4) {
      final some = todo.skip(at).take(4);
      final made = await Future.wait([
        for (final i in some) _markFor(i, history[historyKey(i.locator)]),
      ]);
      marks.addAll(made.nonNulls);
    }
    MarkUndo? undo;
    try {
      if (marks.isNotEmpty) undo = await db.markWatched(marks);
    } on Object {
      undo = null;
    }
    if (undo == null) {
      notice.show(
        todo.length == 1
            ? 'That video could not be read, so it was not marked.'
            : 'Those videos could not be read, so none was marked.',
      );
      return 0;
    }
    final n = marks.length;
    _markedNotice(
      n == todo.length
          ? (n == 1 ? 'Marked as watched.' : 'Marked $n videos as watched.')
          : 'Marked $n of ${todo.length} as watched. The rest could not be read.',
      undo,
    );
    return n;
  }

  /// Marks every video of one folder as watched ([markWatched]).
  Future<int> markFolderWatched(String folderPath) =>
      markWatched(inFolder(state.value?.items ?? const <LibraryItem>[], folderPath));

  /// Marks [items] as not watched: watched or stopped part-way, they read as never started.
  /// Says so with an Undo; returns how many films changed.
  Future<int> markUnwatched(List<LibraryItem> items) async {
    final history = ref.read(libraryHistoryProvider);
    final ids = [
      for (final i in items)
        if (history[historyKey(i.locator)] case final c? when c.finished || c.positionMs > 0) c.id,
    ];
    if (ids.isEmpty) return 0;
    final MarkUndo undo;
    try {
      undo = await ref.read(databaseProvider).markUnwatched(ids);
    } on Object {
      return 0;
    }
    if (undo.isEmpty) return 0;
    _markedNotice(
      undo.count == 1 ? 'Marked as not watched.' : 'Marked ${undo.count} videos as not watched.',
      undo,
    );
    return undo.count;
  }

  void _markedNotice(String text, MarkUndo undo) {
    final db = ref.read(databaseProvider);
    ref
        .read(noticeProvider.notifier)
        .show(
          text,
          actionLabel: 'Undo',
          // Nothing to say when it fails: the marks simply stay as they are.
          onAction: () => unawaited(db.undoMarks(undo).then((_) {}, onError: (Object _) {})),
          duration: kMarkUndoWindow,
        );
  }

  Future<WatchedMark?> _markFor(LibraryItem item, LobbyCard? card) async {
    final hash = card?.hash ?? await _fingerprint(item);
    if (hash == null) return null;
    return WatchedMark(
      // The history's own spelling of the path, when it has one: that is the row to find.
      locator: card?.locator ?? item.locator,
      displayName: item.name,
      sizeBytes: item.sizeBytes,
      hash: hash,
      durationMs: item.durationMs ?? card?.durationMs,
      origin: item.locator.startsWith('content://') ? 'contentUri' : 'localPath',
    );
  }

  /// The film's fingerprint, read the way the player reads it when the film is opened. Null
  /// when it cannot be had: the file is gone or locked, is smaller than the fingerprint
  /// needs, or lives in the cloud only (reading it would download the whole film).
  Future<MovieHash?> _fingerprint(LibraryItem item) async {
    try {
      var size = item.sizeBytes;
      if (!item.locator.startsWith('content://')) {
        if (await isCloudOnlyFileOffThread(item.locator)) return null;
        // The size is part of the fingerprint: ask the disk, not a scan that may be stale.
        size = await File(item.locator).length();
      }
      final file = OpenedFile(locator: item.locator, displayName: item.name, sizeBytes: size);
      return await movieHashOf(await chunkReaderFor(file), size).timeout(_fingerprintWithin);
    } on Object {
      return null;
    }
  }

  static const _fingerprintWithin = Duration(seconds: 10);
}

final deviceLibraryProvider = AsyncNotifierProvider<DeviceLibraryNotifier, DeviceLibrary>(
  DeviceLibraryNotifier.new,
);

/// The folder's previous and next video and its first one, for a film that is in the device
/// library; all null when it is not. On Android this is the only way to know a film's
/// neighbours (a content:// URI has no folder to list).
final libraryNeighboursProvider =
    Provider<({String? previous, String? next, String? first}) Function(String locator)>((ref) {
      final items =
          ref.watch(deviceLibraryProvider.select((s) => s.value?.items)) ?? const <LibraryItem>[];
      return (locator) => libraryNeighbours(items, locator);
    });

// ───────────────────────────── play history, joined by locator ─────────────────────────────

/// The marks of EVERY played film, asked for only once the Home rail is full (see
/// [libraryHistoryProvider]). The rail's own stream is the signal to ask again: it speaks
/// whenever a film is played or removed, or a resume point moves. Never an error: without an
/// answer the Library simply shows what the rail knows.
final _olderMarksProvider = FutureProvider<List<LobbyCard>>((ref) async {
  ref.watch(libraryProvider);
  try {
    return await ref.watch(databaseProvider).playedMarks();
  } on Object {
    return const [];
  }
});

/// The videos that were marked as watched in the Library and never played: the Home rail
/// leaves them out (they are not "recently played"), so they are asked for here. Asked again
/// whenever the rail speaks, like [_olderMarksProvider]; never an error.
final _markedOnlyProvider = FutureProvider<List<LobbyCard>>((ref) async {
  ref.watch(libraryProvider);
  try {
    return await ref.watch(databaseProvider).markedOnly();
  } on Object {
    return const [];
  }
});

/// What the database knows about each file that has been played (or marked as watched), by
/// [historyKey]: resume position, watched, the grabbed frame's id.
final libraryHistoryProvider = Provider<Map<String, LobbyCard>>((ref) {
  final cards = ref.watch(libraryProvider).value ?? const <LobbyCard>[];
  // The rail lists the newest [kLobbyRailLimit] films. While it is not full it is the whole
  // history; once it is, the films beyond it would lose their progress line and their tick,
  // so the Library asks for those marks itself (a narrow, unlimited query).
  final older = cards.length < kLobbyRailLimit
      ? const <LobbyCard>[]
      : ref.watch(_olderMarksProvider).value ?? const <LobbyCard>[];
  final marked = ref.watch(_markedOnlyProvider).value ?? const <LobbyCard>[];
  return {
    for (final c in older) historyKey(c.locator): c,
    for (final c in marked) historyKey(c.locator): c,
    // Last, so they win: the rail's cards carry everything, the marks only the progress.
    for (final c in cards) historyKey(c.locator): c,
  };
});

/// Every folder's videos in natural order, by folder path. Worked out once per scan, and only
/// when something asks (a folder's picture does).
final libraryByFolderProvider = Provider<Map<String, List<LibraryItem>>>((ref) {
  final items =
      ref.watch(deviceLibraryProvider.select((s) => s.value?.items)) ?? const <LibraryItem>[];
  return videosByFolder(items);
});

/// What Home offers to watch next: for the film played last, when it is finished, the next
/// video of its folder that is not watched ([HomeNext.hero], else null), and the same for up
/// to [kHomeNextLimit] other folders ([HomeNext.others]). See [homeNextUp] for the rule.
final homeNextProvider = Provider<HomeNext>((ref) {
  final played = ref.watch(libraryProvider).value ?? const <LobbyCard>[];
  // Nothing finished, nothing to offer: the device library is not even asked.
  if (!played.any((c) => c.finished)) return HomeNext.none;
  final items =
      ref.watch(deviceLibraryProvider.select((s) => s.value?.items)) ?? const <LibraryItem>[];
  if (items.isEmpty) return HomeNext.none;
  return homeNextUp(played, items, ref.watch(libraryHistoryProvider));
});

// ───────────────────────────── what the Lobby shows ─────────────────────────────

enum LobbyTab { home, library }

/// The Lobby's remembered choices: the tab, and folders versus all videos.
class LobbyView {
  final LobbyTab tab;
  final bool allVideos;
  const LobbyView({this.tab = LobbyTab.home, this.allVideos = false});
}

class LobbyViewNotifier extends AsyncNotifier<LobbyView> {
  @override
  Future<LobbyView> build() async {
    final deviceVideos = ref.read(librarySourceProvider) == LibrarySource.mediaStore;
    final bool played;
    try {
      final db = ref.read(databaseProvider);
      final v = await db.readState(_viewKey);
      if (v is Map) {
        return LobbyView(
          tab: LobbyTab.values.asNameMap()[v['tab']] ?? LobbyTab.home,
          allVideos: v['allVideos'] == true,
        );
      }
      // Only a phone asks: everywhere else the answer changes nothing.
      played = !deviceVideos || await db.latestPlayed() != null;
    } on Object {
      return const LobbyView(); // defaults
    }
    if (startsOnLibrary(viewStored: false, deviceVideos: deviceVideos, playedBefore: played)) {
      // A new phone: Home has nothing on it yet, and the videos are on the other tab. Written
      // down at once, so the next launch opens where this one was (until another is chosen).
      const first = LobbyView(tab: LobbyTab.library);
      unawaited(
        ref
            .read(databaseProvider)
            .writeState(_viewKey, {'tab': first.tab.name, 'allVideos': first.allVideos})
            .then((_) {}, onError: (Object _) {}),
      );
      return first;
    }
    return const LobbyView();
  }

  void _set(LobbyView v) {
    state = AsyncData(v);
    unawaited(
      ref
          .read(databaseProvider)
          .writeState(_viewKey, {'tab': v.tab.name, 'allVideos': v.allVideos})
          .then((_) {}, onError: (Object _) {}),
    );
  }

  void setTab(LobbyTab tab) {
    final cur = state.value ?? const LobbyView();
    if (cur.tab != tab) _set(LobbyView(tab: tab, allVideos: cur.allVideos));
  }

  void setAllVideos(bool all) {
    final cur = state.value ?? const LobbyView();
    if (cur.allVideos != all) _set(LobbyView(tab: cur.tab, allVideos: all));
  }
}

final lobbyViewProvider = AsyncNotifierProvider<LobbyViewNotifier, LobbyView>(
  LobbyViewNotifier.new,
);

/// Where the Library tab is right now (not remembered across launches): the search text, the
/// folder that is open and which videos show.
class LibraryBrowse {
  final String query;
  final String? folder;
  final LibraryFilter filter;
  const LibraryBrowse({this.query = '', this.folder, this.filter = LibraryFilter.all});
}

class LibraryBrowseNotifier extends Notifier<LibraryBrowse> {
  @override
  LibraryBrowse build() => const LibraryBrowse();

  void setQuery(String q) {
    if (q != state.query) {
      state = LibraryBrowse(query: q, folder: state.folder, filter: state.filter);
    }
  }

  /// Everything, not watched yet, started or new. Kept while folders are opened and closed.
  void setFilter(LibraryFilter filter) {
    if (filter != state.filter) {
      state = LibraryBrowse(query: state.query, folder: state.folder, filter: filter);
    }
  }

  void openFolder(String path) => state = LibraryBrowse(folder: path, filter: state.filter);

  void closeFolder() => state = LibraryBrowse(query: state.query, filter: state.filter);

  /// One step back (Android Back, Esc): out of the search, then out of the filter, then out
  /// of the folder. False when there was nothing to step out of.
  bool back() {
    if (state.query.isNotEmpty) {
      state = LibraryBrowse(folder: state.folder, filter: state.filter);
      return true;
    }
    if (state.filter != LibraryFilter.all) {
      state = LibraryBrowse(folder: state.folder);
      return true;
    }
    if (state.folder != null) {
      state = const LibraryBrowse();
      return true;
    }
    return false;
  }
}

final libraryBrowseProvider = NotifierProvider<LibraryBrowseNotifier, LibraryBrowse>(
  LibraryBrowseNotifier.new,
);

/// True while Back in the Lobby has a step to undo before it may leave the app.
final lobbyCanGoBackProvider = Provider<bool>((ref) {
  final onLibrary = ref.watch(lobbyViewProvider.select((v) => v.value?.tab == LobbyTab.library));
  final browse = ref.watch(libraryBrowseProvider);
  return onLibrary &&
      (browse.folder != null || browse.query.isNotEmpty || browse.filter != LibraryFilter.all);
});

/// The folders the viewer put away from the Library's lists, in the order they were hidden
/// (folder paths as the scan names them; [pathLeaf] gives the name to show). Settings lists
/// them with "Show again".
class HiddenFoldersNotifier extends AsyncNotifier<List<String>> {
  @override
  Future<List<String>> build() async {
    try {
      return await ref.read(databaseProvider).hiddenFolders();
    } on Object {
      return const [];
    }
  }

  void _set(List<String> paths) {
    state = AsyncData(paths);
    unawaited(
      ref.read(databaseProvider).writeHiddenFolders(paths).then((_) {}, onError: (Object _) {}),
    );
  }

  Future<List<String>> _now() async => state.value ?? await future;

  Future<void> hide(String path) async {
    final cur = await _now();
    if (ref.mounted && !cur.contains(path)) _set([...cur, path]);
  }

  Future<void> show(String path) async {
    final cur = await _now();
    if (!ref.mounted || !cur.contains(path)) return;
    _set([
      for (final f in cur)
        if (f != path) f,
    ]);
  }
}

final hiddenFoldersProvider = AsyncNotifierProvider<HiddenFoldersNotifier, List<String>>(
  HiddenFoldersNotifier.new,
);

/// The hidden folders as a plain list (empty until the database has answered): what a
/// screen lists them from.
final hiddenFolderPathsProvider = Provider<List<String>>(
  (ref) => ref.watch(hiddenFoldersProvider).value ?? const <String>[],
);

/// The same as a set, for the listing. The SAME empty set while nothing is hidden, so the
/// answer arriving from the database regroups nothing.
final _hiddenFolderSetProvider = Provider<Set<String>>((ref) {
  final paths = ref.watch(hiddenFoldersProvider).value ?? const <String>[];
  return paths.isEmpty ? const <String>{} : paths.toSet();
});

/// What the Library tab lists, already grouped, filtered and sorted (never in a build method:
/// the library can be thousands of videos).
class LibraryListing {
  /// The folder cards; empty whenever [videos] is what shows.
  final List<LibraryFolder> folders;
  final List<LibraryItem> videos;

  /// The folder that is open, when one is.
  final LibraryFolder? folder;
  final bool showsFolders;

  /// Every video the Library lists (the ones in hidden folders are not counted), before the
  /// search and the filter.
  final int total;
  final String query;

  /// Which videos show ([LibraryBrowse.filter]).
  final LibraryFilter filter;

  /// The videos that pass the filter and the search, and how many there are before either in
  /// the place being looked at (the open folder, or the whole library): the toolbar's count,
  /// `8 of 14 · not watched yet` (see [countText]). While folders show, [shown] counts the
  /// videos inside them that pass.
  final int shown;
  final int of;

  /// How many folders are put away (Settings › Library brings them back): an empty Library
  /// with this above zero is not a device without videos.
  final int hiddenFolders;
  const LibraryListing({
    this.folders = const [],
    this.videos = const [],
    this.folder,
    this.showsFolders = false,
    this.total = 0,
    this.query = '',
    this.filter = LibraryFilter.all,
    this.shown = 0,
    this.of = 0,
    this.hiddenFolders = 0,
  });

  /// The toolbar's count line: `14 videos`, or `8 of 14 · not watched yet` under a filter.
  String get countText => libraryCountText(shown: shown, of: of, filter: filter);
}

final libraryListingProvider = Provider<LibraryListing>((ref) {
  final everything =
      ref.watch(deviceLibraryProvider.select((s) => s.value?.items)) ?? const <LibraryItem>[];
  final hidden = ref.watch(_hiddenFolderSetProvider);
  // Hidden folders leave the lists and the search, and nothing else: their videos still play
  // and still know their neighbours ([libraryNeighboursProvider] reads the whole library).
  final items = hidden.isEmpty ? everything : withoutHiddenFolders(everything, hidden);
  final sort = ref.watch(settingsValueProvider.select((s) => s.librarySort));
  final browse = ref.watch(libraryBrowseProvider);
  final all = ref.watch(lobbyViewProvider.select((v) => v.value?.allVideos ?? false));
  final query = browse.query.trim();
  final filter = browse.filter;
  final folderPath = browse.folder;
  final now = clock.now();
  // Asked only where it is used: a plain list of every video never reads the history.
  Map<String, LobbyCard> history() => ref.watch(libraryHistoryProvider);
  List<LibraryItem> passing(List<LibraryItem> from) =>
      filter == LibraryFilter.all ? from : filterLibrary(from, filter, history(), now: now);
  if (folderPath != null) {
    final inside = inFolder(items, folderPath);
    // The folder vanished in a rescan (or was hidden): fall back to the list it was opened
    // from.
    if (inside.isNotEmpty) {
      final videos = sortLibrary(searchLibrary(passing(inside), query), sort);
      return LibraryListing(
        videos: videos,
        folder: groupFolders(inside, history: history()).first,
        total: items.length,
        query: query,
        filter: filter,
        shown: videos.length,
        of: inside.length,
        hiddenFolders: hidden.length,
      );
    }
  }
  if (query.isNotEmpty || all) {
    final videos = sortLibrary(searchLibrary(passing(items), query), sort);
    return LibraryListing(
      videos: videos,
      total: items.length,
      query: query,
      filter: filter,
      shown: videos.length,
      of: items.length,
      hiddenFolders: hidden.length,
    );
  }
  // Folders keep their own numbers (how many videos, how many watched) under a filter; the
  // filter only decides which folders have something to show.
  var folders = groupFolders(items, sort: sort, history: history());
  var shown = items.length;
  if (filter != LibraryFilter.all) {
    final matching = passing(items);
    final withSome = {for (final i in matching) i.folderPath};
    folders = [
      for (final f in folders)
        if (withSome.contains(f.path)) f,
    ];
    shown = matching.length;
  }
  return LibraryListing(
    folders: folders,
    showsFolders: true,
    total: items.length,
    filter: filter,
    shown: shown,
    of: items.length,
    hiddenFolders: hidden.length,
  );
});

/// What a folder's picture is made of right now (see [folderPictures]).
class FolderPictures {
  /// The folder's first videos that have a frame to draw, four at most, in natural order:
  /// four make a two-by-two picture, fewer a stack behind the first.
  final List<LibraryItem> frames;

  /// The videos to ask frames for ([LibraryThumbRequests.request]) so that there are four.
  final List<LibraryItem> wanted;
  const FolderPictures({this.frames = const [], this.wanted = const []});

  static bool _same(List<LibraryItem> a, List<LibraryItem> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  // By the videos themselves: a frame arriving for some OTHER folder rebuilds nothing here.
  @override
  bool operator ==(Object other) =>
      other is FolderPictures && _same(frames, other.frames) && _same(wanted, other.wanted);

  @override
  int get hashCode => Object.hash(frames.length, wanted.length, frames.firstOrNull?.locator);
}

/// A folder's picture, by folder path: watch it from the folder's card. A video counts as
/// having a frame when the library has one for it (new or from before 2.3) or it was played
/// long enough for the player to keep one.
final folderPicturesProvider = Provider.autoDispose.family<FolderPictures, String>((ref, path) {
  final videos = ref.watch(libraryByFolderProvider.select((m) => m[path]));
  if (videos == null || videos.isEmpty) return const FolderPictures();
  final thumbs = ref.watch(libraryThumbsProvider);
  final history = ref.watch(libraryHistoryProvider);
  final played = ref.watch(thumbnailIndexProvider);
  final pictures = folderPictures(
    videos,
    hasFrame: (i) =>
        thumbs.frameKey(i) != null || played.contains(history[historyKey(i.locator)]?.id),
    mayAsk: (i) => thumbs.wants(thumbKey(i)),
  );
  return FolderPictures(frames: pictures.frames, wanted: pictures.wanted);
});

/// Changes the library's order (kept in Settings).
void setLibrarySort(WidgetRef ref, LibrarySort sort) =>
    unawaited(ref.read(settingsProvider.notifier).edit((s) => s.copyWith(librarySort: sort)));

// ───────────────────────────── frames for unplayed videos ─────────────────────────────

/// Where a card asks for a frame it does not have. Overridden in tests with one that does
/// nothing.
abstract interface class LibraryThumbRequests {
  void request(LibraryItem item);

  /// The card that asked has left the screen: its frame can wait until it is back.
  void cancel(LibraryItem item);
}

/// Windows grabs at most this many frames per run of the app: a huge library fills in over a
/// few sessions instead of keeping the disk busy for an hour.
const int kThumbsPerRun = 400;

/// Windows rests this long between two frames on one grabber: a frame of the UI's own.
const Duration kGrabRest = Duration(milliseconds: 16);

/// The system's thumbnail is asked for this wide on Android (and the Windows grabber makes its
/// frames as wide): sharp on a card at 2x.
const int kLibraryFrameWidth = 640;

/// Frames are made a few at a time ([thumbsAtOnce]), the one asked for last first (it is what
/// is on screen now), and not at all while a film is playing or the app is out of sight. The
/// order and the pace are [ThumbRunner]'s; this is the part that touches the platform.
class LibraryThumbQueue implements LibraryThumbRequests {
  LibraryThumbQueue(this._ref);
  final Ref _ref;

  late final _runner = ThumbRunner<LibraryItem>(
    make: _make,
    atOnce: _atOnce,
    gap: Platform.isWindows ? kGrabRest : Duration.zero,
  );

  /// Every grabber made (Windows: one per frame in hand), and the ones not in use.
  final _grabbers = <FrameGrabber>[];
  final _free = <FrameGrabber>[];
  bool _paused = false;
  bool _disposed = false;
  int _made = 0;

  /// Nothing is written down as "gives no frame" before one frame has been made in this run,
  /// and a run that only fails stops asking (see [ThumbBreaker]).
  final _breaker = ThumbBreaker();

  @override
  void request(LibraryItem item) {
    if (_disposed || _breaker.tripped) return;
    final key = thumbKey(item);
    if (_breaker.holds(key)) return;
    final thumbs = _ref.read(libraryThumbsProvider);
    if (!thumbs.wants(key)) return;
    // A card that still shows its frame from before 2.3 waits behind every card with none.
    _runner.request(key, item, again: thumbs.has(legacyThumbKey(item)));
  }

  @override
  void cancel(LibraryItem item) => _runner.cancel(thumbKey(item));

  /// A film is about to play: start nothing more, and give libmpv back (every grabber; a
  /// frame half made is dropped and asked for again later).
  void pause() {
    _paused = true;
    for (final g in _grabbers) {
      unawaited(g.release());
    }
  }

  void resume() {
    _paused = false;
    _runner.kick();
  }

  /// Back in sight: carry on, unless a film is still playing.
  void kick() => _runner.kick();

  bool get _inSight {
    final s = WidgetsBinding.instance.lifecycleState;
    return s == null || s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;
  }

  int _atOnce() {
    if (_paused || _disposed || !_inSight) return 0;
    return thumbsAtOnce(
      android: _ref.read(librarySourceProvider) == LibrarySource.mediaStore,
      processors: Platform.numberOfProcessors,
    );
  }

  Future<void> _make(String key, LibraryItem item) async {
    if (_disposed) return;
    final source = _ref.read(librarySourceProvider);
    if (_breaker.tripped ||
        (source == LibrarySource.folders && (_made >= kThumbsPerRun || !Platform.isWindows))) {
      _runner.clear();
      return;
    }
    await (source == LibrarySource.mediaStore ? _fromSystem(item, key) : _grab(item, key));
  }

  /// [item]'s frame is on disk under [key]. The grabber is proven: failures held back until
  /// now were the files' own, and are written down. A frame from before 2.3 has been replaced.
  Future<void> _gotFrame(String key, LibraryItem item) async {
    final thumbs = _ref.read(libraryThumbsProvider.notifier);
    for (final held in _breaker.succeeded()) {
      await thumbs.markFailed(held);
    }
    await thumbs.markReady(key);
    await thumbs.dropOld(legacyThumbKey(item));
  }

  /// [key]'s video gave no frame: written down once the grabber is known to work, held in
  /// memory until then.
  Future<void> _noFrame(String key) async {
    if (_breaker.failed(key)) await _ref.read(libraryThumbsProvider.notifier).markFailed(key);
  }

  /// Android: the system already has a thumbnail for every MediaStore video.
  Future<void> _fromSystem(LibraryItem item, String key) async {
    final bytes = await videoThumbnail(item.locator, width: kLibraryFrameWidth);
    if (_disposed) return;
    if (bytes == null) {
      await _noFrame(key);
      return;
    }
    final dir = await _ref.read(libraryThumbDirProvider.future);
    final part = File(libraryThumbPartPath(dir, key));
    await part.writeAsBytes(bytes);
    await part.rename(libraryThumbPath(dir, key));
    await _gotFrame(key, item);
  }

  /// Windows: a hidden player reads a frame out of the file.
  Future<void> _grab(LibraryItem item, String key) async {
    final dir = await _ref.read(libraryThumbDirProvider.future);
    // An online-only cloud file would be downloaded just to draw its card: leave it alone
    // (no "failed" mark either; it gets its frame once it is on this disk). Asked off the UI
    // isolate: on a drive that is asleep, or a NAS that is off, the question itself can take
    // many seconds to come back.
    if (await isCloudOnlyFileOffThread(item.locator)) return;
    // A film may have started while Windows was answering: not now.
    if (_disposed || _paused) return;
    // One grabber per frame in hand: a player decodes one file at a time.
    final FrameGrabber grabber;
    if (_free.isNotEmpty) {
      grabber = _free.removeLast();
    } else {
      _grabbers.add(grabber = FrameGrabber());
    }
    final GrabResult result;
    try {
      result = await grabber.grab(
        item.locator,
        libraryThumbPath(dir, key),
        partPath: libraryThumbPartPath(dir, key),
      );
    } finally {
      _free.add(grabber);
    }
    if (_disposed) return;
    switch (result.outcome) {
      case GrabOutcome.done:
        _made++;
        await _gotFrame(key, item);
        final probe = result.probe;
        if (probe != null) {
          _ref.read(deviceLibraryProvider.notifier).applyProbe(item.locator, probe);
        }
      case GrabOutcome.failed:
        _made++;
        await _noFrame(key);
      case GrabOutcome.aborted:
        break; // asked again the next time its card is built
    }
  }

  void dispose() {
    _disposed = true;
    _runner.clear();
    for (final g in _grabbers) {
      unawaited(g.dispose());
    }
  }
}

final libraryThumbQueueProvider = Provider<LibraryThumbRequests>((ref) {
  final queue = LibraryThumbQueue(ref);
  ref.listen(sessionProvider.select((s) => s != null), (_, playing) {
    if (playing) {
      queue.pause();
    } else {
      queue.resume();
    }
  }, fireImmediately: true);
  // Frames stop while the window is hidden (libmpv's hidden player needs a drawn frame to
  // start); pick the queue up again when it is back.
  final lifecycle = AppLifecycleListener(onResume: queue.kick, onShow: queue.kick);
  ref.onDispose(() {
    lifecycle.dispose();
    queue.dispose();
  });
  return queue;
});
