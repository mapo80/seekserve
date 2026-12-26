import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_view.dart';
import 'package:flutter_seekserve_ui/src/player/ss_extra_subtitles.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_overlay.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_timeline.dart';
import 'package:flutter_seekserve_ui/src/player/ss_strings.dart';
import 'package:flutter_seekserve_ui/src/player/ss_subtitle_choice.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

class _Platform extends PlatformPlayer {
  _Platform() : super(configuration: const PlayerConfiguration());

  void emit(List<String> value) {
    state = state.copyWith(subtitle: value);
    subtitleController.add(value);
  }

  void size(int w, int h) {
    widthController.add(w);
    heightController.add(h);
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

class _Controller extends Fake implements VideoController {
  _Controller(this.textureId);

  final int textureId;
  final platformPlayer = _Platform();

  @override
  late final player = Player(platformPlayer: platformPlayer);
  @override
  late final notifier = ValueNotifier<PlatformVideoController?>(
    _Texture(player, textureId),
  );

  void close() {
    notifier.value?.dispose();
    notifier.dispose();
  }
}

Widget _controls(VideoState state) => const SizedBox.shrink();

class _Port extends Fake implements SsSubtitlePort {
  @override
  Stream<bool> get playingChanges => const Stream.empty();
}

class _Profile extends ValueNotifier<double> {
  _Profile(super.value);
  bool get active => hasListeners;
}

class _Movie {
  final controller = _Controller(20);
  final navigator = GlobalKey<NavigatorState>();
  final host = SsSubtitleHostController(_Port());
  final timeline = SsPlayerTimeline()
    ..heardDuration(const Duration(minutes: 90));
  var subtitleScale = _Profile(1);
  final showingExtra = ValueNotifier(false);
  final selected = <SsSubtitleChoice>[];
  int controlBuilds = 0;

  Future<void> mount(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double textScale = 1,
    bool header = false,
    Locale locale = const Locale('en'),
    SsStrings strings = const SsStrings(),
    EdgeInsets insets = EdgeInsets.zero,
    TextDirection direction = TextDirection.ltr,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(subtitleScale.dispose);
    addTearDown(() {
      host.dispose();
      timeline.dispose();
      showingExtra.dispose();
      controller.close();
      return controller.player.dispose();
    });
    final platform = controller.platformPlayer;
    platform.state = platform.state.copyWith(
      tracks: const Tracks(subtitle: [SubtitleTrack('1', 'English', 'en')]),
      track: const Track(subtitle: SubtitleTrack('1', 'English', 'en')),
    );
    await tester.pumpWidget(
      WidgetsApp(
        navigatorKey: navigator,
        locale: locale,
        supportedLocales: [locale],
        debugShowCheckedModeBanner: false,
        color: const Color(0xff000000),
        textStyle: const TextStyle(fontSize: 14, color: Color(0xffFFFFFF)),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale), padding: insets),
          child: Directionality(textDirection: direction, child: child!),
        ),
        onGenerateRoute: (settings) => PageRouteBuilder<void>(
          settings: settings,
          pageBuilder: (_, a, b) => ValueListenableBuilder<bool>(
            valueListenable: showingExtra,
            builder: (context, extra, _) => ssPlayerView(controller, (state) {
              controlBuilds++;
              return SsPlayerOverlay(
                player: controller.player,
                strings: strings,
                timeline: timeline,
                title: header ? "Film" : null,
                onBack: header ? () {} : null,
                subtitleScale: subtitleScale,
                subtitleHost: host,
                selectedExtraSubtitleId: extra ? 'extra' : null,
                extraSubtitles: const [
                  SsExtraSubtitle(id: 'extra', label: 'Community'),
                ],
                onSubtitleChosen: (choice) async => selected.add(choice),
              );
            }),
          ),
        ),
      ),
    );
    platform.size(1280, 720);
    await tester.pumpAndSettle();
  }

  void emit(List<String> value) {
    controller.platformPlayer.emit(value);
  }

  Future<void> tap(WidgetTester t, String label) async {
    final target = find.bySemanticsLabel(label);
    expect(target, findsOneWidget);
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> edit(WidgetTester t) async {
    await tap(t, 'Subtitles');
    await tap(t, 'Text size');
  }
}

Finder _cue(String text) => find.byWidgetPredicate(
  (w) => w is RichText && w.text.toPlainText() == text,
);
double _size(WidgetTester tester, String text) {
  final rich = tester.widget<RichText>(_cue(text));
  return rich.textScaler.scale(rich.text.style!.fontSize!);
}

