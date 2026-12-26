import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:playerlab/plan.dart';

void main() {
  test(
    'an open waits for selection and uses only the returned loopback URL',
    () async {
      final source = 'http://127.0.0.1:8899/stream/${'a' * 40}/0?token=lab';
      for (final returned in [
        source,
        'http://example.org/stream/${'a' * 40}/0',
        'http://127.0.0.1:8899/select',
        '',
        'x' * 1025,
      ]) {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final events = <String>[];
        try {
          final ready = server.first.then((s) async {
            events.add('selected');
            await Future<void>.delayed(const Duration(milliseconds: 5));
            s.write(returned);
            await s.flush();
            await s.close();
            s.destroy();
          });
          final plan = Plan({'url': 'http://127.0.0.1:${server.port}/select'});
          final selected = plan.selectedUrl((s) async => events.add(s));
          if (returned == source) {
            expect(await selected, source);
          } else {
            await expectLater(selected, throwsFormatException);
          }
          await ready;
          expect(events, ['TAP', 'selected']);
        } finally {
          await server.close();
        }
      }
    },
  );
  const seed = {'url': 'http://127.0.0.1:8765/seed.mp4'};
  test('the subtitle chart is isolated from timing and command trials', () {
    expect(() => Plan({...seed, 'mode': 'captions'}), returnsNormally);
    for (final other in [
      {'seeks': '0'},
      {'cycles': 2},
      {'options': 'cache=no'},
      {'diagnostics': true},
      {'start': 1000},
    ]) {
      expect(
        () => Plan({...seed, ...other, 'mode': 'captions'}),
        throwsFormatException,
      );
    }
  });
  test('local synthetic clip, absolute seek sequence and delay', () {
    final plan = Plan({...seed, 'seeks': '15000,0,5000', 'delay': 350});
    expect(plan.seeks, [15000, 0, 5000]);
    expect(plan.delay, 350);
    expect(plan.direct, isFalse);
    expect(plan.cycles, 1);
  });
  test('reject malformed or non-loopback sources', () {
    for (final url in [
      'file:///tmp/seed.mp4',
      'http://127.0.0.1.example.org/',
      'https://example.org/',
    ]) {
      expect(() => Plan({'url': url}), throwsFormatException);
    }
  });
  test(
    'real UI gestures are isolated from scripted command and leak tests',
    () {
      expect(() => Plan({...seed, 'mode': 'ui'}), returnsNormally);
      for (final other in [
        {'seeks': '1000'},
        {'cycles': 2},
        {'options': 'cache=no'},
        {'diagnostics': true},
      ]) {
        expect(
          () => Plan({...seed, ...other, 'mode': 'ui'}),
          throwsFormatException,
        );
      }
    },
  );
  test('accept controlled direct options, reject unrelated settings', () {
    final plan = Plan({
      ...seed,
      'mode': 'direct',
      'options': 'cache=no,demuxer-readahead-secs=0',
    });
    expect(plan.options, {'cache': 'no', 'demuxer-readahead-secs': '0'});
    expect(
      () => Plan({...seed, 'mode': 'direct', 'options': 'script=sample'}),
      throwsFormatException,
    );
    expect(() => Plan({...seed, 'options': 'cache=no'}), throwsFormatException);
    expect(() => Plan({...seed, 'seeks': '-1'}), throwsFormatException);
  });

  test('leak cycles require SS and at least one seek', () {
    expect(() => Plan({...seed, 'cycles': 30}), throwsFormatException);
    expect(
      () => Plan({...seed, 'cycles': 0, 'seeks': '3000'}),
      throwsFormatException,
    );
    expect(
      () => Plan({...seed, 'cycles': 30, 'seeks': '3000', 'mode': 'direct'}),
      throwsFormatException,
    );
    expect(
      () => Plan({...seed, 'cycles': 30, 'seeks': '3000'}),
      returnsNormally,
    );
  });

  test(
    'thirty fresh players, disposal before each delayed checkpoint',
    () async {
      final events = <String>[];
      var opened = 0;
      await leakCycles(
        count: 30,
        active: () => true,
        play: () async {
          events.add('play');
          if (++opened == 2) throw StateError('controlled failure');
        },
        detach: () async => events.add('dispose'),
        wait: (ms) async => events.add('wait $ms'),
        log: (event) async => events.add(event),
      );
      expect(events, [
        for (var i = 1; i <= 30; i++) ...[
          'CYCLE_OPEN cycle=$i',
          'play',
          if (i == 2) 'ERROR cycle=2 type=StateError',
          'dispose',
          'CYCLE_DISPOSE cycle=$i',
          'wait 7000',
          'CYCLE_CLOSE cycle=$i',
        ],
      ]);
    },
  );
}
