import 'dart:async';
import 'dart:convert';
import 'dart:developer' as dev;
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'bindings_generated.dart';
import 'native_library.dart';
import 'seekserve_exception.dart';
import 'models/file_info.dart';
import 'models/torrent_status.dart';
import 'models/seekserve_config.dart';
import 'models/seekserve_event.dart';

/// High-level Dart API for the SeekServe torrent streaming engine.
///
/// Wraps the C API via dart:ffi with proper memory management,
/// JSON parsing, and async event delivery via Dart [Stream]s.
class SeekServeClient {
  final SeekServeBindings _bindings;
  late final Pointer<SeekServeEngine> _engine;
  bool _disposed = false;

  final StreamController<SeekServeEvent> _eventController =
      StreamController<SeekServeEvent>.broadcast();

  NativeCallable<ss_event_callback_tFunction>? _nativeCallback;

  /// Creates a new SeekServe engine instance.
  ///
  /// Pass [config] to customise save path, ports, auth token, etc.
  /// If null, the engine uses defaults.
  SeekServeClient({SeekServeConfig? config})
      : _bindings = nativeBindings {
    final configJson = config?.toJsonString() ?? '{}';
    final configPtr = configJson.toNativeUtf8().cast<Char>();
    try {
      _engine = _bindings.ss_engine_create(configPtr);
      if (_engine == nullptr) {
        throw const SeekServeException(-1, 'Failed to create engine');
      }
    } finally {
      calloc.free(configPtr);
    }
    try {
      _setupEventCallback();
    } catch (_) {
      dispose();
      rethrow;
    }
  }

  /// Stream of events from the native engine (metadata, file completions, errors).
  Stream<SeekServeEvent> get events => _eventController.stream;

  // ---------------------------------------------------------------------------
  // Server lifecycle
  // ---------------------------------------------------------------------------

  /// Starts the HTTP control and streaming servers.
  ///
  /// Pass [port] = 0 to let the OS pick a free port.
  /// Returns the assigned control port. Use [getStreamUrl] for playback.
  int startServer({int port = 0}) {
    _ensureNotDisposed();
    final outPort = calloc<Uint16>();
    try {
      final err = _bindings.ss_start_server(_engine, port, outPort);
      checkError(err);
      return outPort.value;
    } finally {
      calloc.free(outPort);
    }
  }

  /// Stops the HTTP streaming server.
  void stopServer() {
    _ensureNotDisposed();
    final err = _bindings.ss_stop_server(_engine);
    checkError(err);
  }

  // ---------------------------------------------------------------------------
  // Torrent management
  // ---------------------------------------------------------------------------

  /// Adds a torrent by magnet URI or `.torrent` file path.
  ///
  /// Returns the hexadecimal torrent ID (40 digits for v1 or 64 for v2).
  String addTorrent(String uri) {
    _ensureNotDisposed();
    final uriPtr = uri.toNativeUtf8().cast<Char>();
    const capacity = 64 + 1; // Longest hex ID plus its NUL terminator.
    final outId = calloc<Char>(capacity);
    try {
      final err = _bindings.ss_add_torrent(_engine, uriPtr, outId, capacity);
      checkError(err);
      return outId.cast<Utf8>().toDartString();
    } finally {
      calloc.free(uriPtr);
      calloc.free(outId);
    }
  }

  /// Returns the list of active torrent IDs in the session.
  List<String> listTorrents() {
    _ensureNotDisposed();
    final outJson = calloc<Pointer<Char>>();
    try {
      final err = _bindings.ss_list_torrents(_engine, outJson);
      checkError(err);
      final jsonStr = outJson.value.cast<Utf8>().toDartString();
      final decoded = jsonDecode(jsonStr) as List<dynamic>;
      return decoded.cast<String>();
    } finally {
      if (outJson.value != nullptr) {
        _bindings.ss_free_string(outJson.value);
      }
      calloc.free(outJson);
    }
  }

  /// Removes a torrent. If [deleteFiles] is true, also deletes downloaded data.
  void removeTorrent(String torrentId, {bool deleteFiles = false}) {
    _ensureNotDisposed();
    final idPtr = torrentId.toNativeUtf8().cast<Char>();
    try {
      final err = _bindings.ss_remove_torrent(_engine, idPtr, deleteFiles);
      checkError(err);
    } finally {
      calloc.free(idPtr);
    }
  }

  /// Pauses a torrent's download (and upload).
  void pauseTorrent(String torrentId) {
    _ensureNotDisposed();
    final idPtr = torrentId.toNativeUtf8().cast<Char>();
    try {
      final err = _bindings.ss_pause_torrent(_engine, idPtr);
      checkError(err);
    } finally {
      calloc.free(idPtr);
    }
  }

