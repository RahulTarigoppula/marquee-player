// Subtitles drawn by Flutter instead of libass: which tracks, and what there is to draw.
//
// On Android mpv's surface is the film's own size, so libass text on a 720p film is 720 lines
// of text stretched over a 1080 or 1440 line screen: softer than every other word in the
// app, and it is the subtitle Marquee went and found. Plain text subtitles (SubRip and its
// kin, which is what the app downloads) therefore go to Flutter, which draws them at the
// screen's resolution, above the controls, in any script the phone has a font for. Styled
// tracks (ASS / SSA: fonts, positions, karaoke) and pictures (PGS, VobSub) stay with mpv,
// which is the only thing that can draw them properly.
//
// mpv hands every text subtitle over in ASS form (`sub-text-ass`), with an SRT's `<i>` already
// turned into `{\i1}`. Of all that ASS can say, three things are kept, because they are what
// a plain subtitle ever uses: italic, bold, and "this line belongs at the top" (`{\an8}`).
// No Flutter here: the widget turns the runs into spans.

/// A stretch of one line in one style.
class SubtitleRun {
  final String text;
  final bool italic;
  final bool bold;
  const SubtitleRun(this.text, {this.italic = false, this.bold = false});

  @override
  bool operator ==(Object other) =>
      other is SubtitleRun && other.text == text && other.italic == italic && other.bold == bold;

  @override
  int get hashCode => Object.hash(text, italic, bold);

  @override
  String toString() => '${italic ? '/' : ''}${bold ? '*' : ''}"$text"';
}

/// One line as it is drawn.
class SubtitleLine {
  final List<SubtitleRun> runs;

  /// The subtitle asked for the top of the picture (`{\an8}`: a sign, a second speaker over a
  /// caption that is already at the bottom). Everything else sits where Settings says.
  final bool top;
  const SubtitleLine(this.runs, {this.top = false});

  String get text => runs.map((r) => r.text).join();