void main() {
  testWidgets(
    'Italian size controls update the same active cue at 100, 150 and 200 percent',
    (tester) async {
      final movie = _Movie();
      await movie.mount(
        tester,
        size: const Size(844, 390),
        locale: const Locale('it'),
        strings: const SsStrings(subtitles: 'Sottotitoli', subtitlesOff: 'No'),
      );
      movie.emit(['Una voce']);
      await tester.pumpAndSettle();
      await movie.tap(tester, 'Sottotitoli');
      await movie.tap(tester, 'Dimensione testo');
      final builds = movie.controlBuilds;
      for (final percent in [100, 150, 200]) {
        if (percent > 100) {
          for (var i = 0; i < 10; i++) {
            await movie.tap(tester, 'Aumenta dimensione sottotitoli');
          }
        }
        expect(find.text('$percent%'), findsOneWidget);
        expect(_size(tester, 'Cambia la marea.'), percent / 5);
        expect(_size(tester, 'Una voce'), percent / 5);
      }
      await movie.tap(tester, 'Ripristina');
      await movie.tap(tester, 'Fine');
      expect(_size(tester, 'Una voce'), 20);
      expect(movie.selected, isEmpty);
      expect(movie.controlBuilds, builds);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final left in [true, false]) {
    testWidgets(
      'a two-line caption stays centred with a 52 dp notch on the ${left ? "left" : "right"}',
      (tester) async {
        final movie = _Movie();
        final insets = left
            ? const EdgeInsets.only(left: 52)
            : const EdgeInsets.only(right: 52);
        await movie.mount(
          tester,
          size: const Size(640, 360),
          header: true,
          insets: insets,
        );
        const text = 'Night falls!\nA distant light.';
        movie.emit([text]);
        await tester.pumpAndSettle();
        final active = tester.getRect(_cue(text));
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        final hidden = tester.getRect(_cue(text));
        movie.showingExtra.value = true;
        movie.host.showLine(text);
        await tester.pumpAndSettle();
        final translated = tester.getRect(_cue(text));
        debugPrint(
          'notch=$insets cue centres=${[active.center.dx, hidden.center.dx, translated.center.dx]}',
        );
        for (final box in [active, hidden, translated]) {
          expect(box.center.dx, closeTo(320, .01));
          expect(box.left, greaterThanOrEqualTo(insets.left));
          expect(box.right, lessThanOrEqualTo(640 - insets.right));
        }
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'a replacement movie route reads the same host preference and cleans up the old editor',
    (tester) async {
      final movie = _Movie();
      await movie.mount(tester);
      final old = tester.state<VideoState>(find.byType(Video));
      await movie.edit(tester);
      await movie.tap(tester, 'Increase subtitle size');
      expect(movie.subtitleScale.value, 1.05);
      await movie.tap(tester, 'Done');
      movie.navigator.currentState!.pushReplacementNamed<void, void>(
        '/another',
      );
      await tester.pumpAndSettle();
      expect(old.mounted, isFalse);
      movie.emit(['A voice']);
      await tester.pumpAndSettle();
      expect(_size(tester, 'A voice'), 21);
      await movie.edit(tester);
      expect(_size(tester, 'The tide is turning.'), 21);
      await movie.tap(tester, 'Reset');
      expect(movie.subtitleScale.value, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(movie.subtitleScale.active, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [
    const Size(390, 844),
    const Size(640, 360),
    const Size(568, 280),
  ]) {
    testWidgets(
      'a two-line caption clears the title, back, safe area and transport on $size',
      (tester) async {
        final movie = _Movie();
        final insets = size.width == 568
            ? const EdgeInsets.symmetric(horizontal: 18)
            : const EdgeInsets.fromLTRB(12, 16, 12, 12);
        await movie.mount(tester, size: size, header: true, insets: insets);
        movie.emit(['A voice', 'at sea']);
        await tester.pumpAndSettle();
        final area = tester.getRect(_cue('A voice\nat sea'));
        final title = tester.getRect(find.text('Film'));
        final back = tester.getRect(find.bySemanticsLabel('Back'));
        final play = tester.getRect(find.bySemanticsLabel('Play'));
        final rail = tester.getRect(find.bySemanticsLabel('Playback position'));
        debugPrint('header $size cue=$area title=$title play=$play rail=$rail');
        expect(area.top, greaterThanOrEqualTo(insets.top));
        for (final control in [title, back, play, rail]) {
          expect(
            area.overlaps(control),
            isFalse,
            reason: 'cue $area crossed control $control',
          );
        }
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  for (final size in [
    const Size(390, 844),
    const Size(640, 360),
    const Size(568, 280),
  ]) {
    testWidgets(
      'a two-line cue clears visible transport on $size and returns to the bottom when hidden',
      (tester) async {
        final movie = _Movie();
        await movie.mount(tester, size: size);
        movie.emit(['A voice', 'at sea']);
        await tester.pumpAndSettle();
        final cue = _cue('A voice\nat sea');
        final area = tester.getRect(cue);
        final rail = tester.getRect(find.bySemanticsLabel('Playback position'));
        final play = tester.getRect(find.bySemanticsLabel('Play'));
        debugPrint('view=$size cue=$area play=$play rail=$rail');
        expect(area.bottom, lessThanOrEqualTo(rail.top));
        expect(area.overlaps(play), isFalse);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(tester.getRect(cue).bottom, closeTo(size.height - 24, 1));
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'the sheet hides the transport and returns to the chosen language',
    (tester) async {
      final movie = _Movie();
      await movie.mount(tester, size: const Size(640, 360));
      await movie.tap(tester, 'Subtitles');
      await movie.tap(tester, 'Off');
      expect(movie.selected, [const SsSubtitleNone()]);
      await movie.tap(tester, 'Text size');
      expect(
        tester
            .widget<AnimatedOpacity>(find.byType(AnimatedOpacity).first)
            .opacity,
        0,
      );
      expect(_cue('The tide is turning.'), findsOneWidget);
      for (final label in [
        'Subtitle size',
        'Increase subtitle size',
        'Decrease subtitle size',
        'Reset',
        'Done',
        'Back to tracks',
      ]) {
        final rect = tester.getRect(find.bySemanticsLabel(label));
        expect(rect.height, greaterThanOrEqualTo(48), reason: label);
        expect(rect.width, greaterThanOrEqualTo(48), reason: label);
        expect(rect.top, greaterThanOrEqualTo(0), reason: label);
        expect(rect.bottom, lessThanOrEqualTo(360), reason: label);
      }
      await movie.tap(tester, 'Increase subtitle size');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Off'), findsOneWidget);
      expect(movie.selected, hasLength(1));
      expect(movie.subtitleScale.value, 1.05);
      await movie.tap(tester, 'Done');
      expect(
        tester
            .widget<AnimatedOpacity>(find.byType(AnimatedOpacity).first)
            .opacity,
        1,
      );
      expect(movie.selected, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'small landscape RTL and 200 percent system text scale apply once with screen reader steps',
    (tester) async {
      final movie = _Movie();
      await movie.mount(
        tester,
        size: const Size(568, 280),
        textScale: 2,
        direction: TextDirection.rtl,
      );
      movie.emit(['A voice']);
      await tester.pumpAndSettle();
      expect(_size(tester, 'A voice'), 40);
      await movie.edit(tester);
      final rail = find.bySemanticsLabel('Subtitle size');
      await tester.ensureVisible(rail);
      await tester.pumpAndSettle();
      tester.semantics.increase(find.semantics.byLabel('Subtitle size'));
      await tester.pump();
      expect(movie.subtitleScale.value, 1.05);
      expect(_size(tester, 'A voice'), 42);
      expect(_size(tester, 'The tide is turning.'), 42);
      tester.semantics.decrease(find.semantics.byLabel('Subtitle size'));
      await tester.pump();
      expect(movie.subtitleScale.value, 1.0);
      final box = tester.getRect(rail);
      await tester.tapAt(box.centerLeft + const Offset(1, 0));
      await tester.pump();
      expect(movie.subtitleScale.value, 2);
      expect(_size(tester, 'The tide is turning.'), 80);
      await tester.tapAt(box.centerRight - const Offset(1, 0));
      await tester.pump();
      expect(movie.subtitleScale.value, .75);
      await movie.tap(tester, 'Reset');
      expect(movie.subtitleScale.value, 1);
      expect(movie.selected, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a restored or switched profile updates active cues and the editor and releases listeners',
    (tester) async {
      final movie = _Movie();
      final first = movie.subtitleScale;
      final second = _Profile(1.35);
      addTearDown(second.dispose);
      await movie.mount(tester);
      movie.emit(['A voice']);
      await tester.pumpAndSettle();
      await movie.edit(tester);
      final builds = movie.controlBuilds;
      first.value = 1.5;
      await tester.pump();
      expect(_size(tester, 'A voice'), 30);
      expect(_size(tester, 'The tide is turning.'), 30);
      expect(movie.controlBuilds, builds);
      movie.subtitleScale = second;
      movie.showingExtra.value = true;
      movie.host.showLine('<i>Translated</i>');
      await tester.pumpAndSettle();
      expect(_cue('A voice'), findsNothing);
      expect(_size(tester, 'Translated'), 27);
      expect(_size(tester, 'The tide is turning.'), 27);
      expect(first.active, isFalse);
      expect(second.active, isTrue);
      await movie.tap(tester, 'Increase subtitle size');
      expect(second.value, 1.4);
      expect(first.value, 1.5);
      expect(_size(tester, 'Translated'), 28);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(second.active, isFalse);
      expect(first.active, isFalse);
    },
  );
  testWidgets(
    'out-of-range host values render safely without rewriting the profile or altering native text',
    (tester) async {
      final movie = _Movie();
      await movie.mount(tester);
      movie.emit(['2 < 3 and 5 > 1']);
      await tester.pumpAndSettle();
      for (final input in [
        (double.nan, 20),
        (double.infinity, 20),
        (-1.0, 15),
        (10.0, 40),
        (1.32, 26),
      ]) {
        movie.subtitleScale.value = input.$1;
        await tester.pump();
        expect(_size(tester, '2 < 3 and 5 > 1'), input.$2);
        expect(movie.subtitleScale.value, input.$1.isNaN ? isNaN : input.$1);
      }
      movie.emit([' ', '']);
      await tester.pumpAndSettle();
      expect(_cue('2 < 3 and 5 > 1'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    '180 size slider movements update text without any video rebuild or selection',
    (tester) async {
      final movie = _Movie();
      await movie.mount(tester);
      movie.emit(['hello']);
      await tester.pumpAndSettle();
      await movie.edit(tester);
      final video = tester.state<VideoState>(find.byType(Video));
      final builds = movie.controlBuilds;
      final box = tester.getRect(find.bySemanticsLabel('Subtitle size'));
      int changes = 0;
      movie.subtitleScale.addListener(() => changes++);
      final drag = await tester.startGesture(
        box.centerLeft + const Offset(5, 0),
      );
      for (var step = 1; step <= 180; step++) {
        await drag.moveTo(
          box.centerLeft + Offset(5 + (box.width - 10) * step / 180, 0),
        );
        await tester.pump(const Duration(microseconds: 16667));
      }
      await drag.up();
      await tester.pump();
      debugPrint(
        '180 size moves, scale updates=$changes, video control builds=${movie.controlBuilds - builds}',
      );
      expect(changes, inInclusiveRange(10, 26));
      expect(movie.subtitleScale.value, 2.0);
      expect(movie.controlBuilds, builds);
      expect(tester.state<VideoState>(find.byType(Video)), same(video));
      expect(movie.selected, isEmpty);
      expect(_size(tester, 'hello'), 40);
      await movie.tap(tester, 'Done');
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'native and host cues share a readable mobile size and preserve rows and italics',
    (tester) async {
      final movie = _Movie();
      await movie.mount(tester);
      movie.emit([' Native ', '', 'line two']);
      await tester.pumpAndSettle();
      final nativeSize = _size(tester, 'Native\nline two');
      movie.showingExtra.value = true;
      movie.host.showLine('<i>Host</i>\nline two');
      await tester.pump();
      expect(_cue('Native\nline two'), findsNothing);
      final hostSize = _size(tester, 'Host\nline two');
      debugPrint('390x844 native=$nativeSize host=$hostSize');
      expect(nativeSize, hostSize);
      expect(nativeSize, greaterThanOrEqualTo(18));
      final rich = tester.widget<RichText>(_cue('Host\nline two'));
      expect(
        (rich.text as TextSpan).children!.first.style!.fontStyle,
        FontStyle.italic,
      );
      movie.host.showLine(null);
      await tester.pump();
      expect(_cue('Host\nline two'), findsNothing);
      expect(_cue('Native\nline two'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'text size opens without a cue and updates both the preview and player without rebuilding video',
    (tester) async {
      final movie = _Movie();
      await movie.mount(tester);
      await movie.edit(tester);
      final builds = movie.controlBuilds;
      const sample = 'The tide is turning.';
      final initial = _size(tester, sample);
      await movie.tap(tester, 'Increase subtitle size');
      expect(_size(tester, sample), closeTo(initial * 1.05, .001));
      movie.emit(['A voice']);
      await tester.pumpAndSettle();
      expect(_size(tester, 'A voice'), _size(tester, sample));
      expect(movie.controlBuilds, builds);
      expect(movie.selected, isEmpty);
      await movie.tap(tester, 'Done');
      expect(_cue(sample), findsNothing);
      expect(_size(tester, 'A voice'), closeTo(initial * 1.05, .001));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a retry replacing the controller can display its first texture',
    (tester) async {
      final old = _Controller(1);
      final next = _Controller(2);
      addTearDown(old.close);
      addTearDown(next.close);
      Widget video(_Controller controller) => Directionality(
        textDirection: TextDirection.ltr,
        child: ssPlayerView(controller, _controls),
      );
      await tester.pumpWidget(video(old));
      expect(find.byType(Texture), findsNothing);
      await tester.pumpWidget(video(next));
      final state = tester.state<VideoState>(find.byType(Video));
      next.platformPlayer.size(320, 180);
      await tester.pump();
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);
      expect(tester.widget<Texture>(find.byType(Texture)).textureId, 2);
      old.platformPlayer.size(0, 0);
      await tester.pumpWidget(video(next));
      expect(tester.state<VideoState>(find.byType(Video)), same(state));
      expect(find.byType(Texture), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await old.player.dispose();
      await next.player.dispose();
    },
  );
}
