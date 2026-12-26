import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:media_kit_video/src/video_controller/android_video_controller.dart';

class _Streams extends Fake implements PlayerStream {
  final params = StreamController<VideoParams>.broadcast();
  @override
  Stream<VideoParams> get videoParams => params.stream;
}

class _Engine extends Fake implements NativePlayer {
  @override
  final _Streams stream = _Streams();
  @override
  final release = <Future<void> Function()>[];
  @override
  bool disposed = false;
  @override
  Future<int> get handle async => 5;
  @override
  final state = PlayerState(position: const Duration(seconds: 9));
  final properties = <String, String>{};
  final seeks = <Duration>[];
  String output = 'null';
  @override
  Future<void> setProperty(String key, String value,
      {bool waitForInitialization = true}) async {
    properties[key] = value;
  }

  @override
  Future<String> getProperty(String key,
          {bool waitForInitialization = true}) async =>
      key == 'current-vo' ? output : properties[key] ?? '';
  @override
  Future<void> seek(Duration target, {bool synchronized = true}) async {
    seeks.add(target);
  }

  Future<void> shutdown() async {
    disposed = true;
    await release.single();
    await stream.params.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.alexmercerind/media_kit_video');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final disposals = <String>[];
  setUp(() {
    disposals.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'VideoOutputManager.Dispose')
        disposals.add(call.arguments['handle']);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
      'destroy cancels videoParams and cannot dispose a replacement at a reused mpv address',
      () async {
    final first = _Engine(), second = _Engine();
    const config = VideoControllerConfiguration(vo: 'gpu');
    AndroidVideoController(Player(platformPlayer: first), config);
    AndroidVideoController(Player(platformPlayer: second), config);
    expect(first.stream.params.hasListener, isTrue);
    await first.shutdown();
    expect(first.stream.params.hasListener, isFalse);
    expect(second.stream.params.hasListener, isTrue);
    await second.shutdown();
    expect(disposals.toSet(), hasLength(2));
  });

  test('ack only follows verified detachment and a new wid', () async {
    final engine = _Engine();
    final video = AndroidVideoController(Player(platformPlayer: engine),
        const VideoControllerConfiguration(vo: 'gpu'));
    const rect = Rect.fromLTWH(0, 0, 320, 180);
    expect(await video.updateSurface(rect, 5, 41), isFalse);
    engine.output = 'gpu';
    expect(await video.updateSurface(rect, 5, 42), isFalse);
    engine.output = 'null';
    expect(await video.updateSurface(rect, 5, 0), isTrue);
    expect(
        engine.seeks, [const Duration(seconds: 9), const Duration(seconds: 9)]);
    expect(engine.properties['vo'], 'null');
    expect(engine.properties['wid'], '0');
    await engine.shutdown();
    expect(await video.updateSurface(rect, 5, 43), isFalse);
    expect(engine.properties['wid'], '0');
  });
}
