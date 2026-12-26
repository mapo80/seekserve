/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:io';
import 'package:path/path.dart' as path;
import 'package:uri_parser/uri_parser.dart';

abstract class FallbackBitrateHandler {
  static bool supported(String uri) => extractFilePath(uri) != null;

  static String? extractFilePath(String uri) {
    try {
      final parser = URIParser(uri);
      const formats = ['.AAC', '.M4A', '.OGG', '.OPUS', '.FLAC'];
      if (parser.type == URIType.file &&
          formats.contains(path.extension(parser.file!.path).toUpperCase())) {
        return parser.file!.path;
      }
    } catch (_) {}
    return null;
  }

  static Future<double> calculateBitrate(String uri, Duration duration) async {
    try {
      final filePath = extractFilePath(uri);
      if (filePath != null && duration.inMilliseconds > 0) {
        final file = File(filePath);
        final length = await file.length();
        final result = length * 8000 / duration.inMilliseconds;
        return result;
      }
    } catch (_) {}
    return 0;
  }
}
