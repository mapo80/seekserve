import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

import 'ss_player_overlay.dart';

/// Seek slider + transport buttons for the video player.
class SsSeekControls extends StatelessWidget {
  final Player player;

  /// Called after a seek completes. Receives the target position.
  final void Function(Duration position)? onSeek;

  /// Called after play/pause is toggled. Receives the new playing state.
  final void Function({required bool isPlaying})? onPlayPause;

  const SsSeekControls({
    super.key,
    required this.player,
    this.onSeek,
    this.onPlayPause,
  });

  @override
  Widget build(BuildContext context) => InlineTransport(
    key: ObjectKey(player),
    player: player,
    onSeek: onSeek,
    onPlayPause: onPlayPause,
  );
}
