// The device library's rules: what a scanned video is, how videos group into folders, the four
// sort orders, the search match, the "show" filters (not watched yet, started, new), a folder's
// neighbours (next / previous episode) and the next one not watched, hidden folders, what
// counts as "new", the start-up cache, and how frames are chosen and queued. Pure Dart: the
// scanners (lib/platform/library_scan.dart) make the items, the Lobby draws them.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'filename.dart';
import 'models/media.dart';
import 'models/settings.dart';
import 'models/subtitles.dart';
import 'playback.dart';

/// One video found on the device. [locator] is a Windows path or an Android MediaStore
/// content:// URI; [folderPath] is only a grouping key (a path, or MediaStore's RELATIVE_PATH).
class LibraryItem {
  final String locator;

  /// The file name, extension included (the filename parser's input).
  final String name;
  final String folderPath;
  final String folderName;
  final int sizeBytes;
  final int? durationMs;
  final int? width, height;

  /// When the file last changed (for a download: when it arrived). "Newest first" and the NEW
  /// mark both read it.
  final DateTime modifiedAt;

  const LibraryItem({
    required this.locator,
    required this.name,
    required this.folderPath,
    required this.folderName,
    required this.sizeBytes,
    this.durationMs,
    this.width,
    this.height,
    required this.modifiedAt,
  });