  /// Resumes a previously paused torrent.
  void resumeTorrent(String torrentId) {
    _ensureNotDisposed();
    final idPtr = torrentId.toNativeUtf8().cast<Char>();
    try {
      final err = _bindings.ss_resume_torrent(_engine, idPtr);
      checkError(err);
    } finally {
      calloc.free(idPtr);
    }
  }

  /// Force a torrent to reannounce to all its trackers immediately.
  void forceReannounce(String torrentId) {
    _ensureNotDisposed();
    final idPtr = torrentId.toNativeUtf8().cast<Char>();
    try {
      final err = _bindings.ss_force_reannounce(_engine, idPtr);
      checkError(err);
    } finally {
      calloc.free(idPtr);
    }
  }

  // ---------------------------------------------------------------------------
  // File operations
  // ---------------------------------------------------------------------------

  /// Lists all files in the torrent. Requires metadata to be available.
  List<FileInfo> listFiles(String torrentId) {
    _ensureNotDisposed();
    final idPtr = torrentId.toNativeUtf8().cast<Char>();
    final outJson = calloc<Pointer<Char>>();
    try {
      final err = _bindings.ss_list_files(_engine, idPtr, outJson);
      checkError(err);
      final jsonStr = outJson.value.cast<Utf8>().toDartString();
      final decoded = jsonDecode(jsonStr);
      // C API wraps files in {"files": [...]}.
      final List<dynamic> list;
      if (decoded is Map<String, dynamic> && decoded.containsKey('files')) {
        list = decoded['files'] as List<dynamic>;
      } else if (decoded is List<dynamic>) {
        list = decoded;
      } else {
        return [];
      }
      return list
          .map((e) => FileInfo.fromJson(e as Map<String, dynamic>))
          .toList();
    } finally {
      if (outJson.value != nullptr) {
        _bindings.ss_free_string(outJson.value);
      }
      calloc.free(outJson);
      calloc.free(idPtr);
    }
  }

  /// Selects a file for streaming. Sets priority for that file and deprioritises others.
  void selectFile(String torrentId, int fileIndex) {
    _ensureNotDisposed();
    _checkFileIndex(fileIndex);
    final idPtr = torrentId.toNativeUtf8().cast<Char>();
    try {
      final err = _bindings.ss_select_file(_engine, idPtr, fileIndex);
      checkError(err);
    } finally {
      calloc.free(idPtr);
    }
  }

  /// Sets the two files the torrent wants from now on: [readerFile] is the
  /// one a player reads, with the stream and the deadlines, and
  /// [backgroundFile] downloads behind it. Null for none; every other file is
  /// not downloaded. With both, the reader's file comes first. A player keeps
  /// its stream while only [backgroundFile] changes; [selectFile] is a new
  /// reader alone.
  void setWantedFiles(String torrentId, {int? readerFile, int? backgroundFile}) {
    _ensureNotDisposed();
    _checkFileIndex(readerFile);
    _checkFileIndex(backgroundFile);
    final idPtr = torrentId.toNativeUtf8().cast<Char>();
    try {
      final err = _bindings.ss_set_wanted_files(
        _engine,
        idPtr,
        readerFile ?? -1,
        backgroundFile ?? -1,
      );
      checkError(err);
    } finally {
      calloc.free(idPtr);
    }
  }

  /// Prioritizes the start and end of another file without replacing the reader.
  ///
  /// Set [SeekServeConfig.startupFocusBytes] to a positive value first.
  /// A disabled focus or a request for the current reader has no effect.
  /// A new target replaces the previous target for this torrent. Check
  /// [TorrentStatus.endsAheadFile] and [TorrentStatus.endsAheadLeft] together
  /// to see whether both ends of [fileIndex] are available.
  void fetchEndsAhead(String torrentId, int fileIndex) {
    _ensureNotDisposed();
    _checkFileIndex(fileIndex);
    final idPtr = torrentId.toNativeUtf8().cast<Char>();
    try {
      checkError(_bindings.ss_fetch_ends_ahead(_engine, idPtr, fileIndex));
    } finally {
      calloc.free(idPtr);
    }
  }

  /// Returns the HTTP stream URL for a specific file in a torrent.
  ///
  /// The URL points to the local HTTP Range server and includes the auth token.
  String getStreamUrl(String torrentId, int fileIndex) {
    _ensureNotDisposed();
    _checkFileIndex(fileIndex);
    final idPtr = torrentId.toNativeUtf8().cast<Char>();
    final outUrl = calloc<Pointer<Char>>();
    try {
      final err =
          _bindings.ss_get_stream_url(_engine, idPtr, fileIndex, outUrl);
      checkError(err);
      return outUrl.value.cast<Utf8>().toDartString();
    } finally {
      if (outUrl.value != nullptr) {
        _bindings.ss_free_string(outUrl.value);
      }
      calloc.free(outUrl);
      calloc.free(idPtr);
    }
  }

