import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve_ui/src/atoms/ss_slider.dart';
import 'package:flutter_seekserve_ui/src/theme/ss_theme.dart';
import 'package:flutter_seekserve_ui/src/player/ss_buffering_overlay.dart';
import 'package:flutter_seekserve_ui/src/player/ss_hold_button.dart';
import 'package:flutter_seekserve_ui/src/player/ss_extra_subtitles.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_overlay.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_timeline.dart';
import 'package:flutter_seekserve_ui/src/player/ss_subtitle_choice.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

const _english = AudioTrack('1', 'English', 'en');
const _spanish = AudioTrack('2', 'Spanish', 'es');
const _captions = SubtitleTrack('3', 'English CC', 'en');

class _Playback extends PlatformPlayer {
  _Playback() : super(configuration: const PlayerConfiguration()) {
    state = state.copyWith(
      tracks: const Tracks(
        audio: [_english, _spanish, AudioTrack('no', null, null)],
        subtitle: [SubtitleTrack('2', 'English', 'en'), _captions],
      ),
      track: const Track(audio: _english, subtitle: _captions),
    );
  }
  final audio = <AudioTrack>[];
  final volumes = <double>[];
  @override
  Future<void> setVolume(double volume) async {
    volumes.add(volume);
    state = state.copyWith(volume: volume);
    volumeController.add(volume);
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async => audio.add(track);
  void caption(String text) {
    state = state.copyWith(subtitle: [text]);
    subtitleController.add([text]);
  }

  void buffer() {
    playingController.add(true);
    bufferingController.add(true);
  }
}

// Opt in with --dart-define=PLAYER_DOCS=/absolute/path/to/docs. Only the
// test host reads the scene and the Flutter SDK's bundled Android fonts.
const _docs = String.fromEnvironment('PLAYER_DOCS');
Future<ui.Image> _loadScene() async {
  final sdk = Platform.environment['FLUTTER_ROOT']!;
  final fonts = '$sdk/bin/cache/artifacts/material_fonts';
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final file in files) {
      loader.addFont(
        File(
          '$fonts/$file',
        ).readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
      );
    }
    await loader.load();
  }

  await load('Roboto', [
    'Roboto-Regular.ttf',
    'Roboto-Medium.ttf',
    'Roboto-Bold.ttf',
  ]);
  await load('MaterialIcons', ['MaterialIcons-Regular.otf']);
  final codec = await ui.instantiateImageCodec(
    await File('$_docs/design/scene.webp').readAsBytes(),
  );
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  return image;
}

