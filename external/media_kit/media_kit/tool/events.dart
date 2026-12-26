import 'dart:ffi';
import 'dart:io';
import 'package:media_kit/media_kit.dart';

Future<void> main(List<String> args) async {
  final lib = args.first;
  MediaKit.ensureInitialized(libmpv: lib);
  final player =
      NativePlayer(configuration: const PlayerConfiguration(async: false));
  await player.waitForPlayerInitialization;
  final emit = DynamicLibrary.open(lib)
      .lookupFunction<Void Function(IntPtr, Int32), void Function(int, int)>(
          'emit_positions');
  final h = await player.handle;
  for (int i = 0; i < 6; i++) {
    final sw = Stopwatch()..start();
    final list = player.stream.position.take(50000).toList();
    emit(h, 50000);
    final events = await list;
    final us = sw.elapsedMicroseconds;
    if (events.length != 50000 || events.last.inSeconds != 50000) exit(1);
    sw.reset();
    final media = List.generate(
        20000, (n) => Media('http://127.0.0.1:8081/stream/$i/$n'));
    final ms = sw.elapsedMicroseconds;
    if (!media.last.uri.endsWith('/19999')) exit(1);
    print('$i events_us=$us urls_us=$ms');
  }
  await player.dispose();
}
