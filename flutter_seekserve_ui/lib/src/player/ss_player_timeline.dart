import 'dart:async';

/// Where the player is, for everyone above it: the subtitles heard from the
/// audio, the position told to the app, the seek bar and the ±10 s buttons
/// (app BUG-835 and BUG-836).
///
/// It passes on what the player says, except what is not a point the player
/// was at:
///
/// - while the stream opens again at a target ([reopen] until [opened] of
///   the last one): media_kit's `open()` first stops the player, which says
///   position 0 and length 0, and old points of the file being closed may
///   still arrive;
/// - after that, or with a [startAt], the 0:00 the player says before it is
///   there, until a point after the beginning arrives.
///
/// Meanwhile [position] is where the player goes: the target, or [startAt].
class SsPlayerTimeline {
  SsPlayerTimeline({this.startAt = Duration.zero})
    : _target = startAt > Duration.zero ? startAt : null;

  /// Where the video was asked to start; zero from the beginning.
  final Duration startAt;

  final _positions = StreamController<Duration>.broadcast(sync: true);
  final _durations = StreamController<Duration>.broadcast(sync: true);

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  /// Where the player goes and has not got to yet; null once there.
  Duration? _target;

  /// The number of the last reopen, and whether its `open()` returned.
  int _reopens = 0;
  bool _open = true;

  /// While open() runs: whether the player stopped since the reopen began,
  /// and what the new file said after that.
  bool _stopped = false;
  Duration? _arrival;
  Duration? _arrivalLength;

  bool _disposed = false;

  /// The points that count, as the player says them.
  Stream<Duration> get positions => _positions.stream;

  /// The lengths that count; never the 0 of a player that stops.
  Stream<Duration> get durations => _durations.stream;

  /// Where the player is or, before it got there, where it goes.
  Duration get position => _target ?? _position;

  /// The film's length; zero while not known.
  Duration get duration => _duration;

  /// Whether the stream is being opened again: the player is not playing
  /// the file, whatever it says.
  bool get isReopening => !_open;

  /// What the player says of its position.
  void heardPosition(Duration position) {
    if (_disposed) return;
    if (!_open) {
      _heardWhileReopening(position);
      return;
    }
    final target = _target;
    if (target != null && position <= Duration.zero && target > Duration.zero) return;
    _pass(position);
  }

  /// What the player says of the film's length.
  void heardDuration(Duration duration) {
    if (_disposed) return;
    if (!_open) {
      if (_stopped && duration > Duration.zero) _arrivalLength = duration;
      return;
    }
    if (duration <= Duration.zero) return;
    _passLength(duration);
  }

  /// The stream is opened again at [target]; returns the number [opened]
  /// takes once `open()` returned.
  int reopen(Duration target) {
    _open = false;
    _target = target;
    _stopped = false;
    _arrival = null;
    _arrivalLength = null;
    return ++_reopens;
  }

  /// `open()` of [reopen] returned, or failed. Only the last reopen counts.
  void opened(int reopen) {
    if (_disposed || reopen != _reopens || _open) return;
    _open = true;
    final length = _arrivalLength;
    if (length != null) _passLength(length);
    final arrival = _arrival;
    if (arrival != null) _pass(arrival);
  }

  /// The target of a jump of [delta] from [position]: not before the
  /// beginning, not after the end when the length is known.
  Duration skip(Duration delta) {
    final to = position + delta;
    if (to < Duration.zero) return Duration.zero;
    if (_duration > Duration.zero && to > _duration) return _duration;
    return to;
  }

  /// The player is gone: what it may still say changes nothing.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_positions.close());
    unawaited(_durations.close());
  }

  void _heardWhileReopening(Duration position) {
    if (position <= Duration.zero) {
      // The stop inside open(): what came before was the old file.
      _stopped = true;
      _arrival = null;
      _arrivalLength = null;
      return;
    }
    if (_stopped) _arrival = position;
  }

  void _pass(Duration position) {
    _target = null;
    _position = position;
    _positions.add(position);
  }

  void _passLength(Duration duration) {
    if (duration == _duration) return;
    _duration = duration;
    _durations.add(duration);
  }
}
