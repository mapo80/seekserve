/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:math';

import 'package:flutter/widgets.dart';

import '../video_controller/video_controller.dart';

/// Empty cues have no text layout or animation cost.
class SubtitleView extends StatelessWidget {
  final VideoController controller;
  final SubtitleViewConfiguration configuration;

  const SubtitleView({
    super.key,
    required this.controller,
    required this.configuration,
  });

  @override
  Widget build(BuildContext context) {
    final player = controller.player;
    return StreamBuilder<List<String>>(
      key: ObjectKey(controller),
      stream: player.stream.subtitle,
      initialData: player.state.subtitle,
      builder: (context, snapshot) {
        final content = (snapshot.data ?? const <String>[])
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .join('\n');
        if (content.isEmpty) return const SizedBox.shrink();
        return LayoutBuilder(builder: (_, constraints) {
          final scale = sqrt(
              (constraints.maxWidth * constraints.maxHeight / (1920 * 1080))
                  .clamp(0, 1));
          return Padding(
            padding: configuration.padding,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Text(
                content,
                style: configuration.style.copyWith(inherit: false),
                textAlign: configuration.textAlign,
                textScaler:
                    configuration.textScaler ?? TextScaler.linear(scale),
              ),
            ),
          );
        });
      },
    );
  }
}

/// {@template subtitle_view_configuration}
/// SubtitleViewConfiguration
/// -------------------------
///
/// Configurable options for customizing the [SubtitleView] behaviour.
/// {@endtemplate}
class SubtitleViewConfiguration {
  /// Whether the subtitles should be visible or not.
  final bool visible;

  /// The text style to be used for the subtitles.
  final TextStyle style;

  /// The text alignment to be used for the subtitles.
  final TextAlign textAlign;

  /// The text scaler to be used for the subtitles.
  final TextScaler? textScaler;

  /// The padding to be used for the subtitles.
  final EdgeInsets padding;

  /// {@macro subtitle_view_configuration}
  const SubtitleViewConfiguration({
    this.visible = true,
    this.style = const TextStyle(
      height: 1.4,
      fontSize: 32.0,
      letterSpacing: 0.0,
      wordSpacing: 0.0,
      color: Color(0xffffffff),
      fontWeight: FontWeight.normal,
      backgroundColor: Color(0xaa000000),
    ),
    this.textAlign = TextAlign.center,
    this.textScaler,
    this.padding = const EdgeInsets.fromLTRB(
      16.0,
      0.0,
      16.0,
      24.0,
    ),
  });
}
