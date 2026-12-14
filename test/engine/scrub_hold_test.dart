// The pause that lasts as long as a scrub: a playing film is paused while a hand holds the
// seek bar and plays on when the hand lets go, unless something paused it on purpose in
// between (headphones unplugged, a call, the sleep timer, the app going unseen).
import 'package:marquee/engine/scrub_hold.dart';
import 'package:test/test.dart';

void main() {
  test('a playing film is paused for the scrub and plays on when it ends', () {
    final hold = ScrubHold();
    expect(hold.active, isFalse);
    expect(hold.begin(playing: true), isTrue, reason: 'pause it now');
    expect(hold.active, isTrue);
    expect(hold.resumes, isTrue);
    expect(hold.end(), isTrue);
    expect(hold.active, isFalse);
    expect(hold.resumes, isFalse);
  });

  test('a paused film is left paused', () {
    final hold = ScrubHold();
    expect(hold.begin(playing: false), isFalse);
    expect(hold.active, isTrue);
    expect(hold.resumes, isFalse);
    expect(hold.end(), isFalse);
  });

  test('a second hand on a film already held changes nothing', () {
    final hold = ScrubHold()..begin(playing: true);
    // The film is paused by now: read again, it would say "was not playing".
    expect(hold.begin(playing: false), isFalse);
    expect(hold.end(), isTrue);
  });

  test('a pause on purpose during the scrub leaves the film paused when it ends', () {
    final hold = ScrubHold()..begin(playing: true);
    expect(hold.pausedOnPurpose(), isTrue);
    expect(hold.active, isTrue, reason: 'the hand is still on the bar');
    expect(hold.resumes, isFalse);
    expect(hold.pausedOnPurpose(), isFalse, reason: 'said once');
    expect(hold.end(), isFalse);
  });

  test('a pause on purpose with no scrub, or on a film that was paused, is nothing new', () {
    final hold = ScrubHold();
    expect(hold.pausedOnPurpose(), isFalse);
    expect(hold.active, isFalse);
    hold.begin(playing: false);
    expect(hold.pausedOnPurpose(), isFalse);
    expect(hold.end(), isFalse);
  });

  test('the next scrub starts from what the film is doing then', () {
    final hold = ScrubHold()
      ..begin(playing: true)
      ..pausedOnPurpose()
      ..end();
    expect(hold.begin(playing: true), isTrue);
    expect(hold.end(), isTrue);
  });

  test('a new film holds nothing', () {
    final hold = ScrubHold()
      ..begin(playing: true)
      ..reset();
    expect(hold.active, isFalse);
    expect(hold.end(), isFalse);
  });
}
