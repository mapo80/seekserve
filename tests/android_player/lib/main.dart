import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'plan.dart';
import 'ui_driver.dart';

const channel = MethodChannel('org.seekserve.playerlab');
Future<void> mark(String event) => channel.invokeMethod<void>('mark', event);
Future<void> waitMs(int ms) => Future.delayed(Duration(milliseconds: ms));

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  MediaKit.ensureInitialized();
  try {
    final plan = Plan((await channel.invokeMapMethod('plan'))!);
    runApp(
      WidgetsApp(
        color: const Color(0xff000000),
        home: Lab(plan),
        pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
          settings: settings,
          pageBuilder: (context, _, _) => builder(context),
        ),
      ),
    );
  } catch (_) {
    await mark('ERROR reason=plan');
  }
}

class Lab extends StatefulWidget {
  const Lab(this.plan, {super.key});
  final Plan plan;
  @override
  State<Lab> createState() => _LabState();
}

class _LabState extends State<Lab> {
  Widget? video;
  Player? player;
  Plan get plan => widget.plan;

  @override
  void initState() {
    super.initState();
    unawaited(
      run().catchError(
        (Object error) => mark('ERROR type=${error.runtimeType}'),
      ),
    );
  }

  void onLog(String line) {
    final text = line.toLowerCase();
    if (text.contains('playback restart') ||
        text.contains('playback-restart')) {
      unawaited(mark('MPV_RESTART_LOG'));
    }
  }

  Future<void> run() async {
    await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
    if (!mounted) return;
    await mark(
      'READY mode=${plan.direct ? 'direct' : 'ss'} diagnostics=${plan.diagnostics}',
    );
    await waitMs(plan.lead);
    if (!mounted) return;
    if (plan.cycles == 1) {
      await play();
    } else {
      await leakCycles(
        count: plan.cycles,
        active: () => mounted,
        play: play,
        detach: () async {
          setState(() => video = null);
          // A frame with no player removes the old state and calls dispose.
          await WidgetsBinding.instance.endOfFrame;
        },
        wait: waitMs,
        log: mark,
      );
    }
    if (mounted) await mark('DONE');
  }

  Future<void> play() async {
    var commits = 0;
    final url = await plan.selectedUrl(mark);
    if (!mounted) return;
    await mark('OPEN_START target=${plan.start}');
    final clock = Stopwatch()..start();
    final initial = Duration(milliseconds: plan.start);
    if (plan.direct) {
      final p = player = plan.diagnostics
          ? Player(
              configuration: const PlayerConfiguration(logLevel: MPVLogLevel.v),
            )
          : Player();
      final controller = VideoController(
        p,
        configuration: VideoControllerConfiguration(
          hwdec: plan.options['hwdec'],
        ),
      );
      setState(() {
        video = Video(controller: controller);
      });
      p.stream.error.listen((_) => mark('ERROR reason=player'));
      if (plan.diagnostics) {
        p.stream.log.listen((line) => onLog(line.text));
        unawaited(
          controller.waitUntilFirstFrameRendered.then(
            (_) => mark('STAGE name=firstFrame'),
          ),
        );
      }
      final native = p.platform as NativePlayer;
      await p.setVolume(0);
      for (final entry in plan.options.entries) {
        if (entry.key != 'hwdec') {
          await native.setProperty(entry.key, entry.value);
        }
        if (plan.diagnostics) {
          final actual = await native.getProperty(entry.key);
          await mark('OPTION key=${entry.key} value=$actual');
        }
      }
      unawaited(p.open(Media(url, start: initial)));
    } else {
      setState(() {
        video = SsVideoPlayer(
          streamUrl: url,
          initialPosition: initial,
          showStreamUrl: false,
          onSeek: plan.ui || plan.captions ? (_) => commits++ : null,
          onError: (_) => mark('ERROR reason=player'),
          diagnostics: plan.diagnostics
              ? SsPlayerDiagnostics(
                  onLog: onLog,
                  onStage: (e) =>
                      mark('STAGE name=${e.stage.name} late=${e.late}'),
                  stageLateAfter: const Duration(seconds: 10),
                )
              : null,
        );
      });
    }
    await WidgetsBinding.instance.endOfFrame;
    await mark('OPEN_DONE');
    await waitMs(plan.delay - clock.elapsedMilliseconds);
    if (!mounted) return;
    if (plan.captions) {
      await UiDriver(
        mark,
        () => commits,
      ).measureCaptions(MediaQuery.sizeOf(context));
      return;
    }
    if (plan.ui) {
      await UiDriver(mark, () => commits).measure(MediaQuery.sizeOf(context));
      return;
    }
    for (final (index, target) in plan.seeks.indexed) {
      if (!mounted) return;
      final slider = plan.direct ? null : findSeekBar(context);
      if (!plan.direct &&
          (slider == null ||
              slider.onChangeEnd == null ||
              slider.max <= 1 ||
              slider.max < target)) {
        await mark('ERROR reason=seek_unavailable index=$index target=$target');
      } else {
        await mark('SEEK_START index=$index target=$target');
        if (plan.direct) {
          unawaited(player!.seek(Duration(milliseconds: target)));
        } else {
          slider!.onChangeEnd!(target.toDouble());
        }
        await mark('SEEK_DONE index=$index target=$target');
      }
      await waitMs(plan.interval);
    }
  }

  // Exercise the same callback as an actual slider release, including the
  // production player's buffering/reopen policy, without private state access.
  SsSlider? findSeekBar(BuildContext context) {
    SsSlider? result;
    context.visitChildElements((element) {
      final child = element.widget;
      if (child is SsSlider) {
        result = child;
      } else {
        result ??= findSeekBar(element);
      }
    });
    return result;
  }

  @override
  void dispose() {
    unawaited(player?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xff000000),
    child: SizedBox.expand(child: video),
  );
}
