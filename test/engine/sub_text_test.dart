import 'package:marquee/engine/sub_text.dart';
import 'package:test/test.dart';

const _plain = SubtitleRun.new;
SubtitleRun _i(String t) => SubtitleRun(t, italic: true);
SubtitleRun _b(String t) => SubtitleRun(t, bold: true);

void main() {
  group('mpv\'s ASS text as styled runs', () {
    test('plain words are one run on one line', () {
      final cue = parseSubTextAss('Where is he?');
      expect(cue.lines, [
        const SubtitleLine([SubtitleRun('Where is he?')]),
      ]);
      expect(cue.text, 'Where is he?');
      expect(cue.isEmpty, isFalse);
    });

    test('an SRT\'s <i> arrives as \\i1 … \\i0 and becomes an italic run', () {
      final cue = parseSubTextAss(r'He said {\i1}never{\i0} again.');
      expect(cue.lines.single.runs, [_plain('He said '), _i('never'), _plain(' again.')]);
      expect(cue.text, 'He said never again.');
    });

    test('bold, by switch and by weight', () {
      expect(parseSubTextAss(r'{\b1}LOUD{\b0} quiet').lines.single.runs, [
        _b('LOUD'),
        _plain(' quiet'),
      ]);
      expect(parseSubTextAss(r'{\b700}heavy{\b400} light').lines.single.runs, [
        _b('heavy'),
        _plain(' light'),
      ]);
      expect(parseSubTextAss(r'{\b1}on{\b} off').lines.single.runs, [_b('on'), _plain(' off')]);
    });

    test('italic and bold together, in one tag block', () {
      final cue = parseSubTextAss(r'{\i1\b1}both{\i0} bold{\b0} none');
      expect(cue.lines.single.runs, [
        const SubtitleRun('both', italic: true, bold: true),
        _b(' bold'),
        _plain(' none'),
      ]);
    });

    test('\\N breaks the line and the style carries over it', () {
      final cue = parseSubTextAss(r'{\i1}First line\NSecond line{\i0}');
      expect(cue.lines, [
        SubtitleLine([_i('First line')]),
        SubtitleLine([_i('Second line')]),
      ]);
      expect(cue.text, 'First line\nSecond line');
    });

    test('\\r puts the style back', () {
      final cue = parseSubTextAss(r'{\i1\b1}styled{\r} plain{\rAlt} still plain');
      expect(cue.lines.single.runs, [
        const SubtitleRun('styled', italic: true, bold: true),
        _plain(' plain still plain'),
      ]);
    });

    test('a soft break is a space and \\h a space that holds', () {
      expect(parseSubTextAss(r'one\ntwo').text, 'one two');
      expect(parseSubTextAss(r'one\htwo').text, 'one\u00A0two');
    });

    test('\\an8 sends the line to the top; other places stay where Settings puts them', () {
      final top = parseSubTextAss(r'{\an8}A sign overhead');
      expect(top.lines.single.top, isTrue);
      expect(top.top.single.text, 'A sign overhead');
      expect(top.bottom, isEmpty);
      for (final n in [7, 9]) {
        expect(parseSubTextAss('{\\an$n}x').lines.single.top, isTrue, reason: 'an$n');
      }
      for (final n in [1, 2, 3, 4, 5, 6]) {
        expect(parseSubTextAss('{\\an$n}x').lines.single.top, isFalse, reason: 'an$n');
      }
      // The old numbering (\a): 5, 6 and 7 are the top row.
      expect(parseSubTextAss(r'{\a6}x').lines.single.top, isTrue);
      expect(parseSubTextAss(r'{\a2}x').lines.single.top, isFalse);
    });

    test('the place holds for every line of its event, wherever the tag stands', () {
      final cue = parseSubTextAss(r'one\N{\an8}two');
      expect(cue.lines.map((l) => l.top), [true, true]);
      // The first alignment wins, as in libass.
      expect(parseSubTextAss(r'{\an8}x{\an2}y').lines.single.top, isTrue);
    });

    test('two subtitles on screen at once keep their own place and their own style', () {
      final cue = parseSubTextAss('{\\an8}{\\i1}Radio: stay indoors\nWhat did it say?');
      expect(cue.lines, [
        SubtitleLine([_i('Radio: stay indoors')], top: true),
        const SubtitleLine([SubtitleRun('What did it say?')]),
      ]);
      expect(cue.top.single.text, 'Radio: stay indoors');
      expect(cue.bottom.single.text, 'What did it say?');
      expect(parseSubTextAss('a\r\nb').lines, hasLength(2));
    });

    test('every other tag is dropped: colours, fonts, positions, fades, comments', () {
      final cue = parseSubTextAss(
        r'{\c&H00FFFF&\fnArial\fs32\pos(320,40)\fad(200,200)\bord2\blur1\be1}Yellow{\u1} text{note}',
      );
      expect(cue.lines.single.runs, [_plain('Yellow text')]);
      expect(cue.lines.single.top, isFalse);
    });

    test('vector drawings are not words', () {
      expect(parseSubTextAss(r'{\p1}m 0 0 l 100 0 100 100 0 100{\p0}').isEmpty, isTrue);
      expect(parseSubTextAss(r'{\p1}m 0 0 l 10 0{\p0}Caption').text, 'Caption');
      expect(parseSubTextAss(r'{\p2}m 0 0\Nl 9 9\h1{\p0}after').text, 'after');
    });

    test('a brace that never closes and a stray backslash are just text', () {
      expect(parseSubTextAss(r'a {b').text, 'a {b');
      expect(parseSubTextAss(r'C:\path').text, r'C:\path');
      expect(parseSubTextAss('ends with \\').text, r'ends with \');
    });

    test('spaces at the ends of a line and lines of nothing are dropped', () {
      final cue = parseSubTextAss(r'  {\i1} hello {\i0}  \N   \N{\b1}{\b0}\Nlast  ');
      expect(cue.lines, [
        SubtitleLine([_i('hello')]),
        const SubtitleLine([SubtitleRun('last')]),
      ]);
      expect(parseSubTextAss('').isEmpty, isTrue);
      expect(parseSubTextAss(r'{\i1}{\i0}'), SubtitleCue.empty);
    });

    test('neighbouring runs in the same style are one run', () {
      final cue = parseSubTextAss(r'{\i1}one {\i1}two{\c&HFFFFFF&} three');
      expect(cue.lines.single.runs, [_i('one two three')]);
    });
  });

  group('plain text as a cue', () {
    test('is unstyled lines at the usual place', () {
      final cue = plainSubtitleCue('  First \n\n Second  ');
      expect(cue.lines, [
        const SubtitleLine([SubtitleRun('First')]),
        const SubtitleLine([SubtitleRun('Second')]),
      ]);
      expect(cue.top, isEmpty);
      expect(plainSubtitleCue('  \n ').isEmpty, isTrue);
    });
  });

  group('what to draw now', () {
    test('is the styled form when it says the same words as the plain text', () {
      final cue = subtitleCueFrom(
        plain: 'He said never\nagain.',
        ass: r'He said {\i1}never{\i0}\Nagain.',
      );
      expect(cue.lines.first.runs, [_plain('He said '), _i('never')]);
      expect(cue.lines, hasLength(2));
    });

    test('is nothing when mpv shows no text, whatever the styled form still says', () {
      // The styled property stops reporting when subtitles are switched off.
      expect(subtitleCueFrom(plain: '', ass: r'{\i1}stale line'), SubtitleCue.empty);
      expect(subtitleCueFrom(plain: '  \n', ass: null), SubtitleCue.empty);
    });

    test('is the plain text when the styled form is for another line', () {
      final cue = subtitleCueFrom(plain: 'The new line', ass: r'{\i1}The old line');
      expect(cue, plainSubtitleCue('The new line'));
    });

    test('is the plain text when this libmpv has no styled form, or an empty one', () {
      expect(subtitleCueFrom(plain: 'Hello\nthere'), plainSubtitleCue('Hello\nthere'));
      expect(subtitleCueFrom(plain: 'Hello', ass: ''), plainSubtitleCue('Hello'));
    });

    test('compares words, not spacing', () {
      final cue = subtitleCueFrom(plain: 'one two\nthree', ass: r'{\an8}one\htwo\N  three ');
      expect(cue.lines.every((l) => l.top), isTrue);
    });
  });

  group('who draws the subtitle on Android', () {
    bool drawn({
      bool selected = true,
      bool bitmap = false,
      String? codec,
      bool attached = false,
      bool otherScript = false,
    }) => subtitleDrawnByFlutter(
      selected: selected,
      bitmap: bitmap,
      codec: codec,
      attached: attached,
      otherScript: otherScript,
    );

    test('Flutter draws plain text subtitles', () {
      for (final codec in ['subrip', 'SubRip', 'srt', 'mov_text', 'webvtt', 'text']) {
        expect(drawn(codec: codec), isTrue, reason: codec);
        expect(isPlainTextSubtitle(codec), isTrue, reason: codec);
      }
    });

    test('libass keeps styled subtitles', () {
      for (final codec in ['ass', 'ssa', 'ASS']) {
        expect(drawn(codec: codec), isFalse, reason: codec);
        expect(drawn(codec: codec, attached: true), isFalse, reason: 'an attached .$codec');
        expect(isStyledSubtitle(codec), isTrue, reason: codec);
      }
      expect(isStyledSubtitle('subrip'), isFalse);
      expect(isStyledSubtitle(null), isFalse);
    });

    test('mpv keeps picture subtitles, whatever else is known', () {
      expect(drawn(bitmap: true, codec: 'hdmv_pgs_subtitle'), isFalse);
      expect(drawn(bitmap: true, codec: 'dvd_subtitle', otherScript: true), isFalse);
      expect(drawn(bitmap: true, attached: true), isFalse);
    });

    test('Flutter draws every file Marquee attached, before mpv has named its format', () {
      expect(drawn(attached: true), isTrue);
      expect(drawn(attached: true, codec: 'subrip'), isTrue);
    });

    test('an embedded track of unknown format stays with libass', () {
      expect(drawn(), isFalse);
      expect(drawn(codec: 'eia_608'), isFalse);
      expect(isPlainTextSubtitle(null), isFalse);
    });

    test('a script the bundled font lacks goes to Flutter even when styled', () {
      expect(drawn(codec: 'ass', otherScript: true), isTrue);
      expect(drawn(otherScript: true), isTrue);
    });

    test('nothing is drawn by Flutter while subtitles are off', () {
      expect(drawn(selected: false, codec: 'subrip'), isFalse);
      expect(drawn(selected: false, otherScript: true, attached: true), isFalse);
    });
  });

  group('value types', () {
    test('runs, lines and cues compare by what they hold', () {
      expect(const SubtitleRun('a', italic: true), const SubtitleRun('a', italic: true));
      expect(const SubtitleRun('a', italic: true), isNot(const SubtitleRun('a')));
      expect(const SubtitleRun('a', bold: true), isNot(const SubtitleRun('a')));
      expect(const SubtitleRun('a').hashCode, const SubtitleRun('a').hashCode);
      expect(SubtitleLine([_i('a')]), SubtitleLine([_i('a')]));
      expect(SubtitleLine([_i('a')]), isNot(SubtitleLine([_i('a')], top: true)));
      expect(SubtitleLine([_i('a')]), isNot(SubtitleLine([_i('a'), _b('b')])));
      expect(SubtitleLine([_i('a')]), isNot(SubtitleLine([_b('a')])));
      expect(SubtitleLine([_i('a')]).hashCode, SubtitleLine([_i('a')]).hashCode);
      expect(parseSubTextAss(r'x\Ny'), parseSubTextAss(r'x\Ny'));
      expect(parseSubTextAss(r'x\Ny'), isNot(parseSubTextAss('x')));
      expect(parseSubTextAss(r'x\Ny'), isNot(parseSubTextAss(r'x\Nz')));
      expect(parseSubTextAss('x').hashCode, parseSubTextAss('x').hashCode);
    });

    test('print readably in a failed test', () {
      final cue = parseSubTextAss(r'{\an8}{\i1}a{\i0}{\b1}b');
      expect(cue.toString(), 'SubtitleCue([^[/"a", *"b"]])');
    });
  });
}