void main() {
  testWidgets(
    'the real player exposes audio, captions and disabled host choices in one sheet',
    (tester) async {
      final capture = _docs.isNotEmpty;
      final scene = capture ? await tester.runAsync(_loadScene) : null;
      if (capture) expect(scene, isNotNull);
      addTearDown(() => scene?.dispose());
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final platform = _Playback();
      final player = Player(platformPlayer: platform);
      final key = GlobalKey();
      final timeline = SsPlayerTimeline()
        ..heardDuration(const Duration(hours: 1, minutes: 48))
        ..heardPosition(const Duration(minutes: 42, seconds: 16));
      addTearDown(player.dispose);
      addTearDown(timeline.dispose);
      final subtitleScale = ValueNotifier<double>(1);
      addTearDown(subtitleScale.dispose);
      final choices = <SsSubtitleChoice>[];
      final theme = ValueNotifier(SsThemeData.dark());
      final wait = ValueNotifier<SsHold?>(null);
      addTearDown(theme.dispose);
      addTearDown(wait.dispose);
      const cyan = Color(0xFF54E5D6);
      const amber = Color(0xFFFFB077);
      final errors = <String>[];
      Future<void> check(String part, Rect area, Color expected) async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final count = await tester.runAsync(() async {
          final image = await boundary.toImage();
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final argb = expected.toARGB32();
          final rgba = ((argb & 0xffffff) << 8) | (argb >> 24);
          var count = 0;
          for (int y = area.top.ceil(); y < area.bottom.floor(); y++) {
            for (int x = area.left.ceil(); x < area.right.floor(); x++) {
              if (data.getUint32(4 * (image.width * y + x)) == rgba) count++;
            }
          }
          image.dispose();
          return count;
        });
        debugPrint(
          'pixel check $part ${expected.toARGB32().toRadixString(16)} pixels=$count',
        );
        if (count == null || count < 3) errors.add(part);
      }

      Future<void> color(Color? value) async {
        theme.value = value == null
            ? SsThemeData.dark()
            : SsThemeData.dark().copyWith(primary: value);
        await tester.pump();
        await tester.pump();
      }

      Future<void> save(String name) async {
        if (!capture) return;
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          final file = File('$_docs/player/$name.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(data!.buffer.asUint8List());
        });
      }

      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: WidgetsApp(
            debugShowCheckedModeBanner: false,
            color: const Color(0xFF10191B),
            textStyle: const TextStyle(
              fontFamily: 'Roboto',
              color: Color(0xFFFFFAF1),
              fontSize: 14,
            ),
            onGenerateRoute: (settings) => PageRouteBuilder<void>(
              settings: settings,
              pageBuilder: (context, _, _) => Stack(
                fit: StackFit.expand,
                children: [
                  if (scene != null)
                    RawImage(
                      image: scene,
                      fit: BoxFit.cover,
                      alignment: const Alignment(.52, 0),
                    ),
                  ValueListenableBuilder<SsThemeData>(
                    valueListenable: theme,
                    builder: (context, data, child) =>
                        SsTheme(data: data, child: child!),
                    child: SsPlayerOverlay(
                      appWait: wait,
                      player: player,
                      timeline: timeline,
                      subtitleScale: subtitleScale,
                      title: 'Beyond the Tide',
                      onBack: () {},
                      onFullscreenToggle: () {},
                      extraSubtitles: const [
                        SsExtraSubtitle(
                          id: 'fr',
                          label: 'French',
                          note: 'Not available yet',
                          enabled: false,
                        ),
                      ],
                      onSubtitleChosen: (choice) async => choices.add(choice),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await save('landscape');
      final rail = tester.getRect(find.byType(SsSlider));
      final pin = rail.centerLeft + Offset(rail.width * 2536 / 6480, 0);
      final marker = Rect.fromCenter(center: pin, width: 6, height: 19);
      final played = Rect.fromCenter(
        center: rail.centerLeft + const Offset(24, 0),
        width: 30,
        height: 4,
      );
      await check('default rail', played, amber);
      for (final preset in [SsThemeData.dark(), SsThemeData.light()]) {
        await color(preset.primary);
        await check('explicit preset primary', played, preset.primary);
      }
      await color(cyan);
      await check('custom rail', played, cyan);
      await check('custom thumb', marker, cyan);
      await save('custom');
      await color(null);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      await save('portrait');
      final bar = tester.getRect(find.byType(SsSlider));
      final drag = await tester.startGesture(
        bar.centerLeft + Offset(5 + bar.width * 2536 / 6480, 0),
      );
      await drag.moveBy(const Offset(0, -50));
      await drag.moveBy(const Offset(64, 0));
      await tester.pump();
      expect(find.text('+8 s'), findsOneWidget);
      await save('fine-seek');
      await color(cyan);
      await check('fine offset', tester.getRect(find.text('+8 s')), cyan);
      await check(
        'precision marker',
        Rect.fromCenter(
          center: Offset(bar.center.dx, bar.top - 48),
          width: 6,
          height: 44,
        ),
        cyan,
      );
      await color(null);
      await drag.cancel();
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Audio and subtitles'));
      await tester.pumpAndSettle();
      expect(find.text('Spanish'), findsOneWidget);
      expect(find.text('English CC'), findsOneWidget);
      await save('tracks');
      await tester.tap(find.bySemanticsLabel('Text size'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 5; i++) {
        await tester.tap(find.bySemanticsLabel('Increase subtitle size'));
        await tester.pump();
      }
      expect(subtitleScale.value, 1.25);
      await save('subtitle-size');
      await color(cyan);
      await check(
        'subtitle size slider',
        tester.getRect(find.bySemanticsLabel('Subtitle size')),
        cyan,
      );
      await color(null);
      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      await save('subtitle-landscape');
      await tester.tap(find.bySemanticsLabel('Done'));
      await tester.pumpAndSettle();
      platform.caption('The tide is turning.');
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      final cue = tester.widget<RichText>(
        find.byWidgetPredicate(
          (w) =>
              w is RichText && w.text.toPlainText() == 'The tide is turning.',
        ),
      );
      expect(cue.text.style?.fontSize, 25);
      if (capture) expect(cue.text.style?.fontFamily, 'Roboto');
      await save('subtitle-playback');
      platform.caption('');
      await tester.tapAt(const Offset(422, 90));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Audio and subtitles'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Text size'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Reset'));
      await tester.pump();
      expect(subtitleScale.value, 1);
      await tester.tap(find.bySemanticsLabel('Back to tracks'));
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.byType(SsSlider, skipOffstage: false), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Mute'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Unmute'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Volume'));
      await tester.pumpAndSettle();
      expect(platform.volumes, [0, 100, 50]);
      await color(cyan);
      await check('open track panel', tester.getRect(find.text('Done')), cyan);
      await tester.tap(find.text('French'));
      expect(choices, isEmpty);
      await tester.tap(find.text('Spanish'));
      await tester.pump();
      expect(platform.audio, [_spanish]);
      await tester.tap(find.text('English CC'));
      await tester.pump();
      expect(choices, [const SsSubtitleEmbedded(id: '3', language: 'en')]);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Done'), findsNothing);
      await color(null);
      platform.buffer();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('Buffering...'), findsOneWidget);
      await save('buffering');
      await color(cyan);
      await check('loading ring', tester.getRect(find.byType(SsSpinner)), cyan);
      wait.value = const SsHold(message: 'Waiting', progress: 0.6);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await check(
        'waiting ring',
        tester.getRect(find.byType(SsHoldButton)),
        cyan,
      );
      expect(errors, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
