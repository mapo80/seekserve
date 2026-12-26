// Run this file explicitly in two Flutter processes. See
// docs/benchmarks/subtitle-preferences.md for the temporary directory setup.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve_app/subtitle_preference.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final mode = Platform.environment['SEEKSERVE_SUBTITLE_TEST_STAGE'];
  final dir = Platform.environment['SEEKSERVE_SUBTITLE_TEST_DIR'];
  if (dir == null || dir.isEmpty || (mode != 'write' && mode != 'read')) {
    throw StateError(
      'Provide a private test directory and a write or read stage.',
    );
  }
  test('standalone Flutter process $mode', () async {
    final file = File('$dir/size');
    final preference = SubtitlePreference(file);
    final seen = <double>[];
    void read() => seen.add(preference.value);
    try {
      expect(preference.value, 1.0);
      preference.addListener(read);
      await preference.restore();
      if (mode == 'write') {
        expect(await file.exists(), isFalse);
        expect(seen, isEmpty);
        preference.value = 1.15;
        preference.value = 1.35;
        preference.didChangeAppLifecycleState(AppLifecycleState.paused);
        await preference.flush();
      } else {
        expect(seen, [1.35]);
      }
      expect(preference.value, 1.35);
      expect(await file.readAsString(), '135');
      expect(await File('${file.path}.tmp').exists(), isFalse);
      stdout.writeln('PASS process=$pid mode=$mode value=${preference.value}');
    } finally {
      preference.removeListener(read);
      preference.dispose();
    }
  });
}
