import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve/seekserve.dart' show TorrentStatus;
import 'package:flutter_seekserve_ui/src/player/ss_extra_subtitles.dart';
import 'package:flutter_seekserve_ui/src/player/ss_hold_button.dart';
import 'package:flutter_seekserve_ui/src/atoms/ss_slider.dart';
import 'package:flutter_seekserve_ui/src/player/ss_seek_controls.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_overlay.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_timeline.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

class _Platform extends PlatformPlayer {
  _Platform() : super(configuration: const PlayerConfiguration());
  final seeks = <Duration>[];

  @override
  Future<void> seek(Duration duration) async => seeks.add(duration);

  void emitPlaying(bool value) => playingController.add(value);
}

class _Counts {
  int overlay = 0;
  int slider = 0;
  int tracks = 0;
  int boolStream = 0;

  _Counts() {
    final old = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      old?.call(element, builtOnce);
      final widget = element.widget;
      if (widget is SsPlayerOverlay) overlay++;
      if (widget is SsSlider) slider++;
      if (widget is StreamBuilder<Tracks>) tracks++;
      if (widget is StreamBuilder<bool>) boolStream++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = old);
  }

  @override
  String toString() =>
      'overlay=$overlay tracks=$tracks slider=$slider boolStream=$boolStream';
}

