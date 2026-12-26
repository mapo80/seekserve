/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:io';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:synchronized/synchronized.dart';

import 'package:media_kit/media_kit.dart';
// Both packages are versioned and tested together in this workspace.
// ignore: implementation_imports
import 'package:media_kit/src/player/native/utils/android_helper.dart';

import 'package:media_kit_video/src/utils/query_decoders.dart';
import 'package:media_kit_video/src/video_controller/platform_video_controller.dart';

/// {@template android_video_controller}
///
/// AndroidVideoController
/// ----------------------
///
/// The [PlatformVideoController] implementation based on native JNI & C/C++ used on Android.
///
/// {@endtemplate}
class AndroidVideoController extends PlatformVideoController {
  /// Whether [AndroidVideoController] is supported on the current platform or not.
  static bool get supported => Platform.isAndroid;

  // An mpv address can be reused before an old method-channel reply arrives.
  static int _nextOutput = 0;
  final int _output = ++_nextOutput;
  final lock = Lock();
  bool _closed = false;
  int _wid = 0;

  NativePlayer get platform => player.platform as NativePlayer;

  Future<void> setProperty(String key, String value) async {
    await platform.setProperty(key, value, waitForInitialization: false);
  }

  Future<void> setProperties(Map<String, String> properties) async {
    for (final entry in properties.entries) {
      await setProperty(entry.key, entry.value);
    }
  }

  /// Keep updates ordered. A true reply lets Java delete the previous JNI
  /// global only after mpv has left that output and accepted the new wid.
  Future<bool> updateSurface(Rect size, int texture, int wid) {
    return lock.synchronized(() async {
      if (_closed || platform.disposed) return false;
      rect.value = size;
      id.value = texture;
      final hadSurface = _wid != 0;
      await setProperty('vo', 'null');
      final detached = hadSurface &&
          await platform.getProperty('current-vo',
                  waitForInitialization: false) ==
              'null';
      if (_closed || platform.disposed) return false;
      await setProperties({
        'android-surface-size': '${size.width.toInt()}x${size.height.toInt()}',
        'wid': wid.toString(),
        'vo': wid == 0 ? 'null' : configuration.vo!,
        if (configuration.vo == 'mediacodec_embed')
          'vid': wid == 0 ? 'no' : 'auto',
      });
      _wid = wid;
      final changed = detached &&
          await platform.getProperty('wid', waitForInitialization: false) ==
              wid.toString();
      if (!_closed && !platform.disposed && wid != 0) {
        await player.seek(player.state.position);
      }
      return changed;
    });
  }

  /// [StreamSubscription] for listening to video [Rect].
  StreamSubscription<VideoParams>? videoParamsSubscription;

  /// {@macro android_video_controller}
  AndroidVideoController(
    super.player,
    super.configuration,
  ) {
    _controllers[_output] = this;
    player.platform?.release.add(_dispose);
    videoParamsSubscription = player.stream.videoParams.listen(
      (event) => lock.synchronized(() async {
        if (_closed || platform.disposed) return;
        final int width;
        final int height;
        if (event.rotate == 0 || event.rotate == 180) {
          width = event.dw ?? 0;
          height = event.dh ?? 0;
        } else {
          // width & height are swapped for 90 or 270 degrees rotation.
          width = event.dh ?? 0;
          height = event.dw ?? 0;
        }

        final isZero = width == 0 || height == 0;
        final isSame = width == rect.value?.width.toInt() &&
            height == rect.value?.height.toInt();
        if (isZero || isSame) {
          return;
        }

        await _channel.invokeMethod(
          'VideoOutputManager.SetSurfaceSize',
          {
            'handle': _output.toString(),
            'width': width.toString(),
            'height': height.toString(),
          },
        );

        if (_closed || platform.disposed) return;
        rect.value = Rect.fromLTWH(
          0.0,
          0.0,
          width.toDouble(),
          height.toDouble(),
        );

        if (!waitUntilFirstFrameRenderedCompleter.isCompleted) {
          waitUntilFirstFrameRenderedCompleter.complete();
        }
      }),
    );
  }

  /// {@macro android_video_controller}
  static Future<PlatformVideoController> create(
    Player player,
    VideoControllerConfiguration configuration,
  ) async {
    configuration = configuration.copyWith(
      vo: configuration.vo ?? 'gpu',
      hwdec: configuration.hwdec ??
          (configuration.enableHardwareAcceleration && !AndroidHelper.isEmulator
              ? 'auto-safe'
              : 'no'),
    );

    // Retrieve the native handle of the [Player].
    final handle = await player.handle;
    // Return the existing [VideoController] if it's already created.
    for (final existing in _controllers.values) {
      if (identical(existing.player, player)) return existing;
    }

    if (!hasH264Decoder(handle)) {
      throw UnsupportedError(
        '[VideoController] is not available.'
        ' '
        'Please use media_kit_libs_***_video instead of media_kit_libs_***_audio.',
      );
    }

    // Creation:
    final controller = AndroidVideoController(
      player,
      configuration,
    );

    await _channel.invokeMethod(
      'VideoOutputManager.Create',
      {'handle': controller._output.toString()},
    );

    await controller.setProperties(
      {
        // It is necessary to set vo=null here to avoid SIGSEGV, --wid must be assigned before vo=gpu is set.
        'vo': 'null',
        'hwdec': configuration.hwdec!,
        'vid': 'auto',
        'opengl-es': 'yes',
        'force-window': 'yes',
        'gpu-context': 'android',
        'sub-use-margins': 'no',
        'sub-font-provider': 'none',
        'sub-scale-with-window': 'yes',
        'hwdec-codecs': 'h264,hevc,mpeg4,mpeg2video,vp8,vp9,av1',
      },
    );

    // Return the [PlatformVideoController].
    return controller;
  }

  /// Sets the required size of the video output.
  /// This may yield substantial performance improvements if a small [width] & [height] is specified.
  ///
  /// Remember:
  /// * “Premature optimization is the root of all evil”
  /// * “With great power comes great responsibility”
  @override
  Future<void> setSize({
    int? width,
    int? height,
  }) {
    throw UnsupportedError(
      '[AndroidVideoController.setSize] is not available on Android',
    );
  }

  /// Disposes the instance. Releases allocated resources back to the system.
  Future<void> _dispose() async {
    if (_closed) return;
    _closed = true;
    _controllers.remove(_output);
    try {
      await videoParamsSubscription?.cancel();
      videoParamsSubscription = null;
    } finally {
      super.dispose();
      await _channel.invokeMethod(
        'VideoOutputManager.Dispose',
        {'handle': _output.toString()},
      );
    }
  }

  static final _controllers = <int, AndroidVideoController>{};
  static final _channel =
      const MethodChannel('com.alexmercerind/media_kit_video')
        ..setMethodCallHandler((MethodCall call) async {
          if (call.method != 'VideoOutput.Resize') return false;
          final controller = _controllers[call.arguments['handle']];
          if (controller == null) return false;
          final rect = call.arguments['rect'];
          try {
            return await controller.updateSurface(
              Rect.fromLTWH(
                rect['left'] * 1.0,
                rect['top'] * 1.0,
                rect['width'] * 1.0,
                rect['height'] * 1.0,
              ),
              call.arguments['id'],
              call.arguments['wid'],
            );
          } on AssertionError {
            if (controller._closed || controller.platform.disposed)
              return false;
            rethrow;
          }
        });
}
