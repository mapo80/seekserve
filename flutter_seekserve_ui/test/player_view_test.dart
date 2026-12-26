import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve_ui/src/player/ss_player_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

class _Platform extends PlatformPlayer {
  _Platform() : super(configuration: const PlayerConfiguration());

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

void main() {
  testWidgets(
    'a retry replacing the controller can display its first texture',
    (tester) async {
      final old = _Controller(1);
      final next = _Controller(2);
      addTearDown(old.close);
      addTearDown(next.close);
      Widget video(_Controller controller) => Directionality(
        textDirection: TextDirection.ltr,
        child: ssPlayerView(controller, _controls, showSubtitles: false),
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
