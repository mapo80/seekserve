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
        bool resume = false}) =>
    Directionality(
        textDirection: TextDirection.ltr,
        child: Video(
            controller: controller,
            controls: controls,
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

  testWidgets('screen lock transitions occur once across simultaneous players',
      (tester) async {
    final calls = <int>[];
    const channel =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMessageHandler(channel, (message) async {
      calls.add(message!.lengthInBytes);
      return null;
    });
    addTearDown(() => messenger.setMockMessageHandler(channel, null));
    final a = Wakelock(), b = Wakelock();
    a.enable();
    b.enable();
    b.enable();
    a.disable();
    b.disable();
    a.disable();
    await tester.pump();
    expect(calls, hasLength(2));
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
