/// This file is a part of media_kit (https://github.com/media-kit/media-kit).
///
/// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
/// All rights reserved.
/// Use of this source code is governed by MIT license that can be found in the LICENSE file.
import 'dart:io';
import 'package:uri_parser/uri_parser.dart';

import 'package:media_kit/src/models/playable.dart';

import 'package:media_kit/src/player/native/utils/asset_loader.dart';
import 'package:media_kit/src/player/native/utils/android_content_uri_provider.dart';

/// {@template media}
///
/// Media
/// -----
///
/// A [Media] object to open inside a [Player] for playback.
///
/// ```dart
/// final player = Player();
/// final playable = Media('https://user-images.githubusercontent.com/28951144/229373695-22f88f13-d18f-4288-9bf1-c3e078d83722.mp4');
/// await player.open(playable);
/// ```
///
/// {@endtemplate}
class Media extends Playable {
  // Ordinary streams need no process-wide registry or finalizer. A content
  // URI owns a detached fd, shared with copies until the last owner dies.
  final _Descriptor? _descriptor;

  /// URI of the [Media].
  final String uri;

  /// Additional optional user data.
  ///
  /// Default: `null`.
  final Map<String, dynamic>? extras;

  /// HTTP headers.
  ///
  /// Default: `null`.
  final Map<String, String>? httpHeaders;

  /// Start position.
  ///
  /// Default: `null`.
  final Duration? start;

  /// End position.
  ///
  /// Default: `null`.
  final Duration? end;

  factory Media(
    String resource, {
    Map<String, dynamic>? extras,
    Map<String, String>? httpHeaders,
    Duration? start,
    Duration? end,
  }) {
    _Descriptor? descriptor;
    if (Platform.isAndroid && resource.toLowerCase().startsWith('content://')) {
      final fd = AndroidContentUriProvider.openFileDescriptorSync(resource);
      if (fd >= 0) descriptor = _Descriptor(fd);
    }
    return Media._(
        descriptor == null ? normalizeURI(resource) : 'fd://${descriptor.fd}',
        descriptor,
        extras,
        httpHeaders,
        start,
        end);
  }

  Media._(this.uri, this._descriptor, this.extras, this.httpHeaders, this.start,
      this.end);

  static String normalizeURI(String uri) {
    if (uri.startsWith(_kAssetScheme)) return AssetLoader.load(uri);
    // Keep the resulting URI normalization same as used by libmpv internally.
    // [File] or network URIs.
    final parser = URIParser(uri);
    switch (parser.type) {
      case URIType.file:
        {
          return parser.file!.path;
        }
      case URIType.network:
        {
          return parser.uri!.toString();
        }
      default:
        return uri;
    }
  }

  /// For comparing with other [Media] instances.
  @override
  bool operator ==(Object other) {
    if (other is Media) {
      return other.uri == uri;
    }
    return false;
  }

  /// For comparing with other [Media] instances.
  @override
  int get hashCode => uri.hashCode;

  /// Creates a copy of [this] instance with the given fields replaced with the new values.
  Media copyWith({
    String? uri,
    Map<String, dynamic>? extras,
    Map<String, String>? httpHeaders,
    Duration? start,
    Duration? end,
  }) {
    if (uri == null || uri == this.uri) {
      return Media._(
          this.uri,
          _descriptor,
          extras ?? this.extras,
          httpHeaders ?? this.httpHeaders,
          start ?? this.start,
          end ?? this.end);
    }
    return Media(
      uri,
      extras: extras ?? this.extras,
      httpHeaders: httpHeaders ?? this.httpHeaders,
      start: start ?? this.start,
      end: end ?? this.end,
    );
  }

  @override
  String toString() =>
      'Media($uri, extras: $extras, httpHeaders: $httpHeaders, start: $start, end: $end)';

  /// URI scheme used to identify Flutter assets.
  static const String _kAssetScheme = 'asset://';
}

class _Descriptor {
  static final _close =
      Finalizer<int>(AndroidContentUriProvider.closeFileDescriptorSync);
  final int fd;
  _Descriptor(this.fd) {
    _close.attach(this, fd);
  }
}
