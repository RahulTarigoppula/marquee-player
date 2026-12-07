// Which episode a file is, read from its name: `S02E03`, or `E05` when the name gives no
// season. Home's cards, the player's title and the lock screen all add it to the show's name,
// so two episodes of one show can be told apart everywhere, not only in the Library.
import 'filename.dart';

final _seasonEpisode = RegExp(
  r'(?<![A-Za-z0-9])S(\d{1,2})[ ._-]?E(\d{1,3})(?!\d)',
  caseSensitive: false,
);
final _crossed = RegExp(r'(?<![A-Za-z0-9])(\d{1,2})x(\d{1,3})(?![A-Za-z0-9])');
final _spelledOut = RegExp(
  r'Season[ ._-]*(\d{1,2}).*?Episode[ ._-]*(\d{1,3})',
  caseSensitive: false,
);
final _episodeWord = RegExp(
  r'(?<![A-Za-z0-9])Ep(?:isode)?[ ._-]*(\d{1,3})(?![A-Za-z0-9])',
  caseSensitive: false,
);
final _episodeLetter = RegExp(r'(?<![A-Za-z0-9])E(\d{1,3})(?![A-Za-z0-9])', caseSensitive: false);

String _two(int n) => n.toString().padLeft(2, '0');

/// `S02E03` from a season and an episode, `E05` from an episode alone, null without one.
String? episodeTagOf({int? season, int? episode}) {
  if (episode == null) return null;
  return season == null ? 'E${_two(episode)}' : 'S${_two(season)}E${_two(episode)}';
}

/// The episode [fileName] says it is: `S02E03` (from `S02E03`, `s2e3`, `2x03` or
/// `Season 2 Episode 3`), `E05` (from `E05`, `Ep 5`, `Episode 5` or a fansub's `Title - 05`),
/// or null for a film, a clip or anything else that names no episode.
String? episodeTag(String fileName) {
  if (_tags.containsKey(fileName)) return _tags[fileName];
  // A bound, not a policy: a library larger than this works some tags out again.
  if (_tags.length >= _tagMemo) _tags.clear();
  return _tags[fileName] = _readTag(fileName);
}

/// Tags already worked out, by file name: a card asks for its tag on every build.
final _tags = <String, String?>{};
const int _tagMemo = 8192;

String? _readTag(String fileName) {
  if (isSubtitleFile(fileName)) return null;
  final both =
      _seasonEpisode.firstMatch(fileName) ??
      _crossed.firstMatch(fileName) ??
      _spelledOut.firstMatch(fileName);
  if (both != null) {
    return episodeTagOf(season: int.parse(both.group(1)!), episode: int.parse(both.group(2)!));
  }
  final alone = _episodeWord.firstMatch(fileName) ?? _episodeLetter.firstMatch(fileName);
  if (alone != null) return episodeTagOf(episode: int.parse(alone.group(1)!));
  // What only the filename parser reads: `[Group] Title - 05 [1080p].mkv`.
  final parsed = parseName(fileName);
  return episodeTagOf(season: parsed?.season, episode: parsed?.episode);
}

/// [title] with the episode of [fileName] after it ("Severance S02E03"), unless the title
/// already says it or the file names no episode. [season] and [episode] are what the folder's
/// name gave, for a file whose own name says nothing (`Severance S02E03\video.mkv`).
String withEpisodeTag(String title, String fileName, {int? season, int? episode}) {
  final tag = episodeTag(fileName) ?? episodeTagOf(season: season, episode: episode);
  if (tag == null || title.toUpperCase().contains(tag)) return title;
  return '$title $tag';
}
