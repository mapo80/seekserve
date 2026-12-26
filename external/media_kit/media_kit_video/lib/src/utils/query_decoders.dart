/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:ffi';

import 'package:media_kit/ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart';
import 'package:media_kit/src/player/native/core/native_library.dart';

// A resolved mpv binary has a fixed decoder registry. Only successful checks
// apply to later players. Failed or incomplete reads must remain retryable.
String? _videoLibrary;

/// Reject audio-only builds before creating an output. Read synchronously so
/// a released player handle cannot be left queued behind another probe.
bool hasH264Decoder(int handle) {
  final path = NativeLibrary.path;
  if (_videoLibrary == path) return true;
  final mpv = MPV(DynamicLibrary.open(path));
  final name = 'decoder-list'.toNativeUtf8();
  final data = calloc<mpv_node>();
  var owned = false;
  try {
    owned = mpv.mpv_get_property(Pointer.fromAddress(handle), name.cast(),
            mpv_format.MPV_FORMAT_NODE, data.cast()) >=
        0;
    if (!owned || data.ref.format != mpv_format.MPV_FORMAT_NODE_ARRAY) {
      return false;
    }
    final decoders = data.ref.u.list.ref;
    for (var i = 0; i < decoders.num; i++) {
      final item = decoders.values[i];
      if (item.format != mpv_format.MPV_FORMAT_NODE_MAP) continue;
      final fields = item.u.list.ref;
      for (var j = 0; j < fields.num; j++) {
        final field = fields.values[j];
        if (field.format != mpv_format.MPV_FORMAT_STRING ||
            !_matches(field.u.string, 'h264')) continue;
        final key = fields.keys[j];
        if (_matches(key, 'codec') || _matches(key, 'driver')) {
          _videoLibrary = path;
          return true;
        }
      }
    }
    return false;
  } finally {
    if (owned) mpv.mpv_free_node_contents(data);
    calloc.free(name);
    calloc.free(data);
  }
}

// Avoid copying the complete registry into Dart strings at player startup.
bool _matches(Pointer<Int8> text, String ascii) {
  if (text == nullptr) return false;
  for (var i = 0; i < ascii.length; i++) {
    if (text[i] != ascii.codeUnitAt(i)) return false;
  }
  return text[ascii.length] == 0;
}
