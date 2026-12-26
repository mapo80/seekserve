import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'FFI events release every native buffer and drain before listener shutdown',
    () async {
      final dir = Directory.systemTemp.createTempSync('seekserve-events-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final library =
          '${dir.path}/libseekserve.${Platform.isMacOS ? "dylib" : "so"}';
      final build = await Process.run('c++', [
        '-std=c++17',
        '-fPIC',
        '-pthread',
        Platform.isMacOS ? '-dynamiclib' : '-shared',
        'test/native/event_fixture.cpp',
        '-o',
        library,
      ]);
      expect(build.exitCode, 0, reason: build.stderr.toString());

      // A separate VM keeps the fixture out of the Flutter test process.
      // It must exit on its own once all NativeCallable listeners close.
      final root = Platform.environment['FLUTTER_ROOT'];
      final probe = await Process.start(
        root == null ? 'dart' : '$root/bin/cache/dart-sdk/bin/dart',
        ['test/native/event_probe.dart', library],
        environment: {if (Platform.isLinux) 'LD_LIBRARY_PATH': dir.path},
      );
      final output = probe.stdout.transform(utf8.decoder).join();
      final errors = probe.stderr.transform(utf8.decoder).join();
      final result = await probe.exitCode.timeout(
        const Duration(seconds: 20),
        onTimeout: () {
          probe.kill();
          throw StateError('The event probe did not exit after disposal');
        },
      );
      expect(result, 0, reason: '${await output}\n${await errors}');
    },
    skip: !Platform.isMacOS && !Platform.isLinux,
  );
}
