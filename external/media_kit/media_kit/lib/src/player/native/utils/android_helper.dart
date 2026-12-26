/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:ffi';
import 'dart:io';
import 'package:media_kit/ffi/ffi.dart';
import '../core/native_library.dart';

/// The Android plugin loads the helper and receives the VM on engine attach.
/// All shipped ABIs link FFmpeg into libmpv and expose the same VM bridge.
abstract class AndroidHelper {
  static final _helper = DynamicLibrary.open('libmediakitandroidhelper.so');

  static void ensureInitialized() {
    if (Platform.isAndroid) {
      _attach(DynamicLibrary.open(NativeLibrary.path), _helper);
    }
  }

  static void _attach(DynamicLibrary mpv, DynamicLibrary helper) {
    final getVm = helper.lookupFunction<Pointer<Void> Function(),
        Pointer<Void> Function()>('MediaKitAndroidHelperGetJavaVM');
    final vm = getVm();
    if (vm == nullptr) {
      // Blocking here can prevent the engine from ever attaching. A later
      // MediaKit.ensureInitialized after plugin registration can retry.
      throw StateError(
          'Register media_kit_libs_android_video before initializing media_kit');
    }
    final setVm = mpv.lookupFunction<Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)>('mpv_lavc_set_java_vm');
    if (setVm(vm) < 0) throw StateError('FFmpeg rejected the Android Java VM');
  }

  static String? get filesDir {
    if (!Platform.isAndroid) return null;
    final getDir = _helper.lookupFunction<Pointer<Utf8> Function(),
        Pointer<Utf8> Function()>('MediaKitAndroidHelperGetFilesDir');
    final dir = getDir();
    return dir == nullptr ? null : dir.toDartString();
  }

  // This is a property of the device, shared by every video output.
  static final bool isEmulator = Platform.isAndroid &&
      _helper.lookupFunction<Int8 Function(), int Function()>(
            'MediaKitAndroidHelperIsEmulator',
          )() !=
          0;
}
