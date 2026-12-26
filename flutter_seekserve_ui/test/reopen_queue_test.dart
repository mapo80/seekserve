import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:flutter_seekserve_ui/src/player/ss_reopen_queue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

// Serializes open like media_kit's NativePlayer, without a decoder or network.
class _SerialPlayer extends Fake implements PlatformPlayer {
  final opened = <int>[];
  Future<void> _tail = Future.value();

  @override
  Future<void> open(Playable playable, {bool play = true}) {
    final target = (playable as Media).start!;
    return _tail = _tail.then((_) async {
      opened.add(target.inSeconds);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  }
}

void main() {
  late SsPlayerTimeline timeline;
  late SsReopenQueue queue;
  setUp(() {
    timeline = SsPlayerTimeline();
    queue = SsReopenQueue(timeline);
  });
  tearDown(() {
    queue.dispose();
    timeline.dispose();
  });

  testWidgets('eight rapid skips reach 80 s with just two serial opens', (
    tester,
  ) async {
    final platform = _SerialPlayer();
    final player = Player(platformPlayer: platform);
    final restored = <int>[];
    final jobs = <Future<void>>[];
    for (var i = 1; i <= 8; i++) {
      final target = timeline.skip(const Duration(seconds: 10));
      jobs.add(
        queue.run(
          target,
          () => player.open(Media('http://127.0.0.1/video', start: target)),
          (current) async => restored.add(target.inSeconds),
        ),
      );
    }
    expect(timeline.position.inSeconds, 80);
    await tester.pump();
    expect(platform.opened, [10]);
    var elapsed = 0;
    while (timeline.isReopening && elapsed < 200) {
      await tester.pump(const Duration(milliseconds: 20));
      elapsed += 20;
    }
    await Future.wait(jobs);
    debugPrint(
      '8 skips, simulated serial open 20ms, elapsed ${elapsed}ms, opens ${platform.opened}, restores $restored',
    );
    expect(platform.opened, [10, 80]);
    expect(restored, [80]);
    expect(elapsed, 40);
  });

  test('a stale stop and arrival cannot move the latest target', () async {
    final first = Completer<void>();
    final last = Completer<void>();
    final jobs = [
      queue.run(const Duration(seconds: 10), () => first.future, (_) async {}),
      queue.run(const Duration(seconds: 20), () {
        expect(queue.superseded, isFalse);
        return last.future;
      }, (_) async {}),
    ];
    expect(queue.superseded, isTrue);
    timeline.heardPosition(Duration.zero);
    timeline.heardPosition(const Duration(seconds: 10));
    first.complete();
    await jobs.first;
    expect(timeline.position.inSeconds, 20);
    last.complete();
    await jobs.last;
    expect(timeline.position.inSeconds, 20);
  });

  test('disposing invalidates the queued open and both restores', () async {
    final first = Completer<void>();
    final opens = <int>[];
    final restores = <int>[];
    final jobs = [
      for (var i = 1; i <= 2; i++)
        queue.run(Duration(seconds: i), () async {
          opens.add(i);
          await first.future;
        }, (_) async => restores.add(i)),
    ];
    queue.dispose();
    first.complete();
    await Future.wait(jobs);
    expect(opens, [1]);
    expect(restores, isEmpty);
  });

  test('a slow track restore never blocks a jump or overwrites it', () async {
    final loading = Completer<void>();
    final started = Completer<void>();
    final restored = <int>[];
    final first = queue.run(const Duration(seconds: 10), () async {}, (
      current,
    ) async {
      started.complete();
      await loading.future;
      if (current()) restored.add(10);
    });
    await started.future;
    await queue.run(
      const Duration(seconds: 20),
      () async {},
      (_) async => restored.add(20),
    );
    loading.complete();
    await first;
    expect(restored, [20]);
  });
}
