import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve/seekserve.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../atoms/ss_icon_button.dart';
import '../atoms/ss_slider.dart';
import '../theme/ss_theme.dart';
import '../utils/format.dart';
import 'ss_extra_subtitles.dart';
import 'ss_hold_overlay.dart';
import 'ss_app_wait.dart';
import 'ss_buffering_overlay.dart';
import 'ss_player_diagnostics.dart';
import 'ss_player_recovery.dart';
import 'ss_player_unstick.dart';
import 'ss_player_status_bar.dart';
import 'ss_player_timeline.dart';
import 'ss_reopen_memory.dart';
import 'ss_position_reporter.dart';
import 'ss_strings.dart';
import 'ss_subtitle_choice.dart';
import 'ss_track_selector.dart';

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

bool _isLocalStream(String url) {
  final host = Uri.tryParse(url)?.host;
  return host == '127.0.0.1' || host == 'localhost' || host == '::1';
}

class _SsVideoPlayerState extends State<SsVideoPlayer>
    with WidgetsBindingObserver {
  Player? _player;
  VideoController? _videoController;
  SsPlayerWatch? _watch;
  SsPlayerUnstick? _unstick;
  SsSubtitleHostController? _subtitleHost;
  StreamSubscription<Tracks>? _tracks;
  String _error = '';
  bool _noVideoFrames = false;

  /// Takes away an error of the current [_player] that the video got over
  /// (app BUG-279).
  SsPlayerRecovery _recovery = SsPlayerRecovery();
  Timer? _formatRetryTimer;

  /// Tells the app where the current [_player] is; null without
  /// [SsVideoPlayer.onPosition].
  SsPositionReporter? _positions;

  /// Where the current [_player] is, without the zeros of a stream opened
  /// again (app BUG-835, BUG-836).
  SsPlayerTimeline? _timeline;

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
    setState(() {
      _error = '';
    });

    // Local files: skip HTTP probe — media_kit handles file:// natively.
    if (widget.streamUrl.startsWith('file://')) {
      if (mounted) _startPlayer(widget.streamUrl);
      return;
    }

    try {
      final uri = Uri.parse(widget.streamUrl);
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 5);
      final request = await client.openUrl('HEAD', uri);
      final response = await request.close();
      final statusCode = response.statusCode;
      client.close();

      if (!mounted) return;

      if (statusCode >= 200 && statusCode < 400) {
        _startPlayer(widget.streamUrl);
      } else {
        _fail(widget.strings.serverError(statusCode));
      }
    } catch (e) {
      if (!mounted) return;
      _fail(widget.strings.cannotReach(e));
    }
  }

  void _startPlayer(String url) {
    _disposePlayer();
    _noVideoFrames = false;
    _recovery = SsPlayerRecovery();

    final diagnostics = widget.diagnostics;
    _player = diagnostics == null
        ? Player()
        : Player(configuration: diagnostics.playerConfiguration);
    _videoController = diagnostics == null
        ? VideoController(_player!)
        : VideoController(_player!, configuration: diagnostics.videoConfiguration);
    _watch = diagnostics == null
        ? null
        : SsPlayerWatch(diagnostics, _player!, _videoController!);
    final timeline = _timeline = SsPlayerTimeline(
      startAt: widget.initialPosition,
    );
    // Turned off by the host as «None», not as the person's choice (app DEC-1015).
    _subtitleHost = ssNewSubtitleHost(
      _PlayerSubtitlePort(_player!, timeline),
      onTurnedOff: () => widget.onExtraSubtitleCleared?.call(),
      onHost: widget.onSubtitleHost,
    );
    // Only a loaded file's tracks: opening the stream again lists none for
    // a moment (app BUG-828).
    _tracks = _player!.stream.tracks.listen((tracks) {
      final subtitles = ssSubtitleTracksToTell(tracks);
      if (subtitles == null) return;
      widget.onSubtitleTracks?.call(subtitles);
      widget.onAudioTracks?.call(ssAudioTrackInfos(tracks.audio));
    });
    unawaited(_putBackSubtitle(_player!));
    final watch = _watch;
    _unstick = _unstickFor(url, _player!, _videoController!, watch, timeline);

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
    _player!.stream.position.listen(timeline.heardPosition);
    _player!.stream.duration.listen(timeline.heardDuration);
    timeline.positions.listen((p) {
      positions?.update(position: p);
      // The video moved on after an error: the error was not the end of
      // it, such as a hardware decoder that did not open (app BUG-279).
      if (_recovery.moved(p) && mounted && _error.isNotEmpty) {
        setState(() => _error = '');
      }
    });
    timeline.durations.listen((d) => positions?.update(duration: d));
    _player!.stream.completed.listen((completed) {
      if (completed && mounted) widget.onCompleted?.call();
    });

    _player!.stream.error.listen((err) {
      watch?.error(err);
      if (!mounted) return;
      // "Failed to recognize file format" means the torrent hasn't buffered
      // enough data yet. Retry silently after 4 seconds.
      if (ssIsFormatNotReady(err)) {
        _formatRetryTimer?.cancel();
        _formatRetryTimer = Timer(const Duration(seconds: 4), () {
          if (mounted) _startPlayer(url);
        });
        return;
      }
      _recovery.failed();
      _fail(widget.strings.playerError(err));
    });
    _player!.stream.buffering.listen((buffering) {
      if (mounted) widget.onBufferingChanged?.call(buffering);
    });
    _player!.stream.width.listen((w) {
      if (w != null && w > 0 && _noVideoFrames && mounted) {
        setState(() => _noVideoFrames = false);
      }
    });
    // iOS simulator: detect missing video frames after 4s.
    if (Platform.isIOS) {
      Future.delayed(const Duration(seconds: 4), () {
        if (!mounted || _player == null) return;
        final w = _player!.state.width;
        if (w == null || w == 0) {
          setState(() => _noVideoFrames = true);
        }
      });
    }

    unawaited(_open(_player!, url, watch));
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
    if (after == null || !_isLocalStream(url) || platform is! NativePlayer) {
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
    _timeline?.dispose();
    _timeline = null;
    final player = _player;
    final watch = _watch;
    _watch = null;
    if (player == null) return;
    unawaited(watch == null ? player.dispose() : watch.dispose(player));
  }

  Future<void> _open(Player player, String url, SsPlayerWatch? watch) async {
    final platform = player.platform;
    if (platform is NativePlayer && _isLocalStream(url)) {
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
    if (player == null || timeline == null || !mounted) return;
    // During another reopen the player is stopped: what that one took.
    final (:audio, :subtitle, :play) = _reopenKeeps.take((
      audio: player.state.track.audio,
      subtitle: player.state.track.subtitle,
      play: player.state.playing,
    ), reopening: timeline.isReopening);
    // open() stops the player first: its zeros are not a point it was at.
    final reopen = timeline.reopen(target);
    try {
      await player.open(Media(widget.streamUrl, start: target), play: play);
    } on AssertionError {
      return; // disposed meanwhile
    } finally {
      timeline.opened(reopen);
    }
    if (!mounted || !identical(player, _player)) return;
    await _restoreTracks(player, audio, subtitle);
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
  ) async {
    final keepAudio = audio.id != 'auto';
    final keepSubtitle = subtitle.id != 'auto';
    if (!keepAudio && !keepSubtitle) return;
    if (keepSubtitle && (subtitle.id == 'no' || subtitle.uri)) {
      await player.setSubtitleTrack(subtitle);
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
      if (!mounted || !identical(player, _player)) return;
      if (keepAudio) {
        await player.setAudioTrack(
          tracks.audio.firstWhere((a) => a.id == audio.id),
        );
      }
      if (embeddedSubtitle) {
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
    return _PlayerOverlay(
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
      appWait: widget.appWait,
      onSubtitleChosen: _chooseSubtitle,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _formatRetryTimer?.cancel();
    // The point reached, before the player that knows it goes.
    _positions?.flush();
    _disposePlayer();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = SsTheme.of(context);

    if (_videoController != null) {
      return Video(
        controller: _videoController!,
        controls: _buildControls,
        // A host choice draws its own line: the player's subtitles stay hidden.
        subtitleViewConfiguration: SubtitleViewConfiguration(visible: widget.selectedExtraSubtitleId == null),
      );
    }

    // Error / connecting state
    return ColoredBox(
      color: theme.background,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_error.isNotEmpty) ...[
                Text(
                  _error,
                  style: theme.bodyStyle.copyWith(color: theme.error),
                  textAlign: TextAlign.center,
                ),
                if (widget.showStreamUrl) ...[
                  const SizedBox(height: 8),
                  Text(
                    widget.streamUrl,
                    style: theme.monoStyle.copyWith(fontSize: 10),
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ] else if (_noVideoFrames)
                Text(
                  widget.strings.noVideoFrames,
                  style: theme.captionStyle,
                  textAlign: TextAlign.center,
                )
              else
                Text(widget.strings.connecting, style: theme.captionStyle),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Overlay controls (private)
// ---------------------------------------------------------------------------

/// Full-screen overlay rendered via Video's `controls` parameter.
///
/// Tap anywhere to show/hide. Auto-hides after 4 seconds of inactivity.
class _PlayerOverlay extends StatefulWidget {
  final Player player;

  /// Where [player] is, for the seek bar and the ±10 s buttons.
  final SsPlayerTimeline timeline;
  final TorrentStatus? torrentStatus;
  final String error;
  final bool isFullscreen;
  final VoidCallback? onFullscreenToggle;
  final List<FileInfo> torrentFiles;
  final String Function(int fileIndex)? streamUrlBuilder;
  final void Function(int fileIndex)? onFileSelectRequested;
  final Set<int> pendingSubtitleFiles;
  final void Function(Duration position)? onSeek;
  final void Function({required bool isPlaying})? onPlayPause;
  final String? title;
  final VoidCallback? onBack;

  /// Opens the stream again at a position: used for seeks while playback
  /// waits for data, which a plain seek could not interrupt.
  final Future<void> Function(Duration target)? onReopenAt;

  final SsStrings strings;
  final List<Widget> topBarActions;
  final List<SsExtraSubtitle> extraSubtitles;
  final String? selectedExtraSubtitleId;
  final SsSubtitleHostController? subtitleHost;
  final ValueListenable<SsHold?>? appWait;

  /// Puts on screen a subtitle chosen in the menu and tells the host.
  final Future<void> Function(SsSubtitleChoice choice) onSubtitleChosen;

  const _PlayerOverlay({
    required this.player,
    required this.timeline,
    this.torrentStatus,
    this.error = '',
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
    this.onReopenAt,
    this.strings = const SsStrings(),
    this.topBarActions = const [],
    this.extraSubtitles = const [],
    this.selectedExtraSubtitleId,
    this.subtitleHost,
    this.appWait,
    required this.onSubtitleChosen,
  });

  @override
  State<_PlayerOverlay> createState() => _PlayerOverlayState();
}

class _PlayerOverlayState extends State<_PlayerOverlay> {
  bool _visible = true;
  Timer? _hideTimer;

  /// Where the seek bar points while it is dragged, and briefly after the
  /// release until the player reports the new position.
  Duration? _scrubTarget;
  Timer? _scrubTimer;

  static const _arrowBack = IconData(0xe092, fontFamily: 'MaterialIcons');
  static const _fullscreen = IconData(0xe2cb, fontFamily: 'MaterialIcons');
  static const _fullscreenExit = IconData(0xe2cc, fontFamily: 'MaterialIcons');
  static const _playArrow = IconData(0xe4cb, fontFamily: 'MaterialIcons');
  static const _pause = IconData(0xe47c, fontFamily: 'MaterialIcons');
  static const _replay10 = IconData(0xe524, fontFamily: 'MaterialIcons');
  static const _forward10 = IconData(0xe2c5, fontFamily: 'MaterialIcons');

  /// What the ±10 s buttons jump.
  static const _skipStep = Duration(seconds: 10);
  static const _audiotrack = IconData(0xe0b6, fontFamily: 'MaterialIcons');
  static const _subtitles = IconData(0xe619, fontFamily: 'MaterialIcons');

  /// Whether the video plays, for the waiting buttons.
  late final ValueNotifier<bool> _playing = ValueNotifier(widget.player.state.playing);
  late final StreamSubscription<bool> _playingChanges =
      widget.player.stream.playing.listen((playing) => _playing.value = playing);

  @override
  void initState() {
    super.initState();
    _playingChanges;
    _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _scrubTimer?.cancel();
    unawaited(_playingChanges.cancel());
    _playing.dispose();
    super.dispose();
  }

  void _seekTo(Duration target) {
    final reopen = widget.onReopenAt;
    // A stream being opened again is not buffering for media_kit, but a
    // seek would queue behind it.
    final waits = widget.player.state.buffering || widget.timeline.isReopening;
    if (reopen != null && waits) {
      unawaited(reopen(target));
    } else {
      widget.player.seek(target);
    }
    widget.onSeek?.call(target);
    _onInteraction();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _visible = false);
    });
  }

  void _toggle() {
    setState(() {
      _visible = !_visible;
      if (_visible) _scheduleHide();
    });
  }

  void _onInteraction() => _scheduleHide();

  List<FileInfo> get _subtitleFiles =>
      widget.torrentFiles.where((f) => f.isSubtitle).toList();

  bool get _hasExternalSubtitles =>
      _subtitleFiles.isNotEmpty && widget.streamUrlBuilder != null;

  Future<void> _showAudioTrackSelector() async {
    final tracks = widget.player.state.tracks.audio;
    final current = widget.player.state.track.audio;

    final options = tracks
        .where((t) => t.id != 'auto')
        .map((t) => SsTrackOption(
              id: t.id,
              label: ssAudioTrackLabel(
                widget.strings,
                id: t.id,
                title: t.title,
                language: t.language,
              ),
              subtitle: t.language,
            ))
        .toList();

    if (options.isEmpty) return;

    final selected = await SsTrackSelector.show(
      context,
      title: widget.strings.audio,
      options: options,
      selectedId: current.id,
    );

    if (selected != null && mounted) {
      final track = tracks.firstWhere((t) => t.id == selected);
      widget.player.setAudioTrack(track);
    }
    _onInteraction();
  }

  Future<void> _showSubtitleSelector() async {
    final embeddedTracks = widget.player.state.tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final current = widget.player.state.track.subtitle;
    final options = ssSubtitleMenuOptions(
      strings: widget.strings,
      embedded: ssSubtitleTrackInfos(embeddedTracks),
      externalFiles: _subtitleFiles,
      extras: widget.extraSubtitles,
      pending: widget.pendingSubtitleFiles,
    );

    // Determine current selection ID. External tracks have no stable
    // "current" ID from media_kit, so they are not highlighted.
    String? selectedId;
    final extra = widget.selectedExtraSubtitleId;
    if (extra != null) {
      selectedId = 'extra:$extra';
    } else if (current.id == 'no' || current.id == 'auto') {
      selectedId = 'off';
    } else if (embeddedTracks.any((t) => t.id == current.id)) {
      selectedId = 'embedded:${current.id}';
    }

    final selected = await SsTrackSelector.show(
      context,
      title: widget.strings.subtitles,
      options: options,
      selectedId: selectedId,
    );

    if (selected == null || !mounted) return;

    final choice = ssSubtitleChoiceOfMenuId(selected, ssSubtitleTrackInfos(embeddedTracks));
    if (choice != null) unawaited(widget.onSubtitleChosen(choice));
    _onInteraction();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // Background tap area — catches taps not handled by controls
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
        ),
        // Buffering indicator for a film that wants to go, unless the app
        // says the wait itself (app DEC-1016, DEC-1023).
        SsLoadingCircle(
          buffering: widget.player.stream.buffering,
          bufferingNow: widget.player.state.buffering,
          playing: _playing,
          appWait: widget.appWait,
          circle: _circle(),
        ),
        // The host's subtitle line, under the controls.
        if (widget.subtitleHost != null)
          IgnorePointer(child: SsSubtitleLine(text: widget.subtitleHost!.line)),
        // The host's hold: the message and the bar while the video waits.
        if (widget.subtitleHost != null)
          SsHoldOverlay.host(widget.subtitleHost!, strings: widget.strings),
        // The app's own wait: the video that loads, Tor away (app DEC-1016).
        if (widget.appWait != null)
          SsAppWaitOverlay(
            wait: widget.appWait!,
            playing: _playing,
            onPlayOrPause: _playOrPause,
            strings: widget.strings,
            host: widget.subtitleHost,
          ),
        // Controls overlay (shown/hidden with fade)
        IgnorePointer(
          ignoring: !_visible,
          child: AnimatedOpacity(
            opacity: _visible ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 250),
            child: _buildControlsPanel(),
          ),
        ),
      ],
    );
  }

  // ▶/⏸ of the controls. During a hold of the host, or a wait of the app, it
  // is the waiting button with its ring (app DEC-988, DEC-1012, DEC-1016): a
  // real pause or back to waiting, never the video let go; in the [center]
  // it gives way to the panel's own.
  Widget _playButton(double size, {bool center = false}) => ValueListenableBuilder<bool>(
        valueListenable: _playing,
        builder: (ctx, playing, _) => SsWaitPlayButton(
          plain: SsIconButton(
            icon: playing ? _pause : _playArrow,
            size: size,
            color: const Color(0xFFFFFFFF),
            onPressed: _playOrPause,
          ),
          size: size,
          center: center,
          playing: _playing,
          onPlayOrPause: _playOrPause,
          strings: widget.strings,
          host: widget.subtitleHost,
          wait: widget.appWait,
          onTap: _onInteraction,
        ),
      );

  void _playOrPause() {
    final playing = _playing.value;
    widget.player.playOrPause();
    widget.onPlayPause?.call(isPlaying: !playing);
    _onInteraction();
  }

  // The player's own circle while it loads, with its words.
  Widget _circle() => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SsSpinner(),
            const SizedBox(height: 8),
            Text(
              widget.strings.buffering,
              style: const TextStyle(fontSize: 13, color: Color(0xCCFFFFFF)),
            ),
          ],
        ),
      );

  Widget _buildControlsPanel() {
    final theme = SsTheme.of(context);

    return Column(
      children: [
        // -- Top gradient: track selectors + fullscreen --
        Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xCC000000), Color(0x00000000)],
            ),
          ),
          padding: EdgeInsets.only(
            top: widget.isFullscreen ? 16.0 : 4.0,
            left: 4,
            right: 4,
          ),
          child: StreamBuilder<Tracks>(
            stream: widget.player.stream.tracks,
            // The controls are built again when a host choice changes the
            // subtitle configuration: start from the tracks the player knows,
            // or the buttons go until the video lists them again (app BUG-785).
            initialData: widget.player.state.tracks,
            builder: (ctx, tracksSnap) {
              final tracks = tracksSnap.data;
              final hasMultipleAudio =
                  (tracks?.audio.where((t) => t.id != 'auto').length ?? 0) > 1;
              final showAudio = hasMultipleAudio;
              final showSubs = ssHasSubtitleChoices(
                tracks?.subtitle ?? const [],
                hasExternalFiles: _hasExternalSubtitles,
                extras: widget.extraSubtitles,
              );

              return Row(
                children: [
                  if (widget.onBack != null)
                    SsIconButton(
                      icon: _arrowBack,
                      color: const Color(0xFFFFFFFF),
                      onPressed: () {
                        widget.onBack?.call();
                        _onInteraction();
                      },
                    ),
                  if (widget.title != null)
                    Expanded(
                      child: Text(
                        widget.title!,
                        style: const TextStyle(
                          color: Color(0xFFFFFFFF),
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )
                  else
                    const Spacer(),
                  ...widget.topBarActions,
                  if (showAudio)
                    SsIconButton(
                      icon: _audiotrack,
                      color: const Color(0xFFFFFFFF),
                      onPressed: () {
                        _showAudioTrackSelector();
                        _onInteraction();
                      },
                    ),
                  if (showSubs)
                    SsIconButton(
                      icon: _subtitles,
                      color: const Color(0xFFFFFFFF),
                      onPressed: () {
                        _showSubtitleSelector();
                        _onInteraction();
                      },
                    ),
                  SsIconButton(
                    icon: widget.isFullscreen ? _fullscreenExit : _fullscreen,
                    color: const Color(0xFFFFFFFF),
                    onPressed: () {
                      widget.onFullscreenToggle?.call();
                      _onInteraction();
                    },
                  ),
                ],
              );
            },
          ),
        ),

        // -- Center: play/pause --
        const Spacer(),
        _playButton(52, center: true),
        const Spacer(),

        // -- Bottom gradient: seek + transport + status --
        Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [Color(0xCC000000), Color(0x00000000)],
            ),
          ),
          padding: EdgeInsets.only(
            bottom: widget.isFullscreen ? 16.0 : 0.0,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Seek bar
              _buildSeekBar(theme),
              // Transport buttons
              _buildTransportRow(),
              // Error
              if (widget.error.isNotEmpty)
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  color: theme.error.withValues(alpha: 0.15),
                  child: Text(
                    widget.error,
                    style: theme.captionStyle.copyWith(color: theme.error),
                  ),
                ),
              // Torrent status bar
              if (widget.torrentStatus != null)
                SsPlayerStatusBar(status: widget.torrentStatus!),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSeekBar(SsThemeData theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: StreamBuilder<Duration>(
        stream: widget.timeline.positions,
        initialData: widget.timeline.position,
        builder: (ctx, posSnap) {
          return StreamBuilder<Duration>(
            stream: widget.timeline.durations,
            initialData: widget.timeline.duration,
            builder: (ctx, durSnap) {
              final duration = durSnap.data ?? Duration.zero;
              final position = _scrubTarget ?? posSnap.data ?? Duration.zero;
              final maxMs = duration.inMilliseconds.toDouble();
              // At the start while the length is not known, even for a
              // film resumed further on.
              final posMs = maxMs > 0
                  ? position.inMilliseconds.toDouble().clamp(0.0, maxMs)
                  : 0.0;

              return Row(
                children: [
                  Text(
                    formatDuration(position),
                    style: const TextStyle(
                      color: Color(0xCCFFFFFF),
                      fontSize: 12,
                    ),
                  ),
                  Expanded(
                    child: SsSlider(
                      value: posMs,
                      max: maxMs > 0 ? maxMs : 1.0,
                      activeColor: theme.primary,
                      trackColor: const Color(0x40FFFFFF),
                      onChanged: (v) {
                        _scrubTimer?.cancel();
                        setState(
                          () => _scrubTarget =
                              Duration(milliseconds: v.toInt()),
                        );
                        _onInteraction();
                      },
                      // One seek where the drag ends: seeking on every drag
                      // update opened a stream request each time, and the
                      // server takes at most four at once.
                      onChangeEnd: (v) {
                        _seekTo(Duration(milliseconds: v.toInt()));
                        _scrubTimer = Timer(const Duration(seconds: 1), () {
                          if (mounted) setState(() => _scrubTarget = null);
                        });
                      },
                    ),
                  ),
                  Text(
                    formatDuration(duration),
                    style: const TextStyle(
                      color: Color(0xCCFFFFFF),
                      fontSize: 12,
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildTransportRow() {
    return StreamBuilder<bool>(
      stream: widget.player.stream.playing,
      initialData: widget.player.state.playing,
      builder: (ctx, snap) {
        // Counted from where the player is, or goes while it gets there
        // (app BUG-836): two taps are two.
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SsIconButton(
              icon: _replay10,
              color: const Color(0xFFFFFFFF),
              onPressed: () => _seekTo(widget.timeline.skip(-_skipStep)),
            ),
            _playButton(32),
            SsIconButton(
              icon: _forward10,
              color: const Color(0xFFFFFFFF),
              onPressed: () => _seekTo(widget.timeline.skip(_skipStep)),
            ),
          ],
        );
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
