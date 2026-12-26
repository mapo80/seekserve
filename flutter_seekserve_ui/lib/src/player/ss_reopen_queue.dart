import 'dart:async';

import 'ss_player_timeline.dart';

/// NativePlayer serializes open(). Keep the first jump immediate and send
/// only the latest target when the in-flight call releases the player.
class SsReopenQueue {
  SsReopenQueue(this._timeline);
  final SsPlayerTimeline _timeline;
  Completer<void>? _busy;
  int _revision = 0;
  int _issued = 0;

  /// Callbacks still belong to an open replaced by a pending jump.
  bool get superseded => _issued != _revision;

  bool _disposed = false;

  Future<void> run(
    Duration target,
    Future<void> Function() open,
    Future<void> Function(bool Function() current) restore,
  ) async {
    if (_disposed) return;
    final revision = ++_revision;
    bool current() => !_disposed && revision == _revision;
    // Count further ±10s taps from the requested position immediately.
    var reopen = _timeline.reopen(target);
    final busy = _busy;
    if (busy != null) {
      await busy.future;
      if (!current()) return;
      // Discard any stop and arrival emitted by the earlier call while
      // this target was waiting for its turn.
      reopen = _timeline.reopen(target);
    }

    _issued = revision;
    final gate = _busy = Completer<void>();
    try {
      await open();
    } on AssertionError {
      return; // media_kit disposed meanwhile
    } finally {
      _busy = null;
      gate.complete();
      _timeline.opened(reopen);
    }
    // Waiting for tracks can take seconds. Never hold the gate for it.
    if (current()) await restore(current);
  }

  void dispose() {
    _disposed = true;
  }
}
