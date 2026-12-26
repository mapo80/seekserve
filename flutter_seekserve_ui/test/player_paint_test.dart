import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve_ui/src/atoms/ss_slider.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_overlay.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_timeline.dart';
import 'package:flutter_seekserve_ui/src/utils/format.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

class _Playback extends PlatformPlayer {
  _Playback() : super(configuration: const PlayerConfiguration()) {
    state = state.copyWith(
      tracks: const Tracks(
        audio: [
          AudioTrack('1', 'English', 'en'),
          AudioTrack('2', 'Italian', 'it'),
        ],
      ),
    );
  }
  final seeks = <Duration>[];
  @override
  Future<void> seek(Duration duration) async => seeks.add(duration);
}

// Watch existing paint targets without inserting any boundary, decoration
// or invalidation of our own. A cached layer can still be visited by the
// framework, so observe only leaf nodes that are not repaint boundaries.
class _PaintCounts {
  final counts = <String, int>{};
  final targets = <RenderObject, String>{};
  final previous = debugOnProfilePaint;
  _PaintCounts(WidgetTester tester) {
    void watch(String key, Finder finder) {
      final render = tester.renderObject<RenderObject>(finder);
      expect(render.isRepaintBoundary, isFalse, reason: key);
      targets[render] = key;
      counts[key] = 0;
    }

    watch('scene', find.byKey(const Key('scene')));
    final gradients = find.byWidgetPredicate(
      (w) =>
          w is DecoratedBox &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).gradient != null,
    );
    watch('topGradient', gradients.first);
    watch('bottomGradient', gradients.last);
    watch('title', find.text('Beyond the Tide'));
    watch('audio', find.text('Audio'));
    watch(
      'thumb',
      find.descendant(
        of: find.byType(SsSlider),
        matching: find.byType(CustomPaint),
      ),
    );
    watch('duration', find.text('1:48:00'));
    final ms = tester.widget<SsSlider>(find.byType(SsSlider)).value.round();
    final display = find.text(formatDuration(Duration(milliseconds: ms)));
    expect(display, findsNWidgets(2));
    watch('elapsed', display.first);
    watch('target', display.last);
    watch('hint', find.textContaining(RegExp('Slide up|Fine seeking')));
    debugOnProfilePaint = (node) {
      previous?.call(node);
      final key = targets[node];
      if (key != null) counts[key] = counts[key]! + 1;
    };
  }
  void stop() {
    debugOnProfilePaint = previous;
    expect(targets.keys.every((node) => node.attached), isTrue);
  }
}

void main() {
  for (final fine in [false, true]) {
    testWidgets(
      '180 ${fine ? "fine" : "normal"} drag frames isolate the timeline from the static picture',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 720);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final backend = _Playback();
        final player = Player(platformPlayer: backend);
        final timeline = SsPlayerTimeline()
          ..heardDuration(const Duration(minutes: 108))
          ..heardPosition(const Duration(minutes: 42, seconds: 16));
        addTearDown(timeline.dispose);
        final subtitleScale = ValueNotifier<double>(1);
        addTearDown(subtitleScale.dispose);
        addTearDown(player.dispose);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(key: Key('scene'), color: Color(0xFF090D10)),
                SsPlayerOverlay(
                  player: player,
                  timeline: timeline,
                  subtitleScale: subtitleScale,
                  title: 'Beyond the Tide',
                  onBack: () {},
                  onFullscreenToggle: () {},
                  onSubtitleChosen: (_) async {},
                ),
              ],
            ),
          ),
        );
        const frame = Duration(microseconds: 16667);
        final rail = tester.getRect(find.byType(SsSlider));
        final start =
            rail.centerLeft + Offset(rail.width * (fine ? 0.75 : 0.15), 0);
        final gesture = await tester.startGesture(start);
        await tester.pump(frame);
        final origin = fine ? start.translate(0, -54) : start;
        if (fine) {
          await gesture.moveTo(origin);
          await tester.pump(frame);
        }
        final counter = _PaintCounts(tester);
        final watch = Stopwatch();
        final times = <int>[];
        try {
          for (var i = 1; i <= 180; i++) {
            final at = origin.translate(
              rail.width * (fine ? -.60 : .55) * i / 180,
              0,
            );
            watch.reset();
            watch.start();
            await gesture.moveTo(at);
            await tester.pump(frame);
            watch.stop();
            times.add(watch.elapsedMicroseconds);
          }
        } finally {
          counter.stop();
        }
        times.sort();
        debugPrint(
          '${fine ? "fine" : "drag"} 180 paint=${counter.counts} hostPumpUs p50=${times[89]} p95=${times[170]} total=${times.reduce((a, b) => a + b)}',
        );
        expect(backend.seeks, isEmpty);
        final target = tester
            .widget<SsSlider>(find.byType(SsSlider))
            .value
            .round();
        await gesture.up();
        await tester.pump();
        expect(backend.seeks, [Duration(milliseconds: target)]);
        await tester.pumpWidget(const SizedBox());
        expect(counter.counts['thumb'], 180);
        for (final key in [
          'scene',
          'title',
          'topGradient',
          'bottomGradient',
          'duration',
          'hint',
          'audio',
        ]) {
          expect(counter.counts[key], 0, reason: key);
        }
      },
    );
  }
}
