import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:media_kit_video/src/utils/wakelock.dart';

class _Platform extends PlatformPlayer {
  _Platform() : super(configuration: const PlayerConfiguration());
  void size(int w, int h) {
    widthController.add(w);
    heightController.add(h);
  }

  void setPlaying(bool playing) {
    state = PlayerState(playing: playing);
    playingController.add(playing);
  }

  void setCaption(List<String> value) => subtitleController.add(value);
  bool get widthAttached => widthController.hasListener;
  bool get heightAttached => heightController.hasListener;
  bool get playingAttached => playingController.hasListener;
  bool get subtitleAttached => subtitleController.hasListener;

  int pauses = 0, plays = 0;
  @override
  Future<void> pause({bool synchronized = true}) async {
    pauses++;
  }

  @override
  Future<void> play({bool synchronized = true}) async {
    plays++;
  }
}

class _Texture extends PlatformVideoController {
  _Texture(Player player, int textureId)
      : super(player, const VideoControllerConfiguration()) {
    id.value = textureId;
    rect.value = const Rect.fromLTWH(0, 0, 320, 180);
  }
  @override
  Future<void> setSize({int? width, int? height}) async {}
}

class _Ctrl extends Fake implements VideoController {
  _Ctrl(int id) {
    notifier.value = _Texture(player, id);
  }
  final engine = _Platform();
  @override
  late final player = Player(platformPlayer: engine);
  @override
  final notifier = ValueNotifier<PlatformVideoController?>(null);
  void close() {
    notifier.value?.dispose();
    notifier.dispose();
  }
}

Widget mount(_Ctrl controller,
        {VideoControlsBuilder? controls,
        bool show = false,
        bool wake = true,
        bool pause = true,
        bool resume = false}) =>
    Directionality(
        textDirection: TextDirection.ltr,
        child: Video(
            controller: controller,
            controls: controls,
            wakelock: wake,
            pauseUponEnteringBackgroundMode: pause,
            resumeUponEnteringForegroundMode: resume,
            subtitleViewConfiguration:
                SubtitleViewConfiguration(visible: show)));

