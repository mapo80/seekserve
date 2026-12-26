import 'package:flutter/widgets.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// VideoState subscribes to the player's dimensions in initState only.
/// A retry can replace a controller without an intervening loading frame.
Video ssPlayerView(VideoController controller, VideoControlsBuilder controls) =>
    Video(
      key: ObjectKey(controller),
      controller: controller,
      controls: controls,
      // SsPlayerOverlay handles both kinds of text in a single cue layer.
      subtitleViewConfiguration: const SubtitleViewConfiguration(
        visible: false,
      ),
    );
