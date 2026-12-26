import 'dart:convert';

/// Configuration for the SeekServe engine.
class SeekServeConfig {
  final String? savePath;
  final String? authToken;
  final int? streamPort;
  final int? controlPort;
  final int? maxStorageBytes;
  final String? cacheDbPath;
  final String? logLevel;
  final bool? enableWebtorrent;
  final List<String>? extraTrackers;
  final bool? proxyEnabled;
  final String? proxyHostname;
  final int? proxyPort;

  /// Number of bytes to prioritize at startup and after a distant seek.
  /// Also sets the size of each end requested by fetchEndsAhead.
  /// Omit this or set it to zero to disable both behaviors.
  final int? startupFocusBytes;

  const SeekServeConfig({
    this.savePath,
    this.authToken,
    this.streamPort,
    this.controlPort,
    this.maxStorageBytes,
    this.cacheDbPath,
    this.logLevel,
    this.enableWebtorrent,
    this.extraTrackers,
    this.proxyEnabled,
    this.proxyHostname,
    this.proxyPort,
    this.startupFocusBytes,
  });

  /// Serializes to JSON string for `ss_engine_create()`.
  String toJsonString() {
    final map = <String, dynamic>{};
    if (savePath != null) map['save_path'] = savePath;
    if (authToken != null) map['auth_token'] = authToken;
    if (streamPort != null) map['stream_port'] = streamPort;
    if (controlPort != null) map['control_port'] = controlPort;
    if (maxStorageBytes != null) map['max_storage_bytes'] = maxStorageBytes;
    if (cacheDbPath != null) map['cache_db_path'] = cacheDbPath;
    if (logLevel != null) map['log_level'] = logLevel;
    if (enableWebtorrent != null) map['enable_webtorrent'] = enableWebtorrent;
    if (extraTrackers != null) map['extra_trackers'] = extraTrackers;
    if (proxyEnabled != null) map['proxy_enabled'] = proxyEnabled;
    if (proxyHostname != null) map['proxy_hostname'] = proxyHostname;
    if (proxyPort != null) map['proxy_port'] = proxyPort;
    if (startupFocusBytes != null) {
      map['startup_focus_bytes'] = startupFocusBytes;
    }
    return jsonEncode(map);
  }
}
