// How the viewer watches the videos of ONE folder: the speed, the audio language and the
// subtitle language (or "off"). A choice made on episode 1 is there on episode 2, without
// touching Settings and without leaking into other folders. A film's own choices (FilmPrefs,
// by its fingerprint) still win where it has any.
import 'playback.dart';

/// A folder's remembered choices are kept for this many folders, the least recently used
/// going first.
const int kFolderPrefsCap = 300;

/// The `app_state` key the whole book is stored under.
const String kFolderPrefsKey = 'folder_prefs';

class FolderPrefs {
  /// [subtitle] when the viewer turned subtitles off in this folder.
  static const off = 'off';

  /// The playback speed, or null for normal speed.
  final double? rate;

  /// The language of the audio track last chosen (two letters where the code is known).
  final String? audioLanguage;

  /// [off], or the language of the subtitle last chosen; null when nothing was chosen.
  final String? subtitle;

  const FolderPrefs({this.rate, this.audioLanguage, this.subtitle});

  bool get isEmpty => rate == null && audioLanguage == null && subtitle == null;

  bool get subtitlesOff => subtitle == off;

  /// The subtitle language to look for first, when one was chosen.
  String? get subtitleLanguage => subtitle == null || subtitle == off ? null : subtitle;

  /// The speed to open the next video at, when it is not simply normal speed.
  double? get carriedRate => rate == null || (rate! - 1).abs() < 0.001 ? null : rate;

  FolderPrefs copyWith({
    double? rate,
    bool clearRate = false,
    String? audioLanguage,
    String? subtitle,
    bool clearSubtitle = false,
  }) => FolderPrefs(
    rate: clearRate ? null : (rate ?? this.rate),
    audioLanguage: audioLanguage ?? this.audioLanguage,
    subtitle: clearSubtitle ? null : (subtitle ?? this.subtitle),
  );

  /// This folder now plays at [rate]; normal speed is stored as nothing at all.
  FolderPrefs withRate(double rate) {
    final snapped = snapSpeed(rate);
    return (snapped - 1).abs() < 0.001 ? copyWith(clearRate: true) : copyWith(rate: snapped);
  }

  /// Only what was chosen.
  Map<String, Object?> toJson() => {'rate': ?rate, 'audio': ?audioLanguage, 'subtitle': ?subtitle};

  /// Tolerant, like every stored value: unknown fields are ignored, bad ones dropped.
  factory FolderPrefs.fromJson(Object? j) {
    if (j is! Map) return const FolderPrefs();
    String? text(String k) {
      final v = j[k];
      return v is String && v.isNotEmpty ? v : null;
    }

    final rate = j['rate'];
    final speed = rate is num && rate.isFinite && rate >= kMinSpeed && rate <= kMaxSpeed
        ? rate.toDouble()
        : null;
    return FolderPrefs(rate: speed, audioLanguage: text('audio'), subtitle: text('subtitle'));
  }

  @override
  bool operator ==(Object other) =>
      other is FolderPrefs &&
      other.rate == rate &&
      other.audioLanguage == audioLanguage &&
      other.subtitle == subtitle;

  @override
  int get hashCode => Object.hash(rate, audioLanguage, subtitle);
}