  /// A filesystem path as an item: the folder is the parent, named by its last segment
  /// (`D:` for a drive root).
  factory LibraryItem.fromPath(
    String path, {
    required int sizeBytes,
    required DateTime modifiedAt,
    int? durationMs,
    int? width,
    int? height,
  }) {
    final cut = math.max(path.lastIndexOf(r'\'), path.lastIndexOf('/'));
    final parent = cut <= 0 ? '' : path.substring(0, cut);
    final parts = parent.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty);
    return LibraryItem(
      locator: path,
      name: path.substring(cut + 1),
      folderPath: parent,
      folderName: parts.isEmpty ? parent : parts.last,
      sizeBytes: sizeBytes,
      durationMs: durationMs,
      width: width,
      height: height,
      modifiedAt: modifiedAt,
    );
  }

  /// What a probe learned (the Windows scan only stats files; the thumbnailer fills these in).
  LibraryItem withProbe({int? durationMs, int? width, int? height}) => LibraryItem(
    locator: locator,
    name: name,
    folderPath: folderPath,
    folderName: folderName,
    sizeBytes: sizeBytes,
    durationMs: durationMs ?? this.durationMs,
    width: width ?? this.width,
    height: height ?? this.height,
    modifiedAt: modifiedAt,
  );

  /// The same bytes as [other]: same place, size and change time.
  bool sameFileAs(LibraryItem other) =>
      locator == other.locator && sizeBytes == other.sizeBytes && modifiedAt == other.modifiedAt;

  /// A compact row for the start-up cache (thousands of these are stored as one JSON value).
  List<Object?> toRow() => [
    locator,
    name,
    folderPath,
    folderName,
    sizeBytes,
    durationMs,
    width,
    height,
    modifiedAt.millisecondsSinceEpoch,
  ];

  /// Null for anything that is not a row [toRow] wrote.
  static LibraryItem? fromRow(Object? row) {
    if (row is! List || row.length < 9) return null;
    final [locator, name, folderPath, folderName, size, duration, width, height, modified, ...] =
        row;
    if (locator is! String || name is! String || folderPath is! String || folderName is! String) {
      return null;
    }
    if (size is! num || modified is! num) return null;
    return LibraryItem(
      locator: locator,
      name: name,
      folderPath: folderPath,
      folderName: folderName,
      sizeBytes: size.toInt(),
      durationMs: duration is num ? duration.toInt() : null,
      width: width is num ? width.toInt() : null,
      height: height is num ? height.toInt() : null,
      modifiedAt: DateTime.fromMillisecondsSinceEpoch(modified.toInt()),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LibraryItem &&
      other.locator == locator &&
      other.name == name &&
      other.folderPath == folderPath &&
      other.folderName == folderName &&
      other.sizeBytes == sizeBytes &&
      other.durationMs == durationMs &&
      other.width == width &&
      other.height == height &&
      other.modifiedAt == modifiedAt;

  @override
  int get hashCode => Object.hash(locator, sizeBytes, durationMs, width, height, modifiedAt);
}

// ───────────────────────────── the start-up cache ─────────────────────────────

const int _cacheVersion = 1;

/// The cache holds at most this many videos: enough for an instant first screen, small enough
/// to encode and decode without a visible pause. A larger library fills in when the scan lands.
const int kLibraryCacheLimit = 5000;

Map<String, Object?> encodeLibraryCache(
  List<LibraryItem> items, {
  int limit = kLibraryCacheLimit,
}) => {
  'v': _cacheVersion,
  'items': [for (final i in items.take(limit)) i.toRow()],
};

/// The cached items, or null when there is no cache (or one from a format this build does not
/// know). Rows that do not read are skipped.
List<LibraryItem>? decodeLibraryCache(Object? json) {
  if (json is! Map || json['v'] != _cacheVersion) return null;
  final rows = json['items'];
  if (rows is! List) return null;
  return [for (final r in rows) ?LibraryItem.fromRow(r)];
}

/// The cache as the text that is stored. With [decodeLibraryCacheText] it is everything the
/// cache costs, in two plain functions of plain values, so the app can run either off the UI
/// isolate: thousands of rows take longer to encode or decode than a frame lasts.
String encodeLibraryCacheText(List<LibraryItem> items, {int limit = kLibraryCacheLimit}) =>
    jsonEncode(encodeLibraryCache(items, limit: limit));

/// The items in stored cache [text]; null when it is not a cache this build can read.
List<LibraryItem>? decodeLibraryCacheText(String text) {
  try {
    return decodeLibraryCache(jsonDecode(text));
  } on FormatException {
    return null;
  }
}

/// A fresh scan that only knows names and sizes keeps what was already learned about the same
/// file (duration, picture size), so a rescan never blanks the badges.
List<LibraryItem> carryProbes(List<LibraryItem> fresh, List<LibraryItem> known) {
  if (known.isEmpty) return fresh;
  final byLocator = {for (final k in known) k.locator: k};
  return [
    for (final f in fresh)
      switch (byLocator[f.locator]) {
        final k? when k.sameFileAs(f) => f.withProbe(
          durationMs: f.durationMs ?? k.durationMs,
          width: f.width ?? k.width,
          height: f.height ?? k.height,
        ),
        _ => f,
      },
  ];
}

/// True when two scans found the same files with the same details, in any order.
bool sameLibrary(List<LibraryItem> a, List<LibraryItem> b) {
  if (a.length != b.length) return false;
  final byLocator = {for (final i in a) i.locator: i};
  return b.every((i) => byLocator[i.locator] == i);
}

// ───────────────────────────── order ─────────────────────────────

/// What sorting and searching ask of an item's name, worked out once per item instead of once
/// per comparison (a sort) or once per keystroke (a search): on a library of thousands that
/// is the difference between a frozen window and an instant list.
class _ItemKeys {
  _ItemKeys(this._item) : name = naturalKey(_item.name);
  final LibraryItem _item;
  final NaturalKey name;
  String? _hay;
  String? _squashed;
  String? _history;
  String? _thumb;

  /// The item's [historyKey]: asked for every video of a folder each time the history moves.
  String get history => _history ??= historyKey(_item.locator);

  /// The item's [thumbKey]: asked by every card and every folder picture.
  String get thumb => _thumb ??= urlResumeKey(
    '$_thumbGeneration|${_item.locator}|${_item.sizeBytes}|'
    '${_item.modifiedAt.millisecondsSinceEpoch}',
  ).value;

  /// The file and folder name as the search reads them (see [searchFold]).
  String get hay => _hay ??= searchFold('${_item.name} ${_item.folderName}');

  /// [hay] with the spaces taken out, for a query typed as one word.
  String get squashed => _squashed ??= hay.replaceAll(' ', '');
}

/// Kept beside the items, not in them: an item stays a small constant value, and its keys go
/// when it does (a rescan that replaces the list drops the old keys with it).
final _itemKeys = Expando<_ItemKeys>('library item keys');

_ItemKeys _keysOf(LibraryItem item) => _itemKeys[item] ??= _ItemKeys(item);

int _byName(LibraryItem a, LibraryItem b) {
  if (identical(a, b)) return 0;
  final c = _keysOf(a).name.compareTo(_keysOf(b).name);
  return c != 0 ? c : a.locator.compareTo(b.locator);
}

/// [items] in the chosen order (a new list). Ties fall back to the natural name order, and
/// videos of unknown length sort after every known one under "Longest first".
List<LibraryItem> sortLibrary(Iterable<LibraryItem> items, LibrarySort sort) {
  int then(int c, LibraryItem a, LibraryItem b) => c != 0 ? c : _byName(a, b);
  List<LibraryItem> by(int Function(LibraryItem a, LibraryItem b) order) => [...items]..sort(order);
  switch (sort) {
    case LibrarySort.name:
      // The default order, and the one where every comparison reads the names: each item's
      // key is looked up once here, not twice per comparison.
      final keyed = [for (final i in items) (key: _keysOf(i).name, item: i)]
        ..sort((a, b) {
          final c = a.key.compareTo(b.key);
          return c != 0 ? c : a.item.locator.compareTo(b.item.locator);
        });
      return [for (final k in keyed) k.item];
    case LibrarySort.newest:
      return by((a, b) => then(b.modifiedAt.compareTo(a.modifiedAt), a, b));
    case LibrarySort.largest:
      return by((a, b) => then(b.sizeBytes.compareTo(a.sizeBytes), a, b));
    case LibrarySort.longest:
      return by((a, b) => then((b.durationMs ?? -1).compareTo(a.durationMs ?? -1), a, b));
  }
}

// ───────────────────────────── folders ─────────────────────────────

/// A folder of the library, as its card shows it.
class LibraryFolder {
  final String path;
  final String name;
  final int count;
  final int totalBytes;

  /// The sum of the known lengths (0 when none is known).
  final int totalDurationMs;

  /// The most recently changed video: its frame is the folder's picture.
  final LibraryItem newest;

  /// How many of its videos are watched (0 when the history was not asked: see
  /// [groupFolders]).
  final int watched;

  /// Its first videos in natural order, [kFolderPictures] at most: what the folder's picture
  /// is made of.
  final List<LibraryItem> first;
  const LibraryFolder({
    required this.path,
    required this.name,
    required this.count,
    required this.totalBytes,
    required this.totalDurationMs,
    required this.newest,
    this.watched = 0,
    this.first = const [],
  });

  DateTime get newestAt => newest.modifiedAt;
}

/// A folder's picture is made of this many frames (two by two).
const int kFolderPictures = 4;

/// The first [count] of [videos] in natural order, without sorting them all: a folder of a
/// thousand clips is read once.
List<LibraryItem> _firstByName(List<LibraryItem> videos, int count) {
  final first = <LibraryItem>[];
  for (final v in videos) {
    var at = first.length;
    while (at > 0 && _byName(v, first[at - 1]) < 0) {
      at--;
    }
    if (at >= count) continue;
    first.insert(at, v);
    if (first.length > count) first.removeLast();
  }
  return first;
}

/// Groups [items] by folder and orders the folders by [sort] (name: natural order; newest: the
/// latest video; largest: total size; longest: total length). With a [history] (the played
/// films by [historyKey]) each folder also says how many of its videos are watched.
List<LibraryFolder> groupFolders(
  Iterable<LibraryItem> items, {
  LibrarySort sort = LibrarySort.name,
  Map<String, LobbyCard>? history,
}) {
  final groups = <String, List<LibraryItem>>{};
  for (final i in items) {
    (groups[i.folderPath] ??= []).add(i);
  }
  final folders = [
    for (final MapEntry(key: path, value: videos) in groups.entries)
      LibraryFolder(
        path: path,
        name: videos.first.folderName,
        count: videos.length,
        totalBytes: videos.fold(0, (sum, v) => sum + v.sizeBytes),
        totalDurationMs: videos.fold(0, (sum, v) => sum + (v.durationMs ?? 0)),
        newest: videos.reduce(
          (a, b) =>
              b.modifiedAt.isAfter(a.modifiedAt) ||
                  (b.modifiedAt == a.modifiedAt && _byName(b, a) < 0)
              ? b
              : a,
        ),
        watched: history == null || history.isEmpty ? 0 : watchedCount(videos, history),
        first: _firstByName(videos, kFolderPictures),
      ),
  ];
  // Each folder's name is cut up once, not once per comparison.
  final keys = {for (final f in folders) f: naturalKey(f.name)};
  int byName(LibraryFolder a, LibraryFolder b) {
    final c = keys[a]!.compareTo(keys[b]!);
    return c != 0 ? c : a.path.compareTo(b.path);
  }

  int then(int c, LibraryFolder a, LibraryFolder b) => c != 0 ? c : byName(a, b);
  return folders..sort(
    (a, b) => switch (sort) {
      LibrarySort.name => byName(a, b),
      LibrarySort.newest => then(b.newestAt.compareTo(a.newestAt), a, b),
      LibrarySort.largest => then(b.totalBytes.compareTo(a.totalBytes), a, b),
      LibrarySort.longest => then(b.totalDurationMs.compareTo(a.totalDurationMs), a, b),
    },
  );
}

/// The videos of one folder.
List<LibraryItem> inFolder(Iterable<LibraryItem> items, String folderPath) => [
  for (final i in items)
    if (i.folderPath == folderPath) i,
];

/// The videos either side of [locator] in its own folder, in natural order, and the folder's
/// first video (where "repeat the folder" starts again). All null when [locator] is not in the
/// library.
({String? previous, String? next, String? first}) libraryNeighbours(
  List<LibraryItem> items,
  String locator,
) {
  final current = items.where((i) => i.locator == locator).firstOrNull;
  if (current == null) return (previous: null, next: null, first: null);
  final folder = inFolder(items, current.folderPath)..sort(_byName);
  final at = folder.indexWhere((i) => i.locator == locator);
  return (
    previous: at > 0 ? folder[at - 1].locator : null,
    next: at < folder.length - 1 ? folder[at + 1].locator : null,
    first: folder.first.locator,
  );
}

/// Every folder's videos in natural order, by folder path: asked once per scan by whatever
/// walks folders (the next episode on Home, a folder's picture), instead of a pass over the
/// whole library per folder.
Map<String, List<LibraryItem>> videosByFolder(Iterable<LibraryItem> items) {
  final groups = <String, List<LibraryItem>>{};
  for (final i in items) {
    (groups[i.folderPath] ??= []).add(i);
  }
  for (final videos in groups.values) {
    videos.sort(_byName);
  }
  return groups;
}

// ───────────────────────────── watched, started, new ─────────────────────────────

/// How the play history names a file: Windows paths compare without case; a content:// URI
/// (or any other address) is exact.
String historyKey(String locator) => locator.contains('://') ? locator : locator.toLowerCase();

/// What the history knows about [item], if it was ever played or marked.
LobbyCard? _known(LibraryItem item, Map<String, LobbyCard> history) =>
    history.isEmpty ? null : history[_keysOf(item).history];

/// Which videos the Library shows.
enum LibraryFilter {
  all('Everything', ''),

  /// Not finished: never opened, or stopped part-way.
  unwatched('Not watched yet', 'not watched yet'),

  /// Stopped part-way (what "Resume" would pick up).
  started('Started', 'started'),

  /// Arrived this week and never played (the NEW mark).
  fresh('New', 'new');

  const LibraryFilter(this.label, this.said);

  /// The menu line.
  final String label;

  /// The same, as it reads after a count (`8 of 14 · not watched yet`).
  final String said;
}

/// Whether [filter] shows [item]. [history] is the played films by [historyKey].
bool matchesFilter(
  LibraryItem item,
  LibraryFilter filter,
  Map<String, LobbyCard> history, {
  required DateTime now,
}) {
  if (filter == LibraryFilter.all) return true;
  final card = _known(item, history);
  return switch (filter) {
    LibraryFilter.all => true,
    LibraryFilter.unwatched => !(card?.finished ?? false),
    LibraryFilter.started => card?.inProgress ?? false,
    LibraryFilter.fresh => isNewItem(item, now: now, played: card != null),
  };
}

/// The videos of [items] that [filter] shows, in the order they came (a new list).
List<LibraryItem> filterLibrary(
  Iterable<LibraryItem> items,
  LibraryFilter filter,
  Map<String, LobbyCard> history, {
  required DateTime now,
}) => filter == LibraryFilter.all
    ? [...items]
    : [
        for (final i in items)
          if (matchesFilter(i, filter, history, now: now)) i,
      ];

/// How many of [items] are watched.
int watchedCount(Iterable<LibraryItem> items, Map<String, LobbyCard> history) {
  if (history.isEmpty) return 0;
  var n = 0;
  for (final i in items) {
    if (_known(i, history)?.finished ?? false) n++;
  }
  return n;
}

String _videos(int n) => n == 1 ? '1 video' : '$n videos';

/// The count line of the Library's toolbar: `14 videos`, or `8 of 14 · not watched yet` while
/// a filter narrows the [of] videos in view down to [shown].
String libraryCountText({required int shown, required int of, required LibraryFilter filter}) =>
    filter == LibraryFilter.all ? _videos(of) : '$shown of $of · ${filter.said}';

/// A folder's count line: `6 videos`, `6 videos · 3 watched`.
String folderCountText(int count, int watched) =>
    watched <= 0 ? _videos(count) : '${_videos(count)} · $watched watched';

/// [items] without the videos of the folders the viewer put away. Only the Library's lists
/// use this: a hidden folder's videos still play, and still know their neighbours.
List<LibraryItem> withoutHiddenFolders(Iterable<LibraryItem> items, Set<String> hidden) =>
    hidden.isEmpty
    ? [...items]
    : [
        for (final i in items)
          if (!hidden.contains(i.folderPath)) i,
      ];

// ───────────────────────────── the next one not watched ─────────────────────────────

/// In one folder's videos, already in natural order: the first after [locator] that is not
/// watched. Null when [locator] is not among them, is the last, or everything after it is
/// watched.
LibraryItem? nextUnwatchedIn(
  List<LibraryItem> folder,
  Map<String, LobbyCard> history,
  String locator,
) {
  final key = historyKey(locator);
  final at = folder.indexWhere((i) => _keysOf(i).history == key);
  if (at < 0) return null;
  for (var i = at + 1; i < folder.length; i++) {
    if (!(_known(folder[i], history)?.finished ?? false)) return folder[i];
  }
  return null;
}

/// The video to offer once [locator] is finished: the next one in its folder (natural order)
/// that is not watched. Null when the file is not in the library, when it is the folder's last
/// and when every later one is watched.
LibraryItem? nextUnwatched(
  List<LibraryItem> items,
  Map<String, LobbyCard> history,
  String locator,
) {
  final key = historyKey(locator);
  final current = items.where((i) => _keysOf(i).history == key).firstOrNull;
  if (current == null) return null;
  final folder = inFolder(items, current.folderPath)..sort(_byName);
  return nextUnwatchedIn(folder, history, locator);
}

/// A folder's first video that is not watched ("Play from the first not watched"); null when
/// the folder is empty or all watched.
LibraryItem? firstUnwatched(
  List<LibraryItem> items,
  Map<String, LobbyCard> history,
  String folderPath,
) {
  final folder = inFolder(items, folderPath)..sort(_byName);
  return folder.where((i) => !(_known(i, history)?.finished ?? false)).firstOrNull;
}

/// "You finished this, here is the next one."
class NextUp {
  /// The film that was finished.
  final LobbyCard finished;

  /// The next video of its folder that is not watched.
  final LibraryItem next;

  /// What the history knows about [next]: set when it was stopped part-way (it then resumes).
  final LobbyCard? known;
  const NextUp({required this.finished, required this.next, this.known});
}

/// What Home offers to watch next.
class HomeNext {
  /// For the film played last, when it is finished and its folder has more: Home's main
  /// picture shows this instead of "Play again".
  final NextUp? hero;

  /// The same for other folders, most recently finished first ([kHomeNextLimit] at most).
  final List<NextUp> others;
  const HomeNext({this.hero, this.others = const []});

  static const none = HomeNext();
}

/// Home lists at most this many "next" videos beside the main one.
const int kHomeNextLimit = 6;

/// What to offer next on Home. [played] is the history newest first (the Home rail), [items]
/// the device library, [history] every played film by [historyKey].
///
/// Each folder speaks once, through the film of it that was played last: when that one is
/// finished, the folder's next video that is not watched is offered. A folder whose last film
/// was stopped part-way offers nothing here (Home already says "Resume" for it), and so does a
/// film that is not in the library. Among [HomeNext.others] a next video that is itself part-way
/// through is left out too: it has its own card already.
HomeNext homeNextUp(
  List<LobbyCard> played,
  List<LibraryItem> items,
  Map<String, LobbyCard> history, {
  int limit = kHomeNextLimit,
}) {
  if (played.isEmpty || items.isEmpty || !played.any((c) => c.finished)) return HomeNext.none;
  final byKey = {for (final i in items) _keysOf(i).history: i};
  final groups = <String, List<LibraryItem>>{};
  for (final i in items) {
    (groups[i.folderPath] ??= []).add(i);
  }
  // Sorted only when a folder is actually asked about: most never are.
  final sorted = <String>{};
  List<LibraryItem> folderOf(String path) {
    final videos = groups[path]!;
    if (sorted.add(path)) videos.sort(_byName);
    return videos;
  }

  NextUp? hero;
  final others = <NextUp>[];
  final spoken = <String>{};
  for (var n = 0; n < played.length; n++) {
    if (n > 0 && others.length >= limit) break;
    final card = played[n];
    final item = byKey[historyKey(card.locator)];
    if (item == null || !spoken.add(item.folderPath) || !card.finished) continue;
    final next = nextUnwatchedIn(folderOf(item.folderPath), history, card.locator);
    if (next == null) continue;
    final known = _known(next, history);
    final up = NextUp(finished: card, next: next, known: known);
    if (n == 0) {
      hero = up;
    } else if (!(known?.inProgress ?? false)) {
      others.add(up);
    }
  }
  return HomeNext(hero: hero, others: others);
}

/// Whether the app opens on the Library instead of Home: only on a device whose library is
/// the system's own video collection (a phone), only when no tab was ever chosen, and only
/// while nothing has been played, so Home would be an empty room. Anyone who already has a
/// Home keeps it.
bool startsOnLibrary({
  required bool viewStored,
  required bool deviceVideos,
  required bool playedBefore,
}) => !viewStored && deviceVideos && !playedBefore;

// ───────────────────────────── search ─────────────────────────────

/// What a release name uses instead of a space: white space itself (what a regular
/// expression calls `\s`) and `. _ - [ ] ( ) { } + ,`.
bool _isSeparator(int unit) {
  if (unit < 0x80) {
    return switch (unit) {
      0x20 || 0x09 || 0x0A || 0x0B || 0x0C || 0x0D => true,
      0x2E || 0x5F || 0x2D || 0x5B || 0x5D || 0x28 || 0x29 || 0x7B || 0x7D || 0x2B || 0x2C => true,
      _ => false,
    };
  }
  return unit == 0xA0 ||
      unit == 0x1680 ||
      (unit >= 0x2000 && unit <= 0x200A) ||
      unit == 0x2028 ||
      unit == 0x2029 ||
      unit == 0x202F ||
      unit == 0x205F ||
      unit == 0x3000 ||
      unit == 0xFEFF;
}

/// Lower case, with the punctuation release names use instead of spaces folded to one space:
/// `The.Third_Man-1949` reads `the third man 1949`. Exactly
/// `toLowerCase().replaceAll(RegExp(r'[\s._\-\[\](){}+,]+'), ' ').trim()`, done by hand: it
/// runs once for every video of a library on the first key of a search.
String searchFold(String text) {
  final lower = text.toLowerCase();
  final end = lower.length;
  StringBuffer? out;
  var kept = 0; // lower[kept..at) is waiting to be copied
  var at = 0;
  while (at < end) {
    if (!_isSeparator(lower.codeUnitAt(at))) {
      at++;
      continue;
    }
    var to = at + 1;
    while (to < end && _isSeparator(lower.codeUnitAt(to))) {
      to++;
    }
    // A single space already reads as itself: most file names are copied in a few pieces.
    if (to - at > 1 || lower.codeUnitAt(at) != 0x20) {
      (out ??= StringBuffer())
        ..write(lower.substring(kept, at))
        ..write(' ');
      kept = to;
    }
    at = to;
  }
  if (out == null) return lower.trim();
  out.write(lower.substring(kept));
  return out.toString().trim();
}

/// A search as typed, folded once for the whole list.
class _Query {
  _Query(String text) : this._(searchFold(text));
  _Query._(String folded)
    : isEmpty = folded.isEmpty,
      words = folded.split(' '),
      squashed = folded.replaceAll(' ', '');
  final bool isEmpty;
  final List<String> words;
  final String squashed;

  bool matches(LibraryItem item) {
    if (isEmpty) return true;
    final keys = _keysOf(item);
    return words.every(keys.hay.contains) || keys.squashed.contains(squashed);
  }
}

/// Whether [item] answers [query]: every word of the query appears in the file or folder name
/// (in any order), or the query matches with the spaces taken out (`thirdman`). An empty query
/// matches everything.
bool matchesSearch(LibraryItem item, String query) => _Query(query).matches(item);

List<LibraryItem> searchLibrary(Iterable<LibraryItem> items, String query) {
  final q = _Query(query);
  return q.isEmpty
      ? [...items]
      : [
          for (final i in items)
            if (q.matches(i)) i,
        ];
}

// ───────────────────────────── what a card says ─────────────────────────────

/// A video counts as new for this long after it arrived.
const Duration kNewFor = Duration(days: 7);

/// The NEW mark: arrived within [kNewFor] and never played.
bool isNewItem(LibraryItem item, {required DateTime now, required bool played}) =>
    !played && !item.modifiedAt.isBefore(now.subtract(kNewFor));

/// `4K`, `1080p`, `720p`… from the picture size, or null when it is unknown or too small to be
/// worth a badge. The long edge counts too, so a 1920×800 scope film and a 1080×1920 phone
/// clip both read `1080p`.
String? resolutionBadge(int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) return null;
  final long = math.max(width, height);
  final short = math.min(width, height);
  if (long >= 7000 || short >= 4000) return '8K';
  if (long >= 3200 || short >= 2000) return '4K';
  if (long >= 2400 || short >= 1300) return '1440p';
  if (long >= 1700 || short >= 1000) return '1080p';
  if (long >= 1200 || short >= 700) return '720p';
  if (short >= 460) return '480p';
  return null;
}

/// `1.4 GB`, `700 MB`, `512 KB` (binary units, as file managers show them). Empty when the
/// size is unknown.
String sizeText(int bytes) {
  if (bytes <= 0) return '';
  const kb = 1024, mb = kb * 1024, gb = mb * 1024;
  if (bytes >= gb) {
    final v = bytes / gb;
    return '${v >= 100 ? v.round() : v.toStringAsFixed(1)} GB';
  }
  if (bytes >= mb) return '${(bytes / mb).round()} MB';
  return '${math.max(1, (bytes / kb).round())} KB';
}

String _stem(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0 && isVideoFile(name) ? name.substring(0, dot) : name;
}

/// The title a library card shows. A release name the parser reads with confidence becomes
/// `The Third Man (1949)` or `Severance S02E03`; anything else (camera clips, home videos)
/// keeps its own name with the dots and underscores turned into spaces, never a guess.
String libraryTitle(String name) {
  final known = _titles[name];
  if (known != null) return known;
  // A bound, not a policy: a library larger than this works some titles out again.
  if (_titles.length >= _titleMemo) _titles.clear();
  return _titles[name] = _readTitle(name);
}

/// Titles already worked out, by file name. Reading one runs the whole filename parser, and a
/// card asks for its title on every build (a scrolling list builds cards all the time).
final _titles = <String, String>{};
const int _titleMemo = 8192;

String _readTitle(String name) {
  final stem = _stem(name);
  final plain = stem.replaceAll(RegExp(r'[._]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  final parsed = parseName(name);
  if (parsed == null || parsed.confidence == NameConfidence.low || parsed.title.isEmpty) {
    return plain.isEmpty ? name : plain;
  }
  final season = parsed.season, episode = parsed.episode, year = parsed.year;
  if (episode != null) {
    String two(int n) => n.toString().padLeft(2, '0');
    return season != null
        ? '${parsed.title} S${two(season)}E${two(episode)}'
        : '${parsed.title} E${two(episode)}';
  }
  final release =
      parsed.resolution != null || parsed.source != null || parsed.videoCodecToken != null;
  // A bare year only counts when the name ENDS with it (`Name (1949)`): `holiday_2024_beach`
  // is a clip, not a film from 2024.
  final endsWithYear = year != null && RegExp('$year\\W*\$').hasMatch(stem);
  if (!release && !endsWithYear) return plain.isEmpty ? name : plain;
  return year != null ? '${parsed.title} ($year)' : parsed.title;
}

/// The generation of device-library frames, part of every [thumbKey]. `v2` frames are 640 px
/// wide and chosen past black leaders; the frames before them (320 px, [legacyThumbKey]) are
/// shown until their video's card has been on screen long enough to make the new one.
const String _thumbGeneration = 'v2';

/// The cache key of an item's thumbnail: stable for the same file, different once the file is
/// replaced (its size or change time moves), so a stale frame is never shown and a file that
/// could not be read is tried again when it changes (or after [kThumbFailFor]).
String thumbKey(LibraryItem item) => _keysOf(item).thumb;

/// The key the same file's frame had before 2.3. Only ever read: to show the old frame while
/// the new one is made, and to delete it afterwards.
String legacyThumbKey(LibraryItem item) => urlResumeKey(
  '${item.locator}|${item.sizeBytes}|${item.modifiedAt.millisecondsSinceEpoch}',
).value;

// ───────────────────────────── which frame to keep ─────────────────────────────

/// Where in a film a frame is tried, in order: a tenth of the way in (past logos and
/// leaders), then further in when that frame turned out dark.
const List<double> kGrabFractions = [0.10, 0.25, 0.40];

/// A frame whose mean brightness (0 to 255) is under this is a fade, a night sky or a studio
/// card: not a picture anyone recognises a film by.
const double kDarkFrameLuma = 24;

/// The mean brightness, 0 to 255, of a picture given as RGBA bytes (Rec. 709 weights). 0 for
/// no pixels at all.
double meanLuma(List<int> rgba) {
  final pixels = rgba.length ~/ 4;
  if (pixels == 0) return 0;
  var sum = 0.0;
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    sum += 0.2126 * rgba[i] + 0.7152 * rgba[i + 1] + 0.0722 * rgba[i + 2];
  }
  return sum / pixels;
}

/// Where to try next, as a fraction of the film, given the brightness of the frames taken so
/// far (in [kGrabFractions] order). Null when the search is over: the last frame is bright
/// enough, or every place has been tried.
double? nextGrabFraction(List<double> lumas) {
  if (lumas.length >= kGrabFractions.length) return null;
  if (lumas.isNotEmpty && lumas.last >= kDarkFrameLuma) return null;
  return kGrabFractions[lumas.length];
}

/// Which of the frames taken to keep: the brightest, the earliest of equals. -1 for none.
int brightestFrame(List<double> lumas) {
  var best = -1;
  for (var i = 0; i < lumas.length; i++) {
    if (best < 0 || lumas[i] > lumas[best]) best = i;
  }
  return best;
}

// ───────────────────────────── a folder's picture ─────────────────────────────

/// What a folder's picture is made of right now: [frames] are its first videos (natural
/// order) that have a frame to draw, [kFolderPictures] at most; [wanted] are the videos to ask
/// frames for so that there are four (none once there are, or once every video was tried).
({List<LibraryItem> frames, List<LibraryItem> wanted}) folderPictures(
  List<LibraryItem> folder, {
  required bool Function(LibraryItem item) hasFrame,
  required bool Function(LibraryItem item) mayAsk,
  int count = kFolderPictures,
}) {
  final frames = <LibraryItem>[];
  final wanted = <LibraryItem>[];
  for (final item in folder) {
    if (frames.length + wanted.length >= count) break;
    if (hasFrame(item)) {
      frames.add(item);
    } else if (mayAsk(item)) {
      wanted.add(item);
    }
  }
  return (frames: frames, wanted: wanted);
}

// ───────────────────────────── videos that gave no frame ─────────────────────────────

/// A "this video gave no frame" mark is believed for this long, then the video is tried
/// again: what looked like a broken file may have been a busy system or a drive not ready.
const Duration kThumbFailFor = Duration(days: 14);

/// Whether a mark written at [markedAt] has had its time.
bool thumbFailExpired(DateTime markedAt, {required DateTime now}) =>
    now.difference(markedAt) > kThumbFailFor;

/// This many videos in a row with no frame, and not one success yet, is not that many broken
/// videos: it is the frame grabber itself that does not work on this run.
const int kThumbBreakAfter = 8;

/// The frame queue's circuit breaker. Until one frame has been made in this run of the app,
/// a video that gave none is only HELD here, not written down as broken: a cause that fails
/// every file alike (a filter this libmpv build lacks, no GPU in a remote session, a system
/// that answers nothing) must never mark a whole library. The first success proves the
/// grabber and the held marks are written; [kThumbBreakAfter] failures without one forget
/// them and stop the queue until the app is started again.
///
/// The price: a library whose first [kThumbBreakAfter] videos really are all unreadable gets
/// no frames in that run. It gets its title cards instead, and nothing is remembered wrongly.
class ThumbBreaker {
  final _held = <String>{};
  bool _proven = false;
  bool _tripped = false;

  /// No more frames in this run.
  bool get tripped => _tripped;

  /// [key] gave no frame earlier in this run and is waiting for the verdict: not asked again.
  bool holds(String key) => _held.contains(key);

  /// [key] gave no frame. True when that may be written down now.
  bool failed(String key) {
    if (_proven) return true;
    if (_tripped) return false;
    _held.add(key);
    if (_held.length >= kThumbBreakAfter) {
      _tripped = true;
      _held.clear();
    }
    return false;
  }

  /// A frame was made. Returns the keys held until now: their marks are real after all.
  List<String> succeeded() {
    _proven = true;
    final real = _held.toList();
    _held.clear();
    return real;
  }
}

// ───────────────────────────── the frame queue ─────────────────────────────

/// How many frames are made at the same time. Android asks the system, which answers from its
/// own cache on its own threads: four. Windows decodes each one itself with a hidden player:
/// one, or two where there are cores to spare (each with its own player).
int thumbsAtOnce({required bool android, required int processors}) =>
    android ? 4 : (processors >= 8 ? 2 : 1);

/// A sanity bound on waiting requests (cards cancel theirs as they scroll away, so the queue
/// is normally just what is on screen); beyond it the oldest are dropped.
const int kThumbBacklog = 400;

/// The frame queue's order and pace, with nothing of the platform in it: what is asked for
/// last is made first (it is what is on screen now), frames that only replace an older frame
/// wait until nothing is missing one, and never more than [atOnce] are in hand.
///
/// [T] is whatever the maker needs (a library item). [make] never has to catch: an error is
/// the card keeping its title card.
class ThumbRunner<T> {
  ThumbRunner({
    required this.make,
    required this.atOnce,
    this.gap = Duration.zero,
    this.backlog = kThumbBacklog,
  });

  /// Makes one frame. May take as long as it needs; the lane is busy until it returns.
  final Future<void> Function(String key, T item) make;

  /// How many may be in hand right now; 0 holds everything (a film is playing, the app is out
  /// of sight). Asked again at every [kick].
  final int Function() atOnce;

  /// A lane rests this long after each frame, to leave the UI a moment.
  final Duration gap;
  final int backlog;

  /// Waiting requests by key, oldest first (a Dart map keeps insertion order).
  final _first = <String, T>{};

  /// The same, for frames that replace one already showing.
  final _again = <String, T>{};
  final _inHand = <String>{};
  int _resting = 0;

  /// Frames being made right now.
  int get running => _inHand.length;

  /// Requests not started yet.
  int get waiting => _first.length + _again.length;

  bool get idle => _inHand.isEmpty && _resting == 0 && waiting == 0;

  bool holds(String key) =>
      _inHand.contains(key) || _first.containsKey(key) || _again.containsKey(key);

  /// Asks for [key]'s frame. [again] marks one that only replaces an older frame. Asking twice
  /// moves the request to the front; false when the frame is already being made.
  bool request(String key, T item, {bool again = false}) {
    if (_inHand.contains(key)) return false;
    _first.remove(key);
    _again.remove(key);
    final queue = again ? _again : _first;
    queue[key] = item;
    if (waiting > backlog) {
      final oldest = _again.isNotEmpty ? _again : _first;
      oldest.remove(oldest.keys.first);
    }
    kick();
    return true;
  }

  /// The card that asked has gone: its frame can wait until it is back.
  void cancel(String key) {
    _first.remove(key);
    _again.remove(key);
  }

  /// Forgets everything that has not started.
  void clear() {
    _first.clear();
    _again.clear();
  }

  /// Starts as many waiting frames as [atOnce] allows. Called by every request and whenever
  /// the answer of [atOnce] may have grown.
  void kick() {
    while (waiting > 0 && _inHand.length + _resting < atOnce()) {
      final queue = _first.isNotEmpty ? _first : _again;
      final key = queue.keys.last;
      final item = queue.remove(key) as T;
      _inHand.add(key);
      unawaited(_run(key, item));
    }
  }

  Future<void> _run(String key, T item) async {
    try {
      await make(key, item);
    } on Object {
      // Silent by design: the card keeps its title card.
    }
    _inHand.remove(key);
    if (gap > Duration.zero) {
      _resting++;
      await Future<void>.delayed(gap);
      _resting--;
    }
    kick();
  }
}

/// The last segment of a folder path, whichever slash it uses (`C:\Users\me\Videos` reads
/// `Videos`); a bare drive (`D:\`) reads `D:`.
String pathLeaf(String path) {
  final parts = path.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty);
  return parts.isEmpty ? path : parts.last;
}

// ───────────────────────────── scanning rules ─────────────────────────────

/// How deep a folder scan goes below each library folder.
const int kScanMaxDepth = 6;

/// A scan stops collecting after this many videos.
const int kScanMaxItems = 20000;

const _skippedFolders = {
  'system volume information',
  'windows',
  'program files',
  'program files (x86)',
  'programdata',
  'appdata',
  'node_modules',
  'recovery',
  'msocache',
};

/// Folders a scan never enters: hidden (`.git`), system (`$RECYCLE.BIN`) and the places where
/// applications keep their own files.
bool isSkippedFolder(String name) =>
    name.isEmpty ||
    name.startsWith('.') ||
    name.startsWith(r'$') ||
    _skippedFolders.contains(name.toLowerCase());

/// Whether a scan lists [name]: a video container, and not a hidden or partial file.
bool isLibraryVideo(String name) =>
    !name.startsWith('.') && !name.startsWith('~') && isVideoFile(name);
