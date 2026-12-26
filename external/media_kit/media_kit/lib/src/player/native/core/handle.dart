import 'dart:ffi';

import 'package:media_kit/ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as generated;

/// Owns the client until it has successfully initialized. The caller only
/// installs event listeners on a live handle. Used by both dispatch modes.
Pointer<generated.mpv_handle> createHandle(
    generated.MPV mpv, Map<String, String> options) {
  final ctx = mpv.mpv_create();
  if (ctx == nullptr) throw StateError('mpv_create failed');
  try {
    using((arena) {
      for (final entry in options.entries) {
        final key = entry.key.toNativeUtf8(allocator: arena);
        final value = entry.value.toNativeUtf8(allocator: arena);
        mpv.mpv_set_option_string(ctx, key.cast(), value.cast());
      }
    });
    final code = mpv.mpv_initialize(ctx);
    if (code < 0) throw StateError('mpv_initialize failed ($code)');
    return ctx;
  } catch (_) {
    mpv.mpv_destroy(ctx);
    rethrow;
  }
}