void main() {
  testWidgets('a texture dimension change never rebuilds unrelated controls',
      (tester) async {
    final c = _Ctrl(42);
    addTearDown(c.close);
    var builds = 0;
    await tester.pumpWidget(mount(c, controls: (_) {
      builds++;
      return const SizedBox();
    }));
    final mounted = builds;
    for (final n in [320, 640, 0, 320]) {
      c.engine.size(n, n);
      await tester.pump();
      await tester.pump();
      expect(find.byType(Texture), n == 0 ? findsNothing : findsOneWidget);
    }
    expect(builds, mounted);
  });

  testWidgets('a new controller detaches every old stream even with no key',
      (tester) async {
    final a = _Ctrl(1), b = _Ctrl(2);
    addTearDown(a.close);
    addTearDown(b.close);
    await tester.pumpWidget(mount(a, show: true));
    a.engine.size(320, 180);
    await tester.pump();
    await tester.pump();
    await tester.pumpWidget(mount(b, show: true));
    expect(a.engine.widthAttached, isFalse);
    expect(a.engine.heightAttached, isFalse);
    expect(a.engine.playingAttached, isFalse);
    expect(a.engine.subtitleAttached, isFalse);
    expect(find.byType(Texture), findsNothing);
    b.engine.size(640, 360);
    a.engine.size(0, 0);
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 2);
    await tester.pumpWidget(const SizedBox());
    expect(b.engine.widthAttached, isFalse);
    expect(b.engine.heightAttached, isFalse);
    expect(b.engine.playingAttached, isFalse);
    expect(b.engine.subtitleAttached, isFalse);
  });

  testWidgets('a new overlay is visible in the very same frame',
      (tester) async {
    final c = _Ctrl(8);
    addTearDown(c.close);
    await tester.pumpWidget(mount(c, controls: (_) => const Text('A')));
    await tester.pumpWidget(mount(c, controls: (_) => const Text('B')));
    expect(find.text('B'), findsOneWidget);
    await tester.pumpWidget(mount(c));
    expect(find.text('B'), findsNothing);
  });

  testWidgets('subtitle plane draws only text, and clears on disable',
      (tester) async {
    final c = _Ctrl(7);
    addTearDown(c.close);
    await tester.pumpWidget(mount(c, show: true));
    expect(find.byType(Text), findsNothing);
    c.engine.setCaption(['  first', '  ', 'second  ']);
    await tester.pump();
    await tester.pump();
    expect(find.text('first\nsecond'), findsOneWidget);
    c.engine.setCaption([' ']);
    await tester.pump();
    await tester.pump();
    expect(find.byType(Text), findsNothing);
    await tester.pumpWidget(mount(c));
    expect(c.engine.subtitleAttached, isFalse);
  });

  group('screen wake policy', () {
    const channel = MethodChannel('com.alexmercerind/media_kit_video');
    final calls = <bool>[];
    Future<void> Function(bool)? respond;
    setUp(() {
      respond = null;
      calls.clear();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'VideoOutputManager.SetKeepScreenOn');
        final value = call.arguments as bool;
        calls.add(value);
        await respond?.call(value);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    });

    testWidgets('one acquire and release across simultaneous owners',
        (tester) async {
      final a = Wakelock(), b = Wakelock();
      a.enable();
      b.enable();
      b.enable();
      a.disable();
      b.disable();
      a.disable();
      await tester.pump();
      expect(calls, [true, false]);
    });

    testWidgets('a failed request can recover without a new player',
        (tester) async {
      final lock = Wakelock();
      respond = (_) async => throw PlatformException(code: 'no-display');
      lock.enable();
      await tester.pump();
      respond = null;
      lock.enable();
      await tester.pump();
      lock.disable();
      await tester.pump();
      expect(calls, [true, true, false]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a late acquisition failure cannot invalidate a newer request',
        (tester) async {
      final first = Completer<void>();
      respond = (_) => calls.length == 1 ? first.future : Future.value();
      final lock = Wakelock();
      lock.enable();
      lock.disable();
      lock.enable();
      await tester.pump();
      if (calls.isNotEmpty) {
        first.completeError(PlatformException(code: 'detached'));
      }
      await tester.pump();
      lock.enable();
      lock.disable();
      await tester.pump();
      expect(calls, [true, false, true, false]);
    });

    testWidgets('player swap, stale events, opt out and disposal release once',
        (tester) async {
      final a = _Ctrl(101), b = _Ctrl(102);
      addTearDown(a.close);
      addTearDown(b.close);
      a.engine.state = PlayerState(playing: true);
      await tester.pumpWidget(mount(a));
      await tester.pumpWidget(mount(b));
      a.engine.setPlaying(true);
      await tester.pump();
      b.engine.setPlaying(true);
      await tester.pump();
      await tester.pumpWidget(mount(b, wake: false));
      expect(b.engine.playingAttached, isFalse);
      await tester.pumpWidget(mount(b));
      await tester.pumpWidget(const SizedBox());
      expect(calls, [true, false, true, false, true, false]);
      expect(b.engine.playingAttached, isFalse);
    });

    testWidgets('background playback releases the display while hidden',
        (tester) async {
      final c = _Ctrl(103);
      addTearDown(c.close);
      c.engine.state = PlayerState(playing: true);
      await tester.pumpWidget(mount(c, pause: false));
      final state = tester.state<VideoState>(find.byType(Video));
      state.didChangeAppLifecycleState(AppLifecycleState.inactive);
      state.didChangeAppLifecycleState(AppLifecycleState.paused);
      c.engine.setPlaying(true);
      await tester.pump();
      state.didChangeAppLifecycleState(AppLifecycleState.resumed);
      state.didChangeAppLifecycleState(AppLifecycleState.detached);
      await tester.pumpWidget(const SizedBox());
      expect(calls, [true, false, true, false]);
      expect(c.engine.pauses, 0);
      expect(c.engine.plays, 0);
    });

    testWidgets('a disposed player releases its request before widget removal',
        (tester) async {
      final c = _Ctrl(106);
      addTearDown(c.close);
      c.engine.state = PlayerState(playing: true);
      await tester.pumpWidget(mount(c));
      final state = tester.state<VideoState>(find.byType(Video));
      await c.player.dispose();
      await tester.pump();
      final beforeUnmount = List<bool>.of(calls);
      state.didChangeAppLifecycleState(AppLifecycleState.paused);
      state.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox());
      expect(c.engine.pauses, 0);
      expect(beforeUnmount, [true, false]);
      expect(calls, [true, false]);
    });

    testWidgets('one paused player cannot unlock a second active player',
        (tester) async {
      final a = _Ctrl(104), b = _Ctrl(105);
      addTearDown(a.close);
      addTearDown(b.close);
      a.engine.state = b.engine.state = PlayerState(playing: true);
      await tester.pumpWidget(Stack(
        textDirection: TextDirection.ltr,
        children: [mount(a), mount(b)],
      ));
      a.engine.setPlaying(false);
      await tester.pump();
      final during = List<bool>.of(calls);
      b.engine.setPlaying(false);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      expect(during, [true]);
      expect(calls, [true, false]);
    });
  });

  testWidgets('background pauses once, resume honors explicit playback policy',
      (tester) async {
    final c = _Ctrl(3);
    addTearDown(c.close);
    c.engine.state = PlayerState(playing: true);
    await tester.pumpWidget(mount(c, resume: true));
    final state = tester.state<VideoState>(find.byType(Video));
    state.didChangeAppLifecycleState(AppLifecycleState.paused);
    state.didChangeAppLifecycleState(AppLifecycleState.inactive);
    expect(c.engine.pauses, 1);
    expect(c.engine.plays, 0);
    state.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(c.engine.plays, 1);
    await tester.pumpWidget(const SizedBox());
  });
}
