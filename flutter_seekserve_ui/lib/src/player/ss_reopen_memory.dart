/// What a stream opened again keeps of the player before it: playing or
/// not, its audio and subtitle tracks (app BUG-836).
///
/// media_kit's `open()` first stops the player, which then says it is
/// paused and on the automatic tracks until the new file is loaded. A
/// reopen asked during another one keeps what the first one took.
class SsReopenMemory<T> {
  T? _kept;

  /// What to keep: [now], read from the player, unless a reopen is
  /// [reopening], when it is what that one took.
  T take(T now, {required bool reopening}) {
    final kept = _kept;
    if (reopening && kept != null) return kept;
    return _kept = now;
  }
}
