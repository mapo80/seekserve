import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve/seekserve.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'ss_extra_subtitles.dart';
import 'ss_player_diagnostics.dart';
import 'ss_player_overlay.dart';
import 'ss_player_recovery.dart';
import 'ss_player_start.dart';
import 'ss_player_view.dart';
import 'ss_player_unstick.dart';
import 'ss_player_timeline.dart';
import 'ss_reopen_memory.dart';
import 'ss_reopen_queue.dart';
import 'ss_position_reporter.dart';
import 'ss_strings.dart';
import 'ss_subtitle_choice.dart';

/// Complete video player widget with overlay controls, seek bar,
/// buffering indicator, and fullscreen toggle.
///
/// Manages its own [Player] and [VideoController] lifecycle.
/// Controls appear on tap and auto-hide after a few seconds.
class SsVideoPlayer extends StatefulWidget {
  final String streamUrl;
  final TorrentStatus? torrentStatus;
  final bool isFullscreen;
  final VoidCallback? onFullscreenToggle;

  /// All files in the torrent. The player filters subtitles internally.
  final List<FileInfo> torrentFiles;

  /// Generates an HTTP stream URL for a file by its index.
  final String Function(int fileIndex)? streamUrlBuilder;

  /// Requests SeekServe to prioritize downloading a file.
  final void Function(int fileIndex)? onFileSelectRequested;

  /// The subtitle files of [torrentFiles] that are not on the device yet:
  /// the menu leaves them out, as choosing one would show nothing.
  final Set<int> pendingSubtitleFiles;

  /// Called after a seek. Receives the target position.
  final void Function(Duration position)? onSeek;

  /// Called after play/pause is toggled. Receives the new playing state.
  final void Function({required bool isPlaying})? onPlayPause;

  /// Optional title shown in the top-left corner of the overlay.
  final String? title;

  /// Called when the user taps the back button in the overlay.
  final VoidCallback? onBack;

  /// Where playback starts. Zero, the default, is the beginning.
  ///
  /// It is applied every time the player opens the stream, also when a
  /// format that was not recognized yet is tried again: the widget makes a
  /// new [Player] each time, and a point given once would be lost.
  final Duration initialPosition;

  /// Called with the point reached and the length of the video: every
  /// [positionInterval] while the position moves, once when the app goes to
  /// the background and once when the player is closed, if the point is one
  /// the app does not have yet. Never before the length is known, and with
  /// an [initialPosition] never with the "0:00" of a player that is still
  /// getting there ([SsPositionReporter]).
  ///
  /// The last call can come while the widget is being disposed: do not
  /// touch its context there.
  final void Function(Duration position, Duration duration)? onPosition;

  /// The least real time between two [onPosition] calls.
  final Duration positionInterval;

  /// Called when the player says the video is over.
  final VoidCallback? onCompleted;

  /// Called when the player starts waiting for data and when it stops:
  /// true while it waits.
  final void Function(bool buffering)? onBufferingChanged;

  /// Called with the words of an error the player shows: the stream that
  /// does not answer, or the player's own. Not for the errors it tries
  /// again by itself ([ssIsFormatNotReady]).
  final void Function(String message)? onError;

  /// Pauses playback when the app goes to the background, after saying the
  /// point reached ([onPosition]). Off by default: the player goes on, as
  /// before.
  final bool pauseInBackground;

  /// The words the player shows; in English by default.
  final SsStrings strings;

  /// Whether the error view also shows the address of the stream. On by
  /// default, as before; an app that does not want it on the screen turns
  /// it off, and gives [strings] whose errors do not carry it either.
  final bool showStreamUrl;

  /// Buttons of the app in the top bar, before the player's own (audio,
  /// subtitles, fullscreen).
  final List<Widget> topBarActions;

  /// Shared text subtitle size. The host owns and disposes the notifier.
  ///
  /// The player reads and writes factors from 0.75 to 2.0 in 0.05 steps.
  /// 1.0 is the default, before applying the platform text scaler.
  /// If omitted, the choice lasts for the lifetime of this player state.
  final ValueNotifier<double>? subtitleScale;

  /// Subtitle choices the host adds after the tracks and the files.
  final List<SsExtraSubtitle> extraSubtitles;

