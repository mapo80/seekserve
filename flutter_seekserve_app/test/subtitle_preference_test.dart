import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import 'package:flutter_seekserve_app/subtitle_preference.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a fresh app session restores subtitle size from disk', () async {
    final dir = await Directory.systemTemp.createTemp('subtitle-app-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/size');
    final first = SubtitlePreference(file);
    await first.restore();
    expect(first.value, 1.0);
    first.value = 1.35;
    await first.flush();
    first.dispose();

    final second = SubtitlePreference(file);
    addTearDown(second.dispose);
    await second.restore();
    expect(second.value, 1.35);
    expect(await file.readAsString(), '135');
  });

  test(
    'missing or corrupt data leaves the default without rewriting the file',
    () async {
      final dir = await Directory.systemTemp.createTemp('subtitle-read-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/size');
      for (final damaged in [
        <int>[],
        [255, 0],
        ...['0', '74', '137', '201', 'NaN', '1350'].map(ascii.encode),
      ]) {
        await file.writeAsBytes(damaged);
        final preference = SubtitlePreference(file);
        await preference.restore();
        expect(preference.value, 1.0, reason: '$damaged');
        preference.dispose();
        expect(await file.readAsBytes(), damaged);
      }
      for (final valid in ['75', '100', '200']) {
        await file.writeAsString(valid);
        final preference = SubtitlePreference(file);
        await preference.restore();
        expect(preference.value, int.parse(valid) / 100);
        preference.dispose();
      }
    },
  );

  test(
    'failed staging preserves the prior file and a later flush retries',
    () async {
      final dir = await Directory.systemTemp.createTemp('subtitle-write-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/size');
      await file.writeAsString('125');
      final blocked = await Directory('${file.path}.tmp').create();
      final preference = SubtitlePreference(file);
      addTearDown(preference.dispose);
      await preference.restore();
      expect(preference.value, 1.25);
      preference.value = 1.5;
      await preference.flush();
      expect(preference.value, 1.5);
      expect(await file.readAsString(), '125');
      await blocked.delete();
      await preference.flush();
      expect(await file.readAsString(), '150');
      expect(await dir.list().toList(), hasLength(1));
    },
  );

  test(
    'one late restore cannot overwrite a quick edit or notify after disposal',
    () async {
      final source = _Source();
      final stage = _Stage();
      await stage.run(() async {
        final preference = SubtitlePreference(source);
        expect(source.reads, 0);
        final load = preference.restore();
        expect(preference.restore(), same(load));
        expect(source.reads, 1);
        preference.value = 1.35;
        await preference.flush();
        source.input.add(ascii.encode('185'));
        await source.input.close();
        await load;
        expect(preference.value, 1.35);
        expect(stage.commits, ['135']);
        preference.dispose();

        final delayed = _Source();
        final closed = SubtitlePreference(delayed);
        final pending = closed.restore();
        closed.dispose();
        delayed.input.add(ascii.encode('185'));
        await delayed.input.close();
        await pending;
        expect(stage.commits, ['135']);
      });
    },
  );

  test('an immediate reset wins even before the saved size arrives', () async {
    final source = _Source();
    final stage = _Stage();
    await stage.run(() async {
      final preference = SubtitlePreference(source);
      addTearDown(preference.dispose);
      preference.addListener(() {});
      final load = preference.restore();
      expect(preference.value, 1.0);
      // Reset can be tapped while the temporary default is still visible.
      preference.value = 1.0;
      source.input.add(ascii.encode('185'));
      await source.input.close();
      await load;
      await preference.flush();
      expect(preference.value, 1.0);
      expect(stage.commits, ['100']);
    });
  });

  testWidgets(
    'a drag saves once after idle and lifecycle changes drain edits',
    (tester) async {
      final source = _Source();
      final stage = _Stage();
      await stage.run(() async {
        final preference = SubtitlePreference(source);
        for (var step = 15; step <= 40; step++) {
          preference.value = step / 20;
          await tester.pump(const Duration(milliseconds: 8));
        }
        expect(stage.writes, isEmpty);
        await tester.pump(const Duration(milliseconds: 200));
        expect(stage.writes, ['200']);
        expect(stage.commits, ['200']);
        preference.value = 2.0;
        await tester.pump(const Duration(milliseconds: 300));
        expect(stage.writes, hasLength(1));

        preference.value = 1.35;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(stage.commits, ['200', '135']);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        preference.value = 1.25;
        preference.dispose();
        await tester.pump();
        expect(stage.commits, ['200', '135', '125']);
        await tester.pump(const Duration(seconds: 1));
        expect(stage.writes, hasLength(3));
      });
    },
  );

  test('a stalled write cannot finish after a newer selection', () async {
    final source = _Source();
    final hold = Completer<void>();
    final stage = _Stage(hold);
    await stage.run(() async {
      final preference = SubtitlePreference(source);
      preference.value = 1.25;
      final saved = preference.flush();
      await stage.started.future;
      for (final choice in [1.35, 1.5, 1.8]) {
        preference.value = choice;
        expect(preference.flush(), same(saved));
      }
      expect(stage.writes, ['125']);
      expect(stage.commits, isEmpty);
      preference.dispose();
      hold.complete();
      await saved;
      expect(stage.writes, ['125', '180']);
      expect(stage.commits, ['125', '180']);
    });
  });
}

class _Source extends Fake implements File {
  final input = StreamController<List<int>>();
  int reads = 0;
  @override
  String get path => 'size';

  @override
  Stream<List<int>> openRead([int? start, int? end]) {
    reads++;
    expectSync([start, end], [0, 4]);
    return input.stream;
  }
}

// Delay the first write without blocking a thread or relying on wall time.
class _Stage extends Fake implements File {
  _Stage([this.hold]);

  final Completer<void>? hold;
  final started = Completer<void>();
  final writes = <String>[];
  final commits = <String>[];

  Future<void> run(Future<void> Function() body) => IOOverrides.runZoned(
    body,
    createFile: (path) {
      expectSync(path, 'size.tmp');
      return this;
    },
  );

  @override
  Future<File> writeAsString(
    String data, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    expectSync(flush, isTrue);
    writes.add(data);
    if (!started.isCompleted) {
      started.complete();
      await hold?.future;
    }
    return this;
  }

  @override
  Future<File> rename(String newPath) async {
    expectSync(newPath, 'size');
    commits.add(writes.last);
    return this;
  }
}