  // ---------------------------------------------------------------------------
  // Status
  // ---------------------------------------------------------------------------

  /// Gets the current status of a torrent (progress, rates, peers, etc.).
  TorrentStatus getStatus(String torrentId) {
    _ensureNotDisposed();
    final idPtr = torrentId.toNativeUtf8().cast<Char>();
    final outJson = calloc<Pointer<Char>>();
    try {
      final err = _bindings.ss_get_status(_engine, idPtr, outJson);
      checkError(err);
      final jsonStr = outJson.value.cast<Utf8>().toDartString();
      final map = jsonDecode(jsonStr) as Map<String, dynamic>;
      return TorrentStatus.fromJson(map);
    } finally {
      if (outJson.value != nullptr) {
        _bindings.ss_free_string(outJson.value);
      }
      calloc.free(outJson);
      calloc.free(idPtr);
    }
  }

  // ---------------------------------------------------------------------------
  // Proxy configuration
  // ---------------------------------------------------------------------------

  /// Updates the SOCKS5 proxy configuration at runtime.
  ///
  /// When [enabled] is true, all peer connections and tracker announces
  /// are routed through the SOCKS5 proxy (e.g. Tor at 127.0.0.1:9050).
  /// DHT is automatically disabled since SOCKS5 cannot proxy UDP.
  void setProxy({
    required bool enabled,
    String hostname = '127.0.0.1',
    int port = 9050,
  }) {
    _ensureNotDisposed();
    final proxyJson = jsonEncode({
      'enabled': enabled,
      'hostname': hostname,
      'port': port,
    });
    final ptr = proxyJson.toNativeUtf8().cast<Char>();
    try {
      final err = _bindings.ss_set_proxy(_engine, ptr);
      checkError(err);
    } finally {
      calloc.free(ptr);
    }
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /// Releases all native resources. Must be called when done.
  void dispose() {
    if (_disposed) return;
    _disposed = true;

    final callback = _nativeCallback;
    try {
      // The engine serializes unregistration with event dispatch.
      if (callback != null) {
        _bindings.ss_set_event_callback(_engine, nullptr, nullptr);
      }
    } finally {
      _bindings.ss_engine_destroy(_engine);
      _eventController.close();
      if (callback != null) {
        // A listener can still own native buffers queued before shutdown.
        // Post a final marker on the same port after all producers have
        // stopped. Closing here would discard those pending callbacks.
        callback.nativeFunction
            .asFunction<Dartss_event_callback_tFunction>()(nullptr, nullptr);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  void _setupEventCallback() {
    // NativeCallable.listener dispatches calls from native threads to
    // the Dart event loop. The closure captures `this` so we can add
    // events to the stream controller.
    _nativeCallback = NativeCallable<ss_event_callback_tFunction>.listener(
      _handleNativeEvent,
    );

    final err = _bindings.ss_set_event_callback(
      _engine,
      _nativeCallback!.nativeFunction,
      nullptr,
    );
    checkError(err);
  }

  void _handleNativeEvent(Pointer<Char> eventJsonPtr, Pointer<Void> userData) {
    // The engine only sends non-null allocations. A null pointer is our
    // own end-of-queue marker from dispose().
    if (eventJsonPtr == nullptr) {
      _nativeCallback?.close();
      _nativeCallback = null;
      return;
    }
    try {
      if (_disposed) return;
      final jsonStr = eventJsonPtr.cast<Utf8>().toDartString();
      if (jsonStr.isEmpty) return;
      final map = jsonDecode(jsonStr) as Map<String, dynamic>;
      final event = SeekServeEvent.fromJson(map);
      _eventController.add(event);
    } catch (e) {
      // Log but don't propagate parse errors — they would surface as
      // error banners in the UI for transient issues.
      dev.log('SeekServe event parse error: ${e.runtimeType}', name: 'SeekServe');
    } finally {
      // The C API allocated this payload with new[], even for a listener
      // that was disposed between the native send and Dart dispatch.
      _bindings.ss_free_string(eventJsonPtr);
    }
  }

  // The ABI takes int32_t. An unchecked Dart int can wrap to a different
  // file or the -1 sentinel that clears a role.
  static void _checkFileIndex(int? index) {
    if (index != null && index != index.toSigned(32)) {
      throw SeekServeException.fromCode(SS_ERR_NOT_FOUND);
    }
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('SeekServeClient has been disposed');
    }
  }
}
