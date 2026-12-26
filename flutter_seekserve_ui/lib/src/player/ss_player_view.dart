import 'package:flutter/widgets.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// VideoState subscribes to the player's dimensions in initState only.
/// A retry can replace a controller without an intervening loading frame.
Video ssPlayerView(
  VideoController controller,
  VideoControlsBuilder controls, {
  required bool showSubtitles,
}) => Video(
  key: ObjectKey(controller),
  controller: controller,
  controls: controls,
  subtitleViewConfiguration: SubtitleViewConfiguration(visible: showSubtitles),
);
