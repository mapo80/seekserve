import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// Where the player is, as everyone above it reads it (app BUG-835 and
/// BUG-836): the subtitles heard from the audio, the position told to the
/// app, the seek bar and the ±10 s buttons. A jump while the video waits for
/// data opens the stream again, and media_kit's `open()` first stops the
/// player: position and length go to 0 before the new file is loaded. Those
/// zeros are not a point the player was at.
void main() {
  const minute = Duration(minutes: 1);
  const film = Duration(minutes: 90);
  const tenSeconds = Duration(seconds: 10);

  late List<Duration> positions;
  late List<Duration> durations;

  SsPlayerTimeline timeline({Duration startAt = Duration.zero}) {
    final t = SsPlayerTimeline(startAt: startAt);
    t.positions.listen(positions.add);
    t.durations.listen(durations.add);
    return t;
  }

  /// A film playing from [from], one point per second.
  void play(SsPlayerTimeline t, Duration from, int seconds) {
    for (var s = 1; s <= seconds; s++) {
      t.heardPosition(from + Duration(seconds: s));
    }
  }

  /// What media_kit's `stop()` says, inside `open()`.
  void stopped(SsPlayerTimeline t) => t
    ..heardPosition(Duration.zero)
    ..heardDuration(Duration.zero);

  setUp(() {
    positions = [];
    durations = [];
  });

  test('a film from the beginning: every point passes, 0:00 included', () async {
    final t = timeline()
      ..heardDuration(film)
      ..heardPosition(Duration.zero);
    play(t, Duration.zero, 2);
    await pumpEventQueue();
    expect(positions, [Duration.zero, const Duration(seconds: 1), const Duration(seconds: 2)]);
    expect(durations, [film]);
    expect(t.position, const Duration(seconds: 2));
    expect(t.duration, film);
  });

  test('while the stream opens again nothing passes: the player is where it '
      'goes, and the length stays', () async {
    final t = timeline()..heardDuration(film);
    play(t, minute * 20, 3);
    t.reopen(minute * 50);
    stopped(t);
    await pumpEventQueue();
    expect(positions.last, minute * 20 + const Duration(seconds: 3));
    expect(durations, [film]);
    expect(t.position, minute * 50);
    expect(t.duration, film);
    expect(t.isReopening, isTrue);
  });

  test('once open() returns, the zeros still do not pass until the player '
      'is there', () async {
    final t = timeline()..heardDuration(film);
    play(t, minute * 20, 1);
    final reopen = t.reopen(minute * 50);
    t.opened(reopen);
    expect(t.isReopening, isFalse);
    stopped(t);
    t
      ..heardDuration(film)
      ..heardPosition(minute * 50);
    await pumpEventQueue();
    expect(positions, [minute * 20 + const Duration(seconds: 1), minute * 50]);
    expect(durations, isNot(contains(Duration.zero)));
    // There: a jump to the beginning afterwards is a real 0:00.
    t.heardPosition(Duration.zero);
    await pumpEventQueue();
    expect(positions.last, Duration.zero);
  });

  test('an old point that arrives after the reopen began does not open the '
      'way to the zeros', () async {
    final t = timeline()..heardDuration(film);
    play(t, minute * 20, 1);
    final reopen = t.reopen(minute * 50);
    // Late, from the file being closed.
    t.heardPosition(minute * 20 + const Duration(seconds: 2));
    t.opened(reopen);
    t.heardPosition(Duration.zero);
    await pumpEventQueue();
    expect(positions, [minute * 20 + const Duration(seconds: 1)]);
    expect(t.position, minute * 50);
  });

  test('the first point of the new file, heard before open() returns, is '
      'not lost', () async {
    final t = timeline()..heardDuration(film);
    play(t, minute * 20, 1);
    final reopen = t.reopen(minute * 50);
    stopped(t);
    t
      ..heardDuration(film + minute)
      ..heardPosition(minute * 50);
    await pumpEventQueue();
    expect(positions, [minute * 20 + const Duration(seconds: 1)]);
    t.opened(reopen);
    await pumpEventQueue();
    expect(positions.last, minute * 50);
    expect(durations.last, film + minute);
    expect(t.position, minute * 50);
  });

  test('a reopen at the beginning lets 0:00 pass once open', () async {
    final t = timeline()..heardDuration(film);
    play(t, minute * 20, 1);
    final reopen = t.reopen(Duration.zero);
    t.heardPosition(Duration.zero);
    t.opened(reopen);
    t.heardPosition(Duration.zero);
    await pumpEventQueue();
    expect(positions, [minute * 20 + const Duration(seconds: 1), Duration.zero]);
  });

  test('a reopen at the beginning of a film resumed further on, before it '
      'got there, lets 0:00 pass', () async {
    final t = timeline(startAt: minute * 23)..heardPosition(Duration.zero);
    final reopen = t.reopen(Duration.zero);
    t.heardPosition(Duration.zero);
    t.opened(reopen);
    t.heardPosition(Duration.zero);
    await pumpEventQueue();
    expect(positions, [Duration.zero]);
  });

  test('two reopens in a row: the first that returns does not open the way', () async {
    final t = timeline()..heardDuration(film);
    play(t, minute * 20, 1);
    final first = t.reopen(minute * 50);
    final second = t.reopen(minute * 60);
    t.opened(first);
    expect(t.isReopening, isTrue);
    t.heardPosition(Duration.zero);
    await pumpEventQueue();
    expect(positions, [minute * 20 + const Duration(seconds: 1)]);
    t.opened(second);
    t.heardPosition(Duration.zero);
    t.heardPosition(minute * 60);
    await pumpEventQueue();
    expect(positions.last, minute * 60);
    expect(positions, hasLength(2));
  });

  test('a film asked to start further on: the 0:00 before it gets there '
      'does not pass, and the player is at its starting point', () async {
    final t = timeline(startAt: minute * 23);
    stopped(t);
    expect(t.position, minute * 23);
    t
      ..heardDuration(film)
      ..heardPosition(minute * 23);
    await pumpEventQueue();
    expect(positions, [minute * 23]);
    expect(durations, [film]);
  });

  test('+10 s and -10 s while the stream opens again count from where it '
      'goes: two taps are two (BUG-836)', () {
    final t = timeline()..heardDuration(film);
    play(t, minute * 20, 1);
    t.reopen(minute * 30);
    stopped(t);
    expect(t.skip(tenSeconds), minute * 30 + tenSeconds);
    expect(t.skip(-tenSeconds), minute * 30 - tenSeconds);
    t.reopen(t.skip(tenSeconds));
    expect(t.skip(tenSeconds), minute * 30 + tenSeconds * 2);
  });

  test('+10 s before a resumed film got to its point counts from there, '
      'not from 0:00 (BUG-836)', () {
    final t = timeline(startAt: minute * 23);
    stopped(t);
    expect(t.skip(tenSeconds), minute * 23 + tenSeconds);
  });

  test('+10 s stops at the end of the film and -10 s at its beginning', () {
    final t = timeline()..heardDuration(film);
    t.heardPosition(film - const Duration(seconds: 3));
    expect(t.skip(tenSeconds), film);
    t.heardPosition(const Duration(seconds: 4));
    expect(t.skip(-tenSeconds), Duration.zero);
  });

  test('+10 s with the length not known yet goes ahead, not back to 0:00', () {
    final t = timeline()..heardPosition(minute);
    expect(t.skip(tenSeconds), minute + tenSeconds);
  });

  test('a late word after dispose changes nothing and does not throw', () async {
    final t = timeline()..heardDuration(film);
    play(t, minute * 20, 1);
    final reopen = t.reopen(minute * 50);
    t.dispose();
    expect(() {
      t
        ..heardPosition(minute * 50)
        ..heardDuration(film + minute)
        ..opened(reopen);
    }, returnsNormally);
    await pumpEventQueue();
    expect(positions, [minute * 20 + const Duration(seconds: 1)]);
    expect(durations, [film]);
  });
}
