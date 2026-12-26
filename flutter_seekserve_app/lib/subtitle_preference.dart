import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

/// The app owns one text size across player routes. The preference is a
/// whole percentage stored outside the torrent download directory.
class SubtitlePreference extends ValueNotifier<double>
    with WidgetsBindingObserver {
  SubtitlePreference(this._file) : super(1.0) {
    WidgetsBinding.instance.addObserver(this);
  }

  final File _file;
  Future<void>? _restore;
  Future<void>? _saving;
  Timer? _timer;
  int? _pending;
  // The initial 100% is provisional until either a read or a user edit.
  bool _settled = false;
  bool _closed = false;

  // The player listens only when it has a text cue or opens the size
  // controls. Browsing and playing without captions do no preference I/O.
  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (!_settled && _restore == null) unawaited(restore());
  }

  /// A slow first read cannot undo a newer selection.
  Future<void> restore() => _restore ??= _read();

  Future<void> _read() async {
    try {
      // Read one byte past the maximum valid length to reject oversized files.
      final data = await _file.openRead(0, 4).transform(ascii.decoder).join();
      if (_closed || _settled || data.length > 3) return;
      final percent = int.tryParse(data, radix: 10);
      if (percent == null ||
          percent < 75 ||
          percent > 200 ||
          percent % 5 != 0) {
        return;
      }
      super.value = percent / 100;
    } on FileSystemException {
      // The first launch and temporarily unavailable storage use the default.
    } on FormatException {
      // A damaged preference should never interrupt playback.
    } finally {
      _settled = true;
    }
  }

  @override
  set value(double next) {
    if (_closed || !next.isFinite || next < 0.75 || next > 2.0) return;
    final percent = (next * 20).round() * 5;
    // A reset during restore is an explicit choice of the temporary default.
    if (_settled && percent / 100 == value) return;
    _settled = true;
    _pending = percent;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 200), flush);
    super.value = percent / 100;
  }

  /// Collapse a drag into its last position. Keep at most one writer and
  /// one pending value, even if a slow disk spans several drags.
  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    if (_pending == null) return _saving ?? Future<void>.value();
    return _saving ??= Future<void>.microtask(_drain);
  }

  Future<void> _drain() async {
    try {
      while (_pending != null && _timer == null) {
        final percent = _pending!;
        _pending = null;
        try {
          final staging = File('${_file.path}.tmp');
          await staging.writeAsString('$percent', flush: true);
          await staging.rename(_file.path);
        } on FileSystemException {
          // Leave the previous file intact. Retry on the next flush unless
          // a newer edit already superseded the failed write.
          if (_pending == null) {
            _pending = percent;
            break;
          }
        }
      }
    } finally {
      _saving = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(flush());
  }

  @override
  void dispose() {
    _closed = true;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(flush());
    super.dispose();
  }
}