  /// The host choice in use, if any: the player's own subtitles stay hidden.
  final String? selectedExtraSubtitleId;

  /// Called when a host choice is tapped, with what the host can do.
  final void Function(String id, SsSubtitleHost host)? onExtraSubtitleSelected;

  /// Called when another subtitle, or none, replaces a host choice.
  final VoidCallback? onExtraSubtitleCleared;

  /// Called with the host of each new player as soon as it exists, before
  /// any tap (app DEC-1018 step 2b.2): the app's remembered choice and a
  /// choice waiting for the file go on with it. A new player has a new host.
  final void Function(SsSubtitleHost host)? onSubtitleHost;

  /// The app's own wait over the video (app DEC-1016): the video that loads,
  /// Tor away. Drawn as a hold of the host, but the video is not paused for
  /// it. Without it, or while it is null, the player shows its own circle
  /// when it loads.
  final ValueListenable<SsHold?>? appWait;

  /// The subtitle tracks inside the video, when the player knows them.
  final void Function(List<SsSubtitleTrackInfo> tracks)? onSubtitleTracks;

  /// The audio tracks inside the video, once the file is loaded (app
  /// DEC-1007).
  final void Function(List<SsAudioTrackInfo> tracks)? onAudioTracks;

  /// Called with each subtitle chosen in the menu (app DEC-818).
  final void Function(SsSubtitleChoice choice)? onSubtitleChosen;

  /// The subtitle put back each time a player opens the stream, once it
  /// knows the file's tracks; a track or file no longer there leaves the
  /// file's default. A host choice is selected as if tapped.
  final SsSubtitleChoice? initialSubtitle;

  /// What the app wants to know of the player, for its debug log, and its
  /// choice of decoder; null, the default, for a player as before (app
  /// BUG-238, BUG-239, DEC-662).
  final SsPlayerDiagnostics? diagnostics;

  /// How long the player may stand on a seek after its first frame before
  /// it opens a local stream again ([SsPlayerUnstick], app BUG-246,
  /// DEC-669); null, the default, never.
  final Duration? unstickAfter;

  const SsVideoPlayer({
    super.key,
    required this.streamUrl,
    this.torrentStatus,
    this.isFullscreen = false,
    this.onFullscreenToggle,
    this.torrentFiles = const [],
    this.streamUrlBuilder,
    this.onFileSelectRequested,
    this.pendingSubtitleFiles = const {},
    this.onSeek,
    this.onPlayPause,
    this.title,
    this.onBack,
    this.initialPosition = Duration.zero,
    this.onPosition,
    this.positionInterval = const Duration(seconds: 5),
    this.onCompleted,
    this.onBufferingChanged,
    this.onError,
    this.pauseInBackground = false,
    this.strings = const SsStrings(),
    this.showStreamUrl = true,
    this.topBarActions = const [],
    this.subtitleScale,
    this.extraSubtitles = const [],
    this.selectedExtraSubtitleId,
    this.onExtraSubtitleSelected,
    this.onExtraSubtitleCleared,
    this.appWait,
    this.onSubtitleTracks,
    this.onAudioTracks,
    this.onSubtitleChosen,
    this.initialSubtitle,
    this.onSubtitleHost,
    this.diagnostics,
    this.unstickAfter,
  });

  @override
  State<SsVideoPlayer> createState() => _SsVideoPlayerState();
}

/// mpv's network timeout for a local SeekServe stream, in seconds; 0 = no
/// timeout.
///
/// media_kit sets it to 5 s: after a seek beyond the part already
/// downloaded, the local SeekServe server keeps the connection open while
/// the pieces arrive, but mpv gave up after 5 s of silence, retried for about
/// half a minute and then took the stream for finished, jumping to the end
/// (app BUG-83). The server ends the response itself when the stream goes
/// away, so the player can wait as long as it takes. Other URLs keep
/// media_kit's timeout.
const String _localNetworkTimeoutSeconds = '0';

