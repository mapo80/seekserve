/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:io';
import 'package:path/path.dart';

import 'package:media_kit/src/player/native/utils/android_helper.dart';

/// {@template temp_file}
///
/// TempFile
/// --------
/// A simple class to create temporary files.
///
/// {@endtemplate}
abstract class TempFile {
  static String get directory {
    if (Platform.isAndroid) {
      final path = AndroidHelper.filesDir;
      if (path == null || path.isEmpty)
        throw StateError('Missing files directory');
      return path;
    }
    return Directory.systemTemp.path;
  }

  /// A private directory created atomically by the OS needs no UUID or
  /// process-wide lock keyed by a path that will never be reused.
  static Future<File> write(String text) async {
    final folder = await Directory(directory).createTemp('media_kit-');
    final file = File(join(folder.path, 'input'));
    try {
      return await file.writeAsString(text);
    } catch (_) {
      await delete(file);
      rethrow;
    }
  }

  static Future<void> delete(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      // It may already have been reclaimed.
    }
    try {
      await file.parent.delete();
    } on PathNotFoundException {
      // The OS may have removed the temporary directory first.
    }
  }
}