  @override
  bool operator ==(Object other) {
    if (other is! SubtitleLine || other.top != top || other.runs.length != runs.length) {
      return false;
    }
    for (var i = 0; i < runs.length; i++) {
      if (other.runs[i] != runs[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(top, Object.hashAll(runs));

  @override
  String toString() => '${top ? '^' : ''}$runs';
}

/// Everything on screen at one moment.
class SubtitleCue {
  final List<SubtitleLine> lines;
  const SubtitleCue(this.lines);

  static const empty = SubtitleCue([]);

  bool get isEmpty => lines.isEmpty;

  /// The lines for the usual place, in reading order.
  List<SubtitleLine> get bottom => [
    for (final l in lines)
      if (!l.top) l,
  ];

  /// The lines that asked for the top.
  List<SubtitleLine> get top => [
    for (final l in lines)
      if (l.top) l,
  ];

  /// The words alone, one line per line.
  String get text => lines.map((l) => l.text).join('\n');

  @override
  bool operator ==(Object other) {
    if (other is! SubtitleCue || other.lines.length != lines.length) return false;
    for (var i = 0; i < lines.length; i++) {
      if (other.lines[i] != lines[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(lines);

  @override
  String toString() => 'SubtitleCue($lines)';
}

final RegExp _italicTag = RegExp(r'^i([01])?$');
final RegExp _boldTag = RegExp(r'^b(\d*)$');
final RegExp _alignTag = RegExp(r'^an([1-9])$');
final RegExp _oldAlignTag = RegExp(r'^a(\d+)$');
final RegExp _drawTag = RegExp(r'^p(\d+)$');

/// mpv's `sub-text-ass` as lines of styled runs. Events that are on screen together arrive
/// separated by real line breaks, each with its own tags; `\N` breaks a line inside one.
/// Every tag but italic, bold, reset and alignment is dropped, vector drawings with it.
SubtitleCue parseSubTextAss(String ass) {
  final lines = <SubtitleLine>[];
  for (final event in ass.split(RegExp(r'\r?\n'))) {
    _parseEvent(event, lines);
  }
  return lines.isEmpty ? SubtitleCue.empty : SubtitleCue(List.unmodifiable(lines));
}

void _parseEvent(String event, List<SubtitleLine> out) {
  var italic = false;
  var bold = false;
  var drawing = false;
  bool? top; // the first alignment tag speaks for the whole event, as in libass
  final found = <List<SubtitleRun>>[];
  var runs = <SubtitleRun>[];
  final text = StringBuffer();

  void endRun() {
    if (text.isEmpty) return;
    final last = runs.isEmpty ? null : runs.last;
    if (last != null && last.italic == italic && last.bold == bold) {
      runs[runs.length - 1] = SubtitleRun('${last.text}$text', italic: italic, bold: bold);
    } else {
      runs.add(SubtitleRun(text.toString(), italic: italic, bold: bold));
    }
    text.clear();
  }

  void endLine() {
    endRun();
    found.add(runs);
    runs = <SubtitleRun>[];
  }

  void tag(String raw) {
    final t = raw.trim();
    final i = _italicTag.firstMatch(t);
    if (i != null) {
      endRun();
      italic = i.group(1) == '1';
      return;
    }
    final b = _boldTag.firstMatch(t);
    if (b != null) {
      // `\b1` is bold, `\b0` is not, and `\b700` is a weight.
      final weight = int.tryParse(b.group(1)!) ?? 0;
      endRun();
      bold = weight == 1 || weight >= 600;
      return;
    }
    if (t.startsWith('r')) {
      endRun();
      italic = false;
      bold = false;
      return;
    }
    final an = _alignTag.firstMatch(t);
    if (an != null) {
      top ??= int.parse(an.group(1)!) >= 7;
      return;
    }
    final a = _oldAlignTag.firstMatch(t);
    if (a != null) {
      // The old numbering: 5, 6 and 7 are the top row.
      final n = int.parse(a.group(1)!);
      top ??= n >= 5 && n <= 7;
      return;
    }
    final p = _drawTag.firstMatch(t);
    if (p != null) drawing = int.parse(p.group(1)!) > 0;
  }

  for (var at = 0; at < event.length; at++) {
    final c = event[at];
    if (c == '{') {
      final close = event.indexOf('}', at + 1);
      if (close > 0) {
        event.substring(at + 1, close).split(r'\').skip(1).forEach(tag);
        at = close;
        continue;
      }
    } else if (c == r'\' && at + 1 < event.length) {
      final next = event[at + 1];
      if (next == 'N') {
        endLine();
        at++;
        continue;
      }
      if (next == 'n' || next == 'h') {
        // A soft break is a space unless the line is too long; `\h` is a space that holds.
        if (!drawing) text.write(next == 'h' ? ' ' : ' ');
        at++;
        continue;
      }
    }
    if (!drawing) text.write(c);
  }
  endLine();

  for (final line in found) {
    final trimmed = _trimmed(line);
    if (trimmed.isNotEmpty) out.add(SubtitleLine(List.unmodifiable(trimmed), top: top ?? false));
  }
}

/// [runs] without the spaces at either end of the line, and without runs that were only
/// spaces.
List<SubtitleRun> _trimmed(List<SubtitleRun> runs) {
  final out = [...runs];
  while (out.isNotEmpty && out.first.text.trimLeft().isEmpty) {
    out.removeAt(0);
  }
  while (out.isNotEmpty && out.last.text.trimRight().isEmpty) {
    out.removeLast();
  }
  if (out.isEmpty) return out;
  final first = out.first;
  out[0] = SubtitleRun(first.text.trimLeft(), italic: first.italic, bold: first.bold);
  final last = out.last;
  out[out.length - 1] = SubtitleRun(last.text.trimRight(), italic: last.italic, bold: last.bold);
  return out;
}

/// Plain text as a cue: every line one unstyled run, at the usual place.
SubtitleCue plainSubtitleCue(String text) {
  final lines = [
    for (final l in text.split(RegExp(r'\r?\n')))
      if (l.trim().isNotEmpty) SubtitleLine([SubtitleRun(l.trim())]),
  ];
  return lines.isEmpty ? SubtitleCue.empty : SubtitleCue(List.unmodifiable(lines));
}

final RegExp _spaces = RegExp(r'[\s ]+');

String _folded(String s) => s.replaceAll(_spaces, ' ').trim();

/// What to draw now, from mpv's two reports of the same subtitle: [plain] (`sub-text`, which
/// every libmpv has) and [ass] (`sub-text-ass`, null where this build has none).
///
/// The two arrive one after the other, and the styled one stops arriving when subtitles are
/// switched off. So the plain text decides WHETHER there is something to draw and what it
/// says; the styled form is used only when its words are those same words. A styled report
/// that is stale, missing or not understood costs the italics, never the line.
SubtitleCue subtitleCueFrom({required String plain, String? ass}) {
  final words = _folded(plain);
  if (words.isEmpty) return SubtitleCue.empty;
  if (ass != null) {
    final styled = parseSubTextAss(ass);
    if (!styled.isEmpty && _folded(styled.text) == words) return styled;
  }
  return plainSubtitleCue(plain);
}

const Set<String> _plainTextCodecs = {'subrip', 'srt', 'mov_text', 'webvtt', 'text'};
const Set<String> _styledCodecs = {'ass', 'ssa'};

/// A subtitle format that is words and line breaks, with nothing libass is needed for.
bool isPlainTextSubtitle(String? codec) => _plainTextCodecs.contains(codec?.toLowerCase());

/// A subtitle format with its own fonts, colours and positions.
bool isStyledSubtitle(String? codec) => _styledCodecs.contains(codec?.toLowerCase());

/// Android: whether Flutter draws the selected subtitle (mpv's own drawing is then hidden).
///
/// * [bitmap] subtitles are pictures: only mpv can show them.
/// * [otherScript]: the text is in a script the one font libass has cannot draw (Arabic,
///   Hindi, CJK …). Flutter draws it even when the track is styled; boxes are worse than lost
///   styling.
/// * Styled tracks stay with libass.
/// * Plain text tracks go to Flutter, and so does a file Marquee [attached] itself whose
///   format mpv has not named yet (what the app finds and downloads is plain text).
bool subtitleDrawnByFlutter({
  required bool selected,
  required bool bitmap,
  required String? codec,
  required bool attached,
  required bool otherScript,
}) {
  if (!selected || bitmap) return false;
  if (otherScript) return true;
  if (isStyledSubtitle(codec)) return false;
  return attached || isPlainTextSubtitle(codec);
}