class _SsVideoPlayerState extends State<SsVideoPlayer>
    with WidgetsBindingObserver {
  Player? _player;
  VideoController? _videoController;
  SsPlayerWatch? _watch;
  SsPlayerUnstick? _unstick;
  SsSubtitleHostController? _subtitleHost;
  final _localSubtitleScale = ValueNotifier<double>(1);
  StreamSubscription<Tracks>? _tracks;
  String _error = '';
  bool _noVideoFrames = false;

  /// Takes away an error of the current [_player] that the video got over
  /// (app BUG-279).
  SsPlayerRecovery _recovery = SsPlayerRecovery();
  SsPlayerStart? _start;

  /// Tells the app where the current [_player] is; null without
  /// [SsVideoPlayer.onPosition].
  SsPositionReporter? _positions;

  /// Where the current [_player] is, without the zeros of a stream opened
  /// again (app BUG-835, BUG-836).
  SsPlayerTimeline? _timeline;
  SsReopenQueue? _reopens;

  /// What a stream opened again keeps of the player before it.
  final _reopenKeeps = SsReopenMemory<({AudioTrack audio, SubtitleTrack subtitle, bool play})>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _probeAndPlay();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.paused) return;
    if (widget.pauseInBackground) _player?.pause();
    // In the background the app may be killed without another word.
    _positions?.flush();
  }

  /// Shows [message] and tells the app.
  void _fail(String message) {
    setState(() => _error = message);
    widget.onError?.call(message);
  }

  @override
  void didUpdateWidget(SsVideoPlayer old) {
    super.didUpdateWidget(old);
    if (old.streamUrl != widget.streamUrl) {
      _probeAndPlay();
    }
  }

  Future<void> _probeAndPlay() async {
    _start?.cancel();
    _disposePlayer();
    final start = _start = SsPlayerStart();
    final url = widget.streamUrl;
    _error = '';
    _noVideoFrames = false;

    // Local files: skip HTTP probe — media_kit handles file:// natively.
    if (url.startsWith('file://')) {
      _startPlayer(url);
      return;
    }

    try {
      final statusCode = await start.probe(
        url,
        prepare: Platform.isAndroid ? _createVideo : null,
      );
      if (!mounted || start != _start || statusCode == null) return;
      if (statusCode >= 200 && statusCode < 400) {
        _startPlayer(url);
      } else {
        _fail(widget.strings.serverError(statusCode));
      }
    } catch (e) {
      if (!mounted || start != _start) return;
      _fail(widget.strings.cannotReach(e));
    }
  }

  VideoController _createVideo() {
    final diagnostics = widget.diagnostics;
    final player = diagnostics == null
        ? Player()
        : Player(configuration: diagnostics.playerConfiguration);
    return diagnostics == null
        ? VideoController(player)
        : VideoController(player, configuration: diagnostics.videoConfiguration);
  }

  void _startPlayer(String url) {
    _disposePlayer();
    _noVideoFrames = false;
    _recovery = SsPlayerRecovery();

    final diagnostics = widget.diagnostics;
    final video = _videoController = _start?.takePrepared() ?? _createVideo();
    final player = _player = video.player;
    bool current() => mounted && identical(player, _player);
    _watch = diagnostics == null
        ? null
        : SsPlayerWatch(diagnostics, player, video);
    final timeline = _timeline = SsPlayerTimeline(
      startAt: widget.initialPosition,
    );
    final reopens = _reopens = SsReopenQueue(timeline);
    unawaited(
      video.waitUntilFirstFrameRendered.then(
        (_) {
          if (current()) _start?.recovered();
        },
        onError: (Object _) {},
      ),
    );
    // Turned off by the host as «None», not as the person's choice (app DEC-1015).
    _subtitleHost = ssNewSubtitleHost(
      _PlayerSubtitlePort(player, timeline),
      onTurnedOff: () => widget.onExtraSubtitleCleared?.call(),
      onHost: widget.onSubtitleHost,
    );
    // Only a loaded file's tracks: opening the stream again lists none for
    // a moment (app BUG-828).
    _tracks = player.stream.tracks.listen((tracks) {
      if (!current() || reopens.superseded) return;
      final subtitles = ssSubtitleTracksToTell(tracks);
      if (subtitles == null) return;
      widget.onSubtitleTracks?.call(subtitles);
      widget.onAudioTracks?.call(ssAudioTrackInfos(tracks.audio));
    });
    unawaited(_putBackSubtitle(player));
    final watch = _watch;
    _unstick = _unstickFor(url, player, video, watch, timeline);

    // A new player starts again from the initial position: what the one
    // before said no longer counts.
    final positions = widget.onPosition == null
        ? null
        : SsPositionReporter(
            interval: widget.positionInterval,
            onPosition: (position, duration) =>
                widget.onPosition?.call(position, duration),
          );
    _positions = positions;
    player.stream.position.listen(timeline.heardPosition);
    player.stream.duration.listen(timeline.heardDuration);
    timeline.positions.listen((p) {
      positions?.update(position: p);
      // The video moved on after an error: the error was not the end of
      // it, such as a hardware decoder that did not open (app BUG-279).
      if (_recovery.moved(p) && mounted && _error.isNotEmpty) {
        setState(() => _error = '');
      }
    });
    timeline.durations.listen((d) => positions?.update(duration: d));
    player.stream.completed.listen((completed) {
      if (completed && current() && !reopens.superseded) widget.onCompleted?.call();
    });

    player.stream.error.listen((err) {
      if (!current() || reopens.superseded) return;
      watch?.error(err);
      // "Failed to recognize file format" means the torrent hasn't buffered
      // enough data yet. Let the current opening schedule its retry.
      if (ssIsFormatNotReady(err)) {
        _start?.retry(() {
          if (current()) _startPlayer(url);
        });
        return;
      }
      _recovery.failed();
      _fail(widget.strings.playerError(err));
    });
    player.stream.buffering.listen((buffering) {
      if (current()) widget.onBufferingChanged?.call(buffering);
    });
    player.stream.width.listen((w) {
      if (w != null && w > 0 && _noVideoFrames && current()) {
        setState(() => _noVideoFrames = false);
      }
    });
    // iOS simulator: detect missing video frames after 4s.
    if (Platform.isIOS) {
      Future.delayed(const Duration(seconds: 4), () {
        if (!current()) return;
        final w = player.state.width;
        if (w == null || w == 0) {
          setState(() => _noVideoFrames = true);
        }
      });
    }

    unawaited(_open(player, url, watch));
    if (mounted) setState(() {});
  }

  /// The unstick of [player], for a local stream when the app wants one:
  /// armed at the first frame, it opens the stream again where the player
  /// is ([_reopenAt]).
  SsPlayerUnstick? _unstickFor(
    String url,
    Player player,
    VideoController video,
    SsPlayerWatch? watch,
    SsPlayerTimeline timeline,
  ) {
    final after = widget.unstickAfter;
    final platform = player.platform;
    if (after == null || !ssIsLoopback(Uri.tryParse(url)) || platform is! NativePlayer) {
      return null;
    }
    final unstick = SsPlayerUnstick(
      after: after,
      read: () => ssReadPlayerMotion(
        (name) => platform.getProperty(name, waitForInitialization: false),
      ),
      onStuck: () {
        if (!mounted || !identical(player, _player)) return;
        watch?.unstuck();
        // Where the player is or, while it gets there, where it goes.
        unawaited(_reopenAt(timeline.position));
      },
      onGoing: () {
        if (mounted && identical(player, _player)) watch?.going();
      },
    );
    unawaited(
      video.waitUntilFirstFrameRendered.then(
        (_) => unstick.arm(),
        onError: (Object _) {},
      ),
    );
    return unstick;
  }

  /// Disposes the current player, through its [SsPlayerWatch] if any.
  void _disposePlayer() {
    _unstick?.close();
    _unstick = null;
    unawaited(_tracks?.cancel());
    _tracks = null;
    _subtitleHost?.dispose();
    _subtitleHost = null;
    _reopens?.dispose();
    _reopens = null;
    _timeline?.dispose();
    _timeline = null;
    final player = _player;
    _player = null;
    _videoController = null;
    _positions = null;
    final watch = _watch;
    _watch = null;
    if (player == null) return;
    unawaited(watch == null ? player.dispose() : watch.dispose(player));
  }

  Future<void> _open(Player player, String url, SsPlayerWatch? watch) async {
    final platform = player.platform;
    if (platform is NativePlayer && ssIsLoopback(Uri.tryParse(url))) {
      // Read when the stream opens, so it has to be set before open().
      try {
        await platform.setProperty(
          'network-timeout',
          _localNetworkTimeoutSeconds,
        );
      } on AssertionError {
        // The player was disposed meanwhile: the check below stops here.
      }
    }
    if (!mounted || !identical(player, _player)) return;
    final start = widget.initialPosition;
    await player.open(Media(url, start: start > Duration.zero ? start : null));
    watch?.opened();
  }

  /// Opens the stream again at [target], keeping the chosen tracks.
  ///
  /// A seek queues behind a read that is waiting for data: with no network
  /// timeout (see [_localNetworkTimeoutSeconds]) it would run only once the
  /// awaited pieces arrive, maybe never. Opening again aborts that read, the
  /// server sees the connection close, and a new request asks for [target].
  Future<void> _reopenAt(Duration target) async {
    final player = _player;
    final timeline = _timeline;
    final reopens = _reopens;
    if (player == null || timeline == null || reopens == null || !mounted) {
      return;
    }
    _start?.recovered();
    // During another reopen the player is stopped: what that one took.
    final (:audio, :subtitle, :play) = _reopenKeeps.take((
      audio: player.state.track.audio,
      subtitle: player.state.track.subtitle,
      play: player.state.playing,
    ), reopening: timeline.isReopening);
    await reopens.run(
      target,
      () => player.open(Media(widget.streamUrl, start: target), play: play),
      (current) => _restoreTracks(player, audio, subtitle, current),
    );
  }

  /// How long a player waits for the file's tracks before keeping its
  /// default ones.
  static const _tracksTimeout = Duration(seconds: 15);

  /// Puts back [SsVideoPlayer.initialSubtitle] once [player] knows the
  /// file's tracks.
  Future<void> _putBackSubtitle(Player player) async {
    final choice = widget.initialSubtitle;
    if (choice == null) return;
    try {
      final tracks = await player.stream.tracks.firstWhere(ssTracksLoaded).timeout(_tracksTimeout);
      if (!mounted || !identical(player, _player)) return;
      final files = [for (final f in widget.torrentFiles) if (f.isSubtitle) f.index];
      final restored = ssSubtitleToRestore(
        choice,
        ssSubtitleTrackInfos(tracks.subtitle),
        files,
        pending: widget.pendingSubtitleFiles,
      );
      if (restored != null) await _applySubtitle(restored);
    } on TimeoutException {
      // The file did not load in time: its default subtitle stays.
    } on StateError {
      // The player was disposed while waiting.
    }
  }

  /// A subtitle chosen in the menu: on screen, then told to the host.
  Future<void> _chooseSubtitle(SsSubtitleChoice choice) async {
    await _applySubtitle(choice);
    widget.onSubtitleChosen?.call(choice);
  }

  Future<void> _applySubtitle(SsSubtitleChoice choice) async {
    final player = _player;
    final host = _subtitleHost;
    if (player == null || host == null) return;
    if (choice is SsSubtitleExtra) {
      widget.onExtraSubtitleSelected?.call(choice.id, host);
      return;
    }
    if (widget.selectedExtraSubtitleId != null) {
      host.clear();
      widget.onExtraSubtitleCleared?.call();
    }
    switch (choice) {
      case SsSubtitleNone():
        await player.setSubtitleTrack(SubtitleTrack.no());
      case SsSubtitleEmbedded(:final id):
        final track = player.state.tracks.subtitle.where((t) => t.id == id).firstOrNull;
        if (track != null) await player.setSubtitleTrack(track);
      case SsSubtitleFile(:final fileIndex):
        final urlOf = widget.streamUrlBuilder;
        final file = widget.torrentFiles.where((f) => f.index == fileIndex).firstOrNull;
        if (urlOf == null || file == null) return;
        // Prioritize download of the subtitle file
        widget.onFileSelectRequested?.call(fileIndex);
        await player.setSubtitleTrack(SubtitleTrack.uri(urlOf(fileIndex), title: file.name));
      case SsSubtitleExtra():
        break;
    }
  }

  Future<void> _restoreTracks(
    Player player,
    AudioTrack audio,
    SubtitleTrack subtitle,
    bool Function() current,
  ) async {
    final keepAudio = audio.id != 'auto';
    final keepSubtitle = subtitle.id != 'auto';
    if (!keepAudio && !keepSubtitle) return;
    if (keepSubtitle && (subtitle.id == 'no' || subtitle.uri)) {
      await player.setSubtitleTrack(subtitle);
      if (!current()) return;
    }
    final embeddedSubtitle = keepSubtitle && subtitle.id != 'no' && !subtitle.uri;
    if (!keepAudio && !embeddedSubtitle) return;
    try {
      // The reopened file lists its tracks again once it is loaded.
      final tracks = await player.stream.tracks
          .firstWhere(
            (t) =>
                (!keepAudio || t.audio.any((a) => a.id == audio.id)) &&
                (!embeddedSubtitle ||
                    t.subtitle.any((s) => s.id == subtitle.id)),
          )
          .timeout(_tracksTimeout);
      if (!current()) return;
      if (keepAudio) {
        await player.setAudioTrack(
          tracks.audio.firstWhere((a) => a.id == audio.id),
        );
      }
      if (embeddedSubtitle && current()) {
        await player.setSubtitleTrack(
          tracks.subtitle.firstWhere((s) => s.id == subtitle.id),
        );
      }
    } on TimeoutException {
      // The file did not load in time: its default tracks stay.
    } on StateError {
      // The player was disposed while waiting.
    }
  }

  Widget _buildControls(VideoState state) {
    // None only between two players, or after dispose.
    final timeline = _timeline;
    if (timeline == null) return const SizedBox.shrink();
    return SsPlayerOverlay(
      player: state.widget.controller.player,
      timeline: timeline,
      torrentStatus: widget.torrentStatus,
      error: _error,
      isFullscreen: widget.isFullscreen,
      onFullscreenToggle: widget.onFullscreenToggle,
      torrentFiles: widget.torrentFiles,
      streamUrlBuilder: widget.streamUrlBuilder,
      onFileSelectRequested: widget.onFileSelectRequested,
      pendingSubtitleFiles: widget.pendingSubtitleFiles,
      onSeek: widget.onSeek,
      onPlayPause: widget.onPlayPause,
      title: widget.title,
      onBack: widget.onBack,
      onReopenAt: widget.streamUrl.startsWith('file://') ? null : _reopenAt,
      strings: widget.strings,
      topBarActions: widget.topBarActions,
      extraSubtitles: widget.extraSubtitles,
      selectedExtraSubtitleId: widget.selectedExtraSubtitleId,
      subtitleHost: _subtitleHost,
      subtitleScale: widget.subtitleScale ?? _localSubtitleScale,
      appWait: widget.appWait,
      onSubtitleChosen: _chooseSubtitle,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _start?.cancel();
    // The point reached, before the player that knows it goes.
    _positions?.flush();
    _disposePlayer();
    _localSubtitleScale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_videoController != null) {
      return ssPlayerView(_videoController!, _buildControls);
    }

    return PlayerOpening(
      onBack: widget.onBack,
      error: _error,
      url: widget.showStreamUrl ? widget.streamUrl : null,
      message: _noVideoFrames ? widget.strings.noVideoFrames : widget.strings.connecting,
      retry: () {
        if (_error.isEmpty) return;
        unawaited(_probeAndPlay());
        setState(() {});
      },
    );
  }
}

/// [SsSubtitlePort] over a media_kit [Player].
class _PlayerSubtitlePort implements SsSubtitlePort {
  _PlayerSubtitlePort(this._player, this._timeline);

  final Player _player;
  final SsPlayerTimeline _timeline;

  /// Not the zeros of a stream opened again (app BUG-835).
  @override
  Stream<Duration> get position => _timeline.positions;

  @override
  bool get playing => _player.state.playing;

  @override
  Stream<bool> get playingChanges => _player.stream.playing;

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Stream<List<String>> get subtitleLines => _player.stream.subtitle;

  @override
  List<SsSubtitleTrackInfo> get tracks => ssSubtitleTrackInfos(_player.state.tracks.subtitle);

  @override
  Future<void> selectTrack(String id) async {
    final track = _player.state.tracks.subtitle.where((t) => t.id == id).firstOrNull;
    if (track != null) await _player.setSubtitleTrack(track);
  }

  @override
  Future<void> selectUri(String uri, {String? title}) => _player.setSubtitleTrack(SubtitleTrack.uri(uri, title: title));

  @override
  Future<void> selectNone() => _player.setSubtitleTrack(SubtitleTrack.no());
}
