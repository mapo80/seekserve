import 'dart:async';
import 'dart:io';

import 'package:media_kit_video/media_kit_video.dart';

bool ssIsLoopback(Uri? uri) {
  final host = uri?.host;
  return host == '127.0.0.1' || host == 'localhost' || host == '::1';
}

/// One opening of a stream, even if a later one uses the same URL.
class SsPlayerStart {
  HttpClient? _client;
  Timer? _retry;
  bool _cancelled = false;
  bool _quickRetry = false;
  VideoController? _prepared;

  /// A superseded request cannot open a player or report an error.
  Future<int?> probe(String url, {VideoController Function()? prepare}) async {
    if (_cancelled) return null;
    final client = _client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    var accepted = false;
    try {
      final uri = Uri.parse(url);
      _quickRetry = ssIsLoopback(uri);
      final opening = client.openUrl('HEAD', uri);
      Object? preparationError;
      if (_quickRetry && prepare != null) {
        try {
          // VideoController waits for a post-frame callback. Register it
          // while the mounting frame is still running, before awaiting HTTP.
          _prepared = prepare();
          // The output may fail before the probe hands it to the player.
          _prepared!.platform.future.ignore();
        } catch (error) {
          // Keep the original HTTP diagnostic when the server also fails.
          preparationError = error;
        }
      }
      final request = await opening;
      if (_cancelled) return null;
      final response = await request.close();
      if (_cancelled) return null;
      final status = response.statusCode;
      if (status >= 200 && status < 400) {
        if (preparationError != null) throw preparationError;
        accepted = true;
      }
      return status;
    } finally {
      _client?.close(force: true);
      _client = null;
      if (!accepted) _releasePrepared();
    }
  }

  /// Transfer ownership only after a successful probe.
  VideoController? takePrepared() {
    final video = _prepared;
    _prepared = null;
    return video;
  }

  void _releasePrepared() {
    unawaited(takePrepared()?.player.dispose());
  }

  /// The torrent did not have enough data to recognize the format yet.
  void retry(void Function() start) {
    if (_cancelled) return;
    // Give a newly buffered local header one early chance. Repeated errors
    // must not postpone it or cause a rapid reopen loop.
    if (_quickRetry) {
      if (_retry?.isActive ?? false) return;
      _retry = Timer(const Duration(milliseconds: 250), () {
        _quickRetry = false;
        start();
      });
      return;
    }
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 4), start);
  }

  /// A frame arrived or a seek is replacing the failed open.
  void recovered() {
    _retry?.cancel();
  }

  void cancel() {
    _cancelled = true;
    _releasePrepared();
    _retry?.cancel();
    _client?.close(force: true);
    _client = null;
  }
}