void main() {
  late _Platform platform;
  late SsPlayerTimeline timeline;
  late List<Duration> events;
  late List<Duration> reopened;

  Future<void> mount(
    WidgetTester tester, {
    bool fullscreen = false,
    ValueNotifier<SsHold?>? wait,
    bool large = false,
  }) async {
    timeline = SsPlayerTimeline()
      ..heardDuration(const Duration(minutes: 10))
      ..heardPosition(const Duration(seconds: 5));
    platform = _Platform();
    events = [];
    reopened = [];
    final player = Player(platformPlayer: platform);
    addTearDown(timeline.dispose);
    final subtitleScale = ValueNotifier<double>(1);
    addTearDown(subtitleScale.dispose);
    addTearDown(player.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: MediaQueryData(
            padding: large
                ? const EdgeInsets.only(left: 24, right: 24, bottom: 16)
                : EdgeInsets.zero,
            textScaler: TextScaler.linear(large ? 2 : 1),
          ),
          child: SsPlayerOverlay(
            title: large
                ? 'A long title that wraps well beyond the screen'
                : null,
            onBack: large ? () {} : null,
            topBarActions: large
                ? const [SizedBox.square(dimension: 48)]
                : const [],
            player: player,
            isFullscreen: fullscreen,
            appWait: wait,
            torrentStatus: fullscreen ? TorrentStatus.fromJson({}) : null,
            onFullscreenToggle: () {},
            timeline: timeline,
            subtitleScale: subtitleScale,
            onSeek: events.add,
            onReopenAt: (target) async => reopened.add(target),
            onSubtitleChosen: (_) async {},
          ),
        ),
      ),
    );
  }

  SsSlider slider(WidgetTester tester) =>
      tester.widget<SsSlider>(find.byType(SsSlider));

  Future<TestGesture> startDrag(WidgetTester tester) async {
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(SsSlider)),
    );
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    return gesture;
  }

  testWidgets(
    '60 drag frames update the preview without rebuilding the controls',
    (tester) async {
      await mount(tester);
      final drag = await startDrag(tester);
      final counts = _Counts();
      for (var i = 1; i <= 60; i++) {
        await drag.moveBy(const Offset(3, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      debugPrint('drag 60: $counts');
      expect(counts.slider, 60);
      expect(counts.boolStream, 0);
      expect(platform.seeks, isEmpty);
      final target = Duration(milliseconds: slider(tester).value.toInt());
      expect(target, greaterThan(const Duration(minutes: 5)));
      await drag.up();
      await tester.pump();
      expect(events, [target]);
      expect(platform.seeks, [target]);
      expect(reopened, isEmpty);
      timeline.heardPosition(const Duration(seconds: 458));
      await tester.pump(const Duration(seconds: 1));
      expect(slider(tester).value, 458000);
      await tester.pumpWidget(const SizedBox());
      expect(counts.overlay, 0);
      expect(counts.tracks, 0);
    },
  );

  testWidgets(
    'hidden controls retain a working slider without rebuilding on 60 position events',
    (tester) async {
      await mount(tester);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 300));
      final counts = _Counts();
      for (var i = 1; i <= 60; i++) {
        timeline.heardPosition(Duration(seconds: i + 5));
        await tester.pump(const Duration(milliseconds: 16));
      }
      debugPrint('hidden 60: $counts');
      final hiddenBuilds = counts.slider;
      timeline.heardDuration(const Duration(minutes: 12));
      await tester.pump();
      expect(slider(tester).max, 720000);
      // The callback records a newer request. The simulated backend has
      // not accepted it yet, so the timeline still targets 92 seconds.
      timeline.reopen(const Duration(seconds: 92));
      slider(tester).onChangeEnd!(93000);
      await tester.pump();
      expect(reopened, [const Duration(seconds: 93)]);
      expect(events, reopened);
      expect(platform.seeks, isEmpty);
      await tester.tapAt(const Offset(20, 200));
      await tester.pump();
      expect(slider(tester).value, 92000);
      await tester.pumpWidget(const SizedBox());
      expect(hiddenBuilds, 0);
    },
  );

  testWidgets(
    'play transitions do not rebuild the transport stream separately',
    (tester) async {
      await mount(tester);
      final counts = _Counts();
      for (var i = 0; i < 10; i++) {
        platform.emitPlaying(i.isEven);
        await tester.pump();
        await tester.pump();
        final icon = i.isEven
            ? const IconData(0xe47c, fontFamily: 'MaterialIcons')
            : const IconData(0xe4cb, fontFamily: 'MaterialIcons');
        expect(find.byIcon(icon), findsOneWidget);
      }
      debugPrint('playing 10: $counts');
      await tester.pumpWidget(const SizedBox());
      expect(counts.boolStream, 0);
    },
  );

  testWidgets(
    'a held drag keeps controls visible and a cancelled drag restores the actual position',
    (tester) async {
      await mount(tester);
      final drag = await startDrag(tester);
      await tester.pump(const Duration(seconds: 5));
      final visible = tester
          .widget<AnimatedOpacity>(find.byType(AnimatedOpacity))
          .opacity;
      await drag.cancel();
      await tester.pump();
      expect(events, isEmpty);
      expect(slider(tester).value, 5000);
      expect(visible, 1);
      await tester.tap(find.byType(SsSlider));
      await tester.pump();
      expect(platform.seeks, hasLength(1));
      expect(events, platform.seeks);
      await tester.pump(const Duration(seconds: 4));
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        0,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  const length = Duration(hours: 1, minutes: 48);
  const point = Duration(minutes: 42, seconds: 16);
  Future<void> film(
    WidgetTester tester, {
    Duration duration = length,
    Duration at = point,
    Size size = const Size(390, 844),
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await mount(tester);
    timeline.heardDuration(duration);
    timeline.heardPosition(at);
    await tester.pump();
  }

  Offset thumb(WidgetTester tester) {
    final box = tester.getRect(find.byType(SsSlider));
    final bar = slider(tester);
    return box.centerLeft + Offset(box.width * bar.value / bar.max, 0);
  }

  for (final fine in [false, true]) {
    testWidgets(
      '${fine ? "fine" : "normal"} release drops the panel immediately, keeps the thumb and allows a second grab',
      (tester) async {
        await film(tester);
        final control = tester.element(find.byType(SsSlider));
        final drag = await tester.startGesture(thumb(tester));
        if (fine) await drag.moveBy(const Offset(0, -44));
        await drag.moveBy(const Offset(40, 0));
        await tester.pump();
        final target = slider(tester).value;
        final hint = find.text(fine ? 'Fine seeking' : 'Slide up to fine-tune');
        expect(hint, findsOneWidget);
        // No move between the last preview frame and finger up.
        await drag.up();
        await tester.pump();
        expect(
          hint,
          findsNothing,
          reason: 'release must remove the preview panel',
        );
        expect(slider(tester).value, target);
        expect(events, [Duration(milliseconds: target.round())]);
        timeline.heardPosition(const Duration(minutes: 43));
        await tester.pump(const Duration(milliseconds: 100));
        expect(slider(tester).value, target);

        final again = await tester.startGesture(thumb(tester));
        await tester.pump();
        expect(find.text('Slide up to fine-tune'), findsOneWidget);
        timeline.heardPosition(const Duration(minutes: 44));
        await tester.pump(const Duration(seconds: 1));
        expect(slider(tester).value, target);
        await again.cancel();
        await tester.pump();
        expect(find.text('Slide up to fine-tune'), findsNothing);
        expect(
          slider(tester).value,
          const Duration(minutes: 44).inMilliseconds,
        );
        timeline.heardPosition(const Duration(minutes: 45));
        await tester.pump();
        expect(
          slider(tester).value,
          const Duration(minutes: 45).inMilliseconds,
        );
        expect(tester.element(find.byType(SsSlider)), same(control));
        expect(events, hasLength(1));
        expect(platform.seeks, events);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    '42:16 on a 108-minute film, lift by 44 dp from 5 dp off centre and seek exactly five seconds back',
    (tester) async {
      await film(tester);
      final start = thumb(tester) + const Offset(5, 0);
      final bar = tester.element(find.byType(SsSlider));
      final drag = await tester.startGesture(start);
      await drag.moveBy(const Offset(0, -44));
      await tester.pump();
      final onLift = slider(tester).value;
      final counts = _Counts();
      for (var i = 0; i < 8; i++) {
        await drag.moveBy(const Offset(-5, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final preview = slider(tester).value;
      expect(events, isEmpty);
      await drag.up();
      await tester.pump();
      debugPrint(
        'accuracy lift=$onLift preview=$preview seeks=$events $counts',
      );
      expect(tester.element(find.byType(SsSlider)), same(bar));
      expect(slider(tester).onChangeEnd, isNotNull);
      expect(onLift, point.inMilliseconds);
      expect(preview, 2531000);
      expect(counts.boolStream, 0);
      expect(events, [const Duration(minutes: 42, seconds: 11)]);
      expect(platform.seeks, events);
      expect(counts.overlay, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'thumb pickup and a pure lift send no seek, a tap away seeks directly',
    (tester) async {
      await film(tester);
      final start = thumb(tester) + const Offset(5, 0);
      await tester.tapAt(start);
      await tester.pump();
      debugPrint('5 dp pickup at 42:16 seeks=$events');
      expect(events, isEmpty);
      final drag = await tester.startGesture(start);
      await drag.moveBy(const Offset(0, -44));
      await drag.up();
      await tester.pump();
      expect(events, isEmpty);
      await tester.tapAt(tester.getCenter(find.byType(SsSlider)));
      await tester.pump();
      expect(events, [const Duration(minutes: 54)]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'crossing both scales keeps the current target, also after normal scrubbing',
    (tester) async {
      await film(tester);
      final w = tester.getSize(find.byType(SsSlider)).width;
      final drag = await tester.startGesture(
        thumb(tester) + const Offset(5, 0),
      );
      await drag.moveBy(const Offset(25, 0));
      await tester.pump();
      final coarse = slider(tester).value;
      expect(
        coarse,
        closeTo(point.inMilliseconds + 25 * length.inMilliseconds / w, 1),
      );
      await drag.moveBy(const Offset(0, -44));
      await tester.pump();
      expect(slider(tester).value, coarse);
      await drag.moveBy(const Offset(8, 0));
      await tester.pump();
      expect(slider(tester).value, coarse + 1000);
      await drag.moveBy(const Offset(0, 44));
      await tester.pump();
      expect(slider(tester).value, coarse + 1000);
      await drag.moveBy(const Offset(1, 0));
      await tester.pump();
      expect(
        slider(tester).value,
        closeTo(coarse + 1000 + length.inMilliseconds / w, 1),
      );
      await drag.cancel();
      await tester.pump();
      expect(events, isEmpty);
      expect(slider(tester).value, point.inMilliseconds);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('short clip retains its finer scale after lifting', (
    tester,
  ) async {
    await film(
      tester,
      duration: const Duration(seconds: 10),
      at: const Duration(seconds: 5),
    );
    final w = tester.getSize(find.byType(SsSlider)).width;
    final drag = await tester.startGesture(thumb(tester));
    await drag.moveBy(const Offset(0, -60));
    await drag.moveBy(const Offset(8, 0));
    await drag.up();
    await tester.pump();
    expect(events.single.inMilliseconds, closeTo(5000 + 80000 / w, 1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'rotating with a captured thumb abandons the request and a new gesture works',
    (tester) async {
      await film(tester);
      final drag = await tester.startGesture(thumb(tester));
      await drag.moveBy(const Offset(40, 0));
      await tester.pump();
      tester.view.physicalSize = const Size(844, 390);
      await tester.pump();
      await drag.up();
      await tester.pump();
      expect(events, isEmpty);
      expect(slider(tester).value, point.inMilliseconds);
      await tester.tapAt(tester.getCenter(find.byType(SsSlider)));
      await tester.pump();
      expect(events, [const Duration(minutes: 54)]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'small landscape player has real 48 dp targets and screen-reader labels',
    (tester) async {
      await film(tester, size: const Size(568, 280));
      expect(tester.takeException(), isNull);
      final rail = tester.getRect(find.byType(SsSlider));
      expect(rail.height, greaterThanOrEqualTo(48));
      expect(find.bySemanticsLabel('Playback position'), findsOneWidget);
      expect(find.bySemanticsLabel('Play'), findsOneWidget);
      expect(find.bySemanticsLabel('Back 10 seconds'), findsOneWidget);
      tester.semantics.increase(find.semantics.byLabel('Playback position'));
      await tester.pump();
      expect(events, [point + const Duration(seconds: 1)]);
      events.clear();
      final next = find.bySemanticsLabel('Forward 10 seconds');
      final box = tester.getRect(next);
      expect(box.width, greaterThanOrEqualTo(48));
      expect(box.height, greaterThanOrEqualTo(48));
      await tester.tapAt(box.topRight + const Offset(-1, 1));
      await tester.pump();
      expect(events, [point + const Duration(seconds: 10)]);
      await tester.tapAt(rail.centerLeft + Offset(rail.width / 2, -23));
      await tester.pump();
      expect(events.last, const Duration(minutes: 54));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'short fullscreen landscape fits the controls and a torrent status bar',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(568, 280);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await mount(tester, fullscreen: true);
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('Exit fullscreen'), findsOneWidget);
      expect(tester.getRect(find.byType(SsSlider)).height, 48);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('the waiting transport button keeps an accessible 48 dp target', (
    tester,
  ) async {
    final wait = ValueNotifier<SsHold?>(
      const SsHold(message: 'Waiting', panel: false),
    );
    addTearDown(wait.dispose);
    await mount(tester, wait: wait);
    final controls = find.byType(SsHoldButton);
    expect(controls, findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Forward 10 seconds'));
    await tester.pump();
    expect(events, [const Duration(seconds: 15)]);
    expect(wait.value, isNotNull);
    expect(controls, findsOneWidget);
    for (final element in controls.evaluate()) {
      expect(element.size!.shortestSide, greaterThanOrEqualTo(48));
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'one 64 dp play control, full rail and times below it while paused',
    (tester) async {
      await film(tester);
      final play = find.bySemanticsLabel('Play');
      expect(play, findsOneWidget);
      expect(tester.getSize(play), const Size.square(64));
      final bar = tester.getRect(find.byType(SsSlider));
      expect(bar.width, greaterThanOrEqualTo(342));
      expect(
        tester.getTopLeft(find.text('42:16')).dy,
        greaterThanOrEqualTo(bar.bottom),
      );
      await tester.tapAt(const Offset(80, 240));
      await tester.pumpAndSettle();
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        0,
      );
      expect(slider(tester).onChangeEnd, isNotNull);
      await tester.tapAt(const Offset(80, 240));
      await tester.pumpAndSettle();
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        1,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'fine seeking reveals the time ruler and signed offset without issuing a command',
    (tester) async {
      await film(tester);
      final drag = await tester.startGesture(thumb(tester));
      await drag.moveBy(const Offset(0, -44));
      await tester.pump();
      expect(find.text('Fine seeking'), findsOneWidget);
      await drag.moveBy(const Offset(64, 0));
      await tester.pump();
      expect(find.text('+8 s'), findsOneWidget);
      expect(find.text('42:24'), findsWidgets);
      expect(events, isEmpty);
      await drag.cancel();
      await tester.pump();
      expect(find.text('Fine seeking'), findsNothing);
      expect(events, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'standalone controls reuse the full timeline, play target and seek callback',
    (tester) async {
      final backend = _Platform();
      backend.state = backend.state.copyWith(position: point, duration: length);
      final player = Player(platformPlayer: backend);
      addTearDown(player.dispose);
      final seeks = <Duration>[];
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SsSeekControls(player: player, onSeek: seeks.add),
          ),
        ),
      );
      expect(find.bySemanticsLabel('Play'), findsOneWidget);
      expect(tester.getSize(find.byType(SsSlider)).height, 48);
      final drag = await tester.startGesture(
        thumb(tester) + const Offset(5, 0),
      );
      await drag.moveBy(const Offset(0, -44));
      await drag.moveBy(const Offset(8, 0));
      await tester.pump();
      expect(find.text('Fine seeking'), findsOneWidget);
      await drag.up();
      await tester.pump();
      expect(seeks, [point + const Duration(seconds: 1)]);
      expect(backend.seeks, seeks);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'short phone landscape, status, insets and 200 percent text retain transport',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(568, 280);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await mount(tester, fullscreen: true, large: true);
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.bySemanticsLabel('Play')).shortestSide,
        greaterThanOrEqualTo(48),
      );
      expect(
        tester.getRect(find.byType(SsSlider)).left,
        greaterThanOrEqualTo(24),
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'double tap at either edge skips once without delaying the first tap',
    (tester) async {
      await film(tester);
      for (final x in [340.0, 40.0]) {
        await tester.tapAt(Offset(x, 300));
        await tester.pump();
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          0,
        );
        await tester.pump(const Duration(milliseconds: 90));
        await tester.tapAt(Offset(x, 300));
        await tester.pump();
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          1,
        );
      }
      expect(events, [
        point + const Duration(seconds: 10),
        point - const Duration(seconds: 10),
      ]);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
