/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:async';

import 'package:flutter/widgets.dart';

import '../subtitle/subtitle_view.dart';
import '../utils/wakelock.dart';
import '../video_controller/platform_video_controller.dart';
import '../video_controller/video_controller.dart';

/// Native playback surface. SeekServe owns controls, navigation and fullscreen.
class Video extends StatefulWidget {
  final VideoController controller;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Color fill;
  final Alignment alignment;
  final double? aspectRatio;
  final FilterQuality filterQuality;
  final VideoControlsBuilder? controls;
  final bool wakelock;
  final bool pauseUponEnteringBackgroundMode;
  final bool resumeUponEnteringForegroundMode;
  final SubtitleViewConfiguration subtitleViewConfiguration;

  const Video({
    super.key,
    required this.controller,
    this.width,
    this.height,
    this.fit = BoxFit.contain,
    this.fill = const Color(0xFF000000),
    this.alignment = Alignment.center,
    this.aspectRatio,
    this.filterQuality = FilterQuality.low,
    this.controls,
    this.wakelock = true,
    this.pauseUponEnteringBackgroundMode = true,
    this.resumeUponEnteringForegroundMode = false,
    this.subtitleViewConfiguration = const SubtitleViewConfiguration(),
  });

  @override
  State<Video> createState() => VideoState();
}

typedef VideoControlsBuilder = Widget Function(VideoState state);

class VideoState extends State<Video> with WidgetsBindingObserver {
  final _wakelock = Wakelock();
  StreamSubscription<bool>? _playing;
  bool _pausedForBackground = false;
  bool _visible = true;

  void _updateLock(bool playing) {
    if (_visible && playing) {
      _wakelock.enable();
    } else {
      _wakelock.disable();
    }
  }

  void _watchLock() {
    unawaited(_playing?.cancel());
    _playing = null;
    final player = widget.controller.player;
    _updateLock(widget.wakelock && player.state.playing);
    if (widget.wakelock) {
      _playing = player.stream.playing.listen(_updateLock, onDone: () {
        // A host can destroy the player while its widget is still mounted.
        _playing = null;
        _pausedForBackground = false;
        _wakelock.disable();
      });
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _visible = state == null ||
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    _watchLock();
  }

  @override
  void didUpdateWidget(Video oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.controller != widget.controller;
    if (changed || !widget.pauseUponEnteringBackgroundMode) {
      _pausedForBackground = false;
    }
    if (changed || oldWidget.wakelock != widget.wakelock) _watchLock();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final player = widget.controller.player;
    if (state == AppLifecycleState.resumed) {
      _visible = true;
      _updateLock(
          _playing != null && player.state.playing && !_pausedForBackground);
    } else if (state != AppLifecycleState.inactive) {
      // Audio may continue in the background without keeping the display on.
      _visible = false;
      _wakelock.disable();
    }
    if (!widget.pauseUponEnteringBackgroundMode ||
        (widget.wakelock && _playing == null)) return;
    if (state == AppLifecycleState.resumed) {
      final paused = _pausedForBackground;
      _pausedForBackground = false;
      if (paused && widget.resumeUponEnteringForegroundMode) {
        unawaited(player.play());
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (!_pausedForBackground && player.state.playing) {
        _pausedForBackground = true;
        unawaited(player.pause());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_playing?.cancel());
    _wakelock.disable();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final subtitles = widget.subtitleViewConfiguration;
    final controls = widget.controls;
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: ColoredBox(
        color: widget.fill,
        child: Stack(fit: StackFit.expand, children: [
          _Picture(widget, key: ObjectKey(controller)),
          if (subtitles.visible &&
              !(controller.player.platform?.configuration.libass ?? false))
            SubtitleView(
              controller: controller,
              configuration: subtitles,
            ),
          if (controls != null) controls(this),
        ]),
      ),
    );
  }
}

/// Resolution changes belong to the texture alone. Keep the overlay mounted
/// and avoid a post-frame copy of every widget parameter.
class _Picture extends StatefulWidget {
  final Video video;
  const _Picture(this.video, {super.key});

  @override
  State<_Picture> createState() => _PictureState();
}

class _PictureState extends State<_Picture> {
  late final StreamSubscription<int?> _width;
  late final StreamSubscription<int?> _height;
  late bool _hasWidth, _hasHeight;

  @override
  void initState() {
    super.initState();
    final player = widget.video.controller.player;
    _hasWidth = (player.state.width ?? 0) > 0;
    _hasHeight = (player.state.height ?? 0) > 0;
    _width = player.stream.width.listen((w) => _size((w ?? 0) > 0, _hasHeight));
    _height =
        player.stream.height.listen((h) => _size(_hasWidth, (h ?? 0) > 0));
  }

  void _size(bool width, bool height) {
    final wasVisible = _hasWidth && _hasHeight;
    _hasWidth = width;
    _hasHeight = height;
    if (wasVisible != (width && height)) setState(() {});
  }

  @override
  void dispose() {
    unawaited(_width.cancel());
    unawaited(_height.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasWidth || !_hasHeight) return const SizedBox.shrink();
    final video = widget.video;
    return ClipRect(
      child: FittedBox(
        fit: video.fit,
        alignment: video.alignment,
        child: ValueListenableBuilder<PlatformVideoController?>(
          valueListenable: video.controller.notifier,
          builder: (_, output, __) {
            if (output == null) return const SizedBox.shrink();
            return ListenableBuilder(
              listenable: Listenable.merge([output.id, output.rect]),
              builder: (_, __) {
                final rect = output.rect.value;
                final id = output.id.value;
                if (id == null || rect == null) return const SizedBox.shrink();
                final texture =
                    Texture(textureId: id, filterQuality: video.filterQuality);
                final ratio = video.aspectRatio;
                return SizedBox(
                  width: ratio == null ? rect.width : rect.height * ratio,
                  height: rect.height,
                  // Keep the 1x1 surface alive while Android configures it.
                  child: rect.width <= 1 && rect.height <= 1
                      ? Stack(fit: StackFit.expand, children: [
                          texture,
                          ColoredBox(color: video.fill),
                        ])
                      : texture,
                );
              },
            );
          },
        ),
      ),
    );
  }
}
