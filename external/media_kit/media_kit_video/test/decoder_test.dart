import 'dart:ffi';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/src/player/native/core/native_library.dart';
import 'package:media_kit_video/src/utils/query_decoders.dart';

void main() {
  test('failed lookups retry and driver field order cannot hide H.264', () {
    final dir = Directory.systemTemp.createTempSync('seekserve_decoder_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/test_decoder.so';
    final cc = Process.runSync(
        'cc', ['-fPIC', '-shared', 'test/decoder_double.c', '-o', path]);
    expect(cc.exitCode, 0, reason: cc.stderr.toString());
    NativeLibrary.ensureInitialized(libmpv: path);
    int count(String key) => DynamicLibrary.open(path)
        .lookupFunction<Int32 Function(), int Function()>(key)();
    expect(hasH264Decoder(1), isFalse);
    expect(hasH264Decoder(2), isFalse);
    expect(hasH264Decoder(3), isTrue);
    expect(hasH264Decoder(4), isTrue);
    expect(count('property_reads'), 3);
    expect(count('property_releases'), 2);
  });
}
