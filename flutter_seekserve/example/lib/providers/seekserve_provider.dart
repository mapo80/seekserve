import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_seekserve/seekserve.dart';

/// Holds a torrent entry with its latest status.
class TorrentEntry {
  final String torrentId;
  TorrentStatus? status;
  List<FileInfo>? files;
  bool metadataReceived;

  TorrentEntry({
    required this.torrentId,
    this.status,
    this.files,
    this.metadataReceived = false,
  });
}

/// State management for the SeekServe engine.
///
/// Wraps [SeekServeClient] and exposes reactive state via [ChangeNotifier].
class SeekServeProvider extends ChangeNotifier {
  SeekServeProvider();

  @visibleForTesting
  SeekServeProvider.forTesting(SeekServeClient client) {
    _attach(client);
  }

  // Keep the text size for this demo session, across player routes.
  final subtitleScale = ValueNotifier<double>(1.0);

  SeekServeClient? _client;
  int? _serverPort;
  String? _errorMessage;
  StreamSubscription<SeekServeEvent>? _eventSub;
  Timer? _pollTimer;

  final Map<String, TorrentEntry> _torrents = {};

  /// All active torrent entries.
  List<TorrentEntry> get torrents => _torrents.values.toList();

  /// Server port (null if not started).
  int? get serverPort => _serverPort;

  /// Last error message.
  String? get errorMessage => _errorMessage;

  /// Whether the engine is initialised.
  bool get isReady => _client != null && _serverPort != null;

  /// Initialises the engine with default config based on [savePath].
  void init(String savePath) {
    if (_client != null) return;

    try {
      final client = SeekServeClient(
        config: SeekServeConfig(
          savePath: savePath,
          streamPort: 0,
          controlPort: 0,
          logLevel: 'warn',
        ),
      );

      _attach(client);
      _errorMessage = null;
      notifyListeners();
    } catch (_) {
      _errorMessage = 'Could not start the streaming engine.';
      notifyListeners();
    }
  }

  void _attach(SeekServeClient client) {
    _client = client;
    _serverPort = client.startServer();

    _eventSub = client.events.listen(_onEvent, onError: _onEventError);
  }

  /// Adds a torrent by magnet URI or .torrent file path.
  void addTorrent(String uri) {
    if (_client == null) return;

    try {
      final id = _client!.addTorrent(uri);
      _torrents[id] = TorrentEntry(torrentId: id);
      // Only poll while at least one torrent is active.
      _pollTimer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => _pollStatus(),
      );
      _errorMessage = null;
      notifyListeners();
    } catch (_) {
      _errorMessage = 'Could not add this torrent.';
      notifyListeners();
    }
  }

  /// Removes a torrent.
  void removeTorrent(String torrentId, {bool deleteFiles = false}) {
    if (_client == null) return;

    try {
      _client!.removeTorrent(torrentId, deleteFiles: deleteFiles);
      _torrents.remove(torrentId);
      if (_torrents.isEmpty) {
        _pollTimer?.cancel();
        _pollTimer = null;
      }
      _errorMessage = null;
      notifyListeners();
    } catch (_) {
      _errorMessage = 'Could not remove this torrent.';
      notifyListeners();
    }
  }

  /// Lists files for a torrent.
  List<FileInfo> listFiles(String torrentId) {
    if (_client == null) return [];

    final entry = _torrents[torrentId];
    // Before metadata arrives an empty native list is only temporary.
    // Caching it would keep the file picker empty after metadata arrives.
    if (entry != null && !entry.metadataReceived) return const [];
    if (entry != null && entry.files != null) return entry.files!;

    try {
      final files = _client!.listFiles(torrentId);
      if (entry != null) {
        entry.files = files;
      }
      return files;
    } catch (_) {
      _errorMessage = 'Could not read the file list.';
      notifyListeners();
      return [];
    }
  }

  /// Selects a file for streaming and returns its stream URL.
  String? selectAndStream(String torrentId, int fileIndex) {
    if (_client == null) return null;

    try {
      _client!.selectFile(torrentId, fileIndex);
      final url = _client!.getStreamUrl(torrentId, fileIndex);
      _errorMessage = null;
      notifyListeners();
      return url;
    } catch (_) {
      _errorMessage = 'Could not open this stream.';
      notifyListeners();
      return null;
    }
  }

  /// Gets current status for a torrent.
  TorrentStatus? getStatus(String torrentId) {
    return _torrents[torrentId]?.status;
  }

  void _onEvent(SeekServeEvent event) {
    switch (event) {
      case MetadataReceived(:final torrentId):
        final entry = _torrents[torrentId];
        if (entry == null || (entry.metadataReceived && entry.files != null)) {
          return;
        }
        entry.metadataReceived = true;
        entry.files ??= _tryListFiles(torrentId);
        notifyListeners();
      case TorrentPaused(:final torrentId):
      case TorrentResumed(:final torrentId):
        final entry = _torrents[torrentId];
        if (entry != null && _refreshStatus(entry)) notifyListeners();
      case FileCompleted():
        notifyListeners();
      case TorrentError():
        _errorMessage = 'Torrent transfer failed.';
        notifyListeners();
      case UnknownEvent():
        break;
    }
  }

  void _onEventError(Object _) {
    _errorMessage = 'Could not update transfer information.';
    notifyListeners();
  }

  void _pollStatus() {
    if (_client == null) return;

    for (final entry in _torrents.values) {
      _refreshStatus(entry);
    }
    notifyListeners();
  }

  bool _refreshStatus(TorrentEntry entry) {
    try {
      final status = _client!.getStatus(entry.torrentId);
      entry.status = status;
      // The event can arrive before or after this fallback.
      if (status.hasMetadata && !entry.metadataReceived) {
        entry.metadataReceived = true;
        entry.files ??= _tryListFiles(entry.torrentId);
      }
      return true;
    } catch (_) {
      // A late event may race with removal.
      return false;
    }
  }

  List<FileInfo>? _tryListFiles(String torrentId) {
    try {
      return _client!.listFiles(torrentId);
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    subtitleScale.dispose();
    _pollTimer?.cancel();
    _eventSub?.cancel();
    _client?.dispose();
    _client = null;
    super.dispose();
  }
}
