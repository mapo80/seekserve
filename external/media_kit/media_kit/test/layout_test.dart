import 'dart:io';
import 'package:test/test.dart';

void main() {
  test('native package omits web player, JS assets and screenshot codecs', () {
    final spec = File('pubspec.yaml').readAsStringSync();
    for (final entry in ['assets/web/', '  web:', '  image:', '  http:']) {
      expect(spec, isNot(contains(entry)));
    }
    expect(Directory('lib/src/player/web').existsSync(), isFalse);
  });
}