/// What a folder's choices are remembered under: the lower-cased parent folder of a path
/// (Windows paths compare without case), the device library's own folder for a phone's
/// content:// video ([libraryFolderPath]; null when the video is not in the library), and
/// null for a stream, which has no folder.
String? folderKeyOf(String locator, {String? libraryFolderPath}) {
  if (locator.startsWith('content://')) {
    final folder = libraryFolderPath?.trim() ?? '';
    return folder.isEmpty ? null : 'library:$folder';
  }
  if (locator.contains('://')) return null;
  var end = locator.length;
  while (end > 0 && _isSlash(locator.codeUnitAt(end - 1))) {
    end--;
  }
  var cut = end - 1;
  while (cut >= 0 && !_isSlash(locator.codeUnitAt(cut))) {
    cut--;
  }
  if (cut < 0) return null; // a bare file name: no folder to speak of
  var parent = locator.substring(0, cut);
  // `D:\film.mkv` lives in `D:\`, `/film.mkv` in `/`: keep the root's own slash.
  if (parent.isEmpty || parent.endsWith(':')) parent = locator.substring(0, cut + 1);
  return parent.replaceAll('/', r'\').toLowerCase();
}

bool _isSlash(int unit) => unit == 0x2F || unit == 0x5C;

/// A track's language tag (`eng`, `en-US`, `JPN`) as the short code the rest of the app uses
/// (`en`, `ja`); a code nobody here knows stays as it is, lower-cased. Null for no tag at all
/// and for `und`, which is a container saying it does not know.
String? shortLanguage(String? tag) {
  if (tag == null) return null;
  final base = tag.trim().toLowerCase().split(RegExp('[-_]')).first;
  if (base.isEmpty || base == 'und') return null;
  for (final MapEntry(key: two, value: threes) in kIso639_2.entries) {
    if (two == base || threes.contains(base)) return two;
  }
  return base;
}

/// [wanted] with [first] moved (or added) to the front: the folder's language is tried before
/// the ones in Settings. Never more than [max], so a search asks for no more languages than
/// Settings allows.
List<String> languagesWith(String? first, List<String> wanted, {int max = 3}) {
  final lead = shortLanguage(first);
  if (lead == null) return wanted;
  return [
    lead,
    for (final l in wanted)
      if (shortLanguage(l) != lead) l,
  ].take(max).toList();
}

/// Every folder's choices, with when each was last used. Immutable: a change makes a new book.
class FolderPrefsBook {
  final Map<String, ({FolderPrefs prefs, int usedAt})> _entries;

  const FolderPrefsBook._(this._entries);
  const FolderPrefsBook.empty() : _entries = const {};

  int get length => _entries.length;

  Iterable<String> get keys => _entries.keys;

  /// The choices for the folder under [key]; nothing chosen for a folder never seen (or a
  /// video with no folder).
  FolderPrefs of(String? key) => _entries[key]?.prefs ?? const FolderPrefs();

  /// [prefs] for the folder under [key], used [now]. Empty choices forget the folder. Beyond
  /// [kFolderPrefsCap] folders the ones used longest ago are dropped.
  FolderPrefsBook put(String key, FolderPrefs prefs, DateTime now) {
    final next = {..._entries};
    if (prefs.isEmpty) {
      next.remove(key);
    } else {
      next[key] = (prefs: prefs, usedAt: now.millisecondsSinceEpoch);
    }
    return FolderPrefsBook._(_trimmed(next));
  }

  /// The folder under [key] was opened [now]: it counts as used, so a folder watched every
  /// day is never the one dropped. The same book comes back when there is nothing to note
  /// (no choices stored, or already noted within the day), so nothing is written for it.
  FolderPrefsBook touched(String? key, DateTime now) {
    final entry = _entries[key];
    if (key == null || entry == null) return this;
    final at = now.millisecondsSinceEpoch;
    if (at - entry.usedAt < const Duration(days: 1).inMilliseconds) return this;
    return FolderPrefsBook._({..._entries, key: (prefs: entry.prefs, usedAt: at)});
  }

  static Map<String, ({FolderPrefs prefs, int usedAt})> _trimmed(
    Map<String, ({FolderPrefs prefs, int usedAt})> entries,
  ) {
    if (entries.length <= kFolderPrefsCap) return entries;
    final newestFirst = entries.entries.toList()
      ..sort((a, b) => b.value.usedAt.compareTo(a.value.usedAt));
    return {for (final e in newestFirst.take(kFolderPrefsCap)) e.key: e.value};
  }

  Map<String, Object?> toJson() => {
    for (final MapEntry(:key, :value) in _entries.entries)
      key: {...value.prefs.toJson(), 'at': value.usedAt},
  };

  /// Tolerant: anything that is not a folder's choices is left out.
  factory FolderPrefsBook.fromJson(Object? j) {
    if (j is! Map) return const FolderPrefsBook.empty();
    final entries = <String, ({FolderPrefs prefs, int usedAt})>{};
    for (final MapEntry(:key, :value) in j.entries) {
      if (key is! String || value is! Map) continue;
      final prefs = FolderPrefs.fromJson(value);
      if (prefs.isEmpty) continue;
      final at = value['at'];
      entries[key] = (prefs: prefs, usedAt: at is int ? at : 0);
    }
    return FolderPrefsBook._(_trimmed(entries));
  }
}
