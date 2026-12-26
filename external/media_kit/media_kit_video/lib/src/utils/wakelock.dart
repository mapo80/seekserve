/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Julien Muret <birros@protonmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:async';

import 'package:flutter/services.dart';

/// The native plugin owns a single request per engine. Any playing view
/// can hold it. Only the last release can turn it off.
class Wakelock {
  static const _channel = MethodChannel('com.alexmercerind/media_kit_video');
  static int _owners = 0;
  static int _revision = 0;
  static bool? _requested = false;
  bool _enabled = false;

  void enable() {
    if (!_enabled) {
      _enabled = true;
      _owners++;
    }
    if (_requested != true) unawaited(_send(true));
  }

  void disable() {
    if (!_enabled) return;
    _enabled = false;
    if (--_owners == 0) unawaited(_send(false));
  }

  static Future<void> _send(bool value) async {
    _requested = value;
    final revision = ++_revision;
    try {
      await _channel.invokeMethod<void>(
          'VideoOutputManager.SetKeepScreenOn', value);
    } catch (error) {
      if (error is! PlatformException && error is! MissingPluginException) {
        rethrow;
      }
      // A late failure cannot invalidate a newer request. The next playing
      // event or foreground transition can retry a failed acquisition.
      if (_revision == revision) _requested = null;
    }
  }
}
