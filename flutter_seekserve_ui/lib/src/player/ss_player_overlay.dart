import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve/seekserve.dart';
import 'package:media_kit/media_kit.dart';

import '../atoms/ss_slider.dart';
import '../atoms/ss_slider_skin.dart';
import '../theme/ss_theme.dart';
import '../utils/format.dart';
import 'ss_extra_subtitles.dart';
import 'ss_hold_overlay.dart';
import 'ss_hold_transport.dart';
import 'ss_app_wait.dart';
import 'ss_buffering_overlay.dart';
import 'ss_player_status_bar.dart';
import 'ss_player_timeline.dart';
import 'ss_strings.dart';
import 'ss_subtitle_choice.dart';
import 'ss_subtitle_text.dart';
import 'ss_track_selector.dart';
import 'ss_track_panel.dart';
import 'ss_player_accent.dart';

part 'ss_player_controls.dart';
part 'ss_player_volume.dart';

bool _italian(BuildContext context) =>
    Localizations.maybeLocaleOf(context)?.languageCode == 'it';

/// Full-screen overlay rendered via Video's `controls` parameter.
///
/// Tap anywhere to show/hide. Auto-hides after 4 seconds of inactivity.
class SsPlayerOverlay extends StatefulWidget {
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
  final ValueNotifier<double> subtitleScale;
  final ValueListenable<SsHold?>? appWait;

  /// Puts on screen a subtitle chosen in the menu and tells the host.
  final Future<void> Function(SsSubtitleChoice choice) onSubtitleChosen;

  const SsPlayerOverlay({
    super.key,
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
    required this.subtitleScale,
    this.appWait,
    required this.onSubtitleChosen,
  });

  @override
  State<SsPlayerOverlay> createState() => _PlayerOverlayState();
}

class _PlayerOverlayState extends State<SsPlayerOverlay> {
  bool _visible = true;
  Timer? _hideTimer;
  Timer? _doubleTapWindow;
  Offset? _lastTap;

  static const _arrowBack = IconData(0xe092, fontFamily: 'MaterialIcons');
  static const _fullscreen = IconData(0xe2cb, fontFamily: 'MaterialIcons');
  static const _fullscreenExit = IconData(0xe2cc, fontFamily: 'MaterialIcons');
  static const _playArrow = IconData(0xe4cb, fontFamily: 'MaterialIcons');
  static const _pause = IconData(0xe47c, fontFamily: 'MaterialIcons');
  static const _replay10 = IconData(0xe524, fontFamily: 'MaterialIcons');
  static const _forward10 = IconData(0xe2c5, fontFamily: 'MaterialIcons');

  final _scrubbing = ValueNotifier(false);
  Route<void>? _tracks;
  late final _sheetStyle = ValueNotifier((
    accent: const Color(0x00000000),
    scale: widget.subtitleScale,
  ));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refreshOpenSheet(_accent);
  }

  @override
  void didUpdateWidget(SsPlayerOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.subtitleScale != oldWidget.subtitleScale) {
      _refreshOpenSheet(_accent);
    }
  }

  // The sheet lives in the Navigator outside the local theme. Forward theme
  // and profile changes without recreating the route or losing its selection.
  void _refreshOpenSheet(Color accent) {
    if (_tracks == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tracks != null) {
        _sheetStyle.value = (accent: accent, scale: widget.subtitleScale);
      }
    });
  }

  static const _audiotrack = IconData(0xe0b6, fontFamily: 'MaterialIcons');
  static const _subtitles = IconData(0xe619, fontFamily: 'MaterialIcons');

  /// Whether the video plays, for the waiting buttons.
  late final ValueNotifier<bool> _playing = ValueNotifier(
    widget.player.state.playing,
  );
  late final StreamSubscription<bool> _playingChanges = widget
      .player
      .stream
      .playing
      .listen((playing) => _playing.value = playing);

  @override
  void initState() {
    super.initState();
    _playingChanges;
    _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _doubleTapWindow?.cancel();
    unawaited(_playingChanges.cancel());
    _playing.dispose();
    _scrubbing.dispose();
    _sheetStyle.dispose();
    final tracks = _tracks;
    if (tracks != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (tracks.isActive) tracks.navigator?.removeRoute(tracks);
      });
    }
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
    if (!mounted || _tracks != null || _scrubbing.value) return;
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _visible = false);
    });
  }

  // Show or hide immediately on the first tap. Waiting for the standard
  // double-tap recognizer would add its timeout to every single tap.
  void _surfaceTap(TapUpDetails event) {
    final point = event.localPosition;
    final width = context.size!.width;
    final side = point.dx < width / 3
        ? -1
        : point.dx > width * 2 / 3
        ? 1
        : 0;
    final last = _lastTap;
    _lastTap = null;
    _doubleTapWindow?.cancel();
    _toggle();
    if (side == 0) return;
    if (last != null && (point - last).distance < kDoubleTapSlop) {
      _seekTo(widget.timeline.skip(Duration(seconds: side * 10)));
      return;
    }
    _lastTap = point;
    _doubleTapWindow = Timer(kDoubleTapTimeout, () => _lastTap = null);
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

  String _trackLabel(bool audio, bool subs) {
    final s = widget.strings;
    if (!audio && !subs) return 'Volume';
    if (!audio) return s.subtitles;
    if (!subs) return s.audio;
    if (s.audio == 'Audio' && s.subtitles == 'Subtitles') {
      return _italian(context) ? 'Audio e sottotitoli' : 'Audio and subtitles';
    }
    return '${s.audio} / ${s.subtitles}';
  }

  Future<void> _showTracks(bool audio, bool subs) async {
    _hideTimer?.cancel();
    final tracks = widget.player.state.tracks;
    final selected = widget.player.state.track;
    final embedded = ssSubtitleTrackInfos(tracks.subtitle);
    final extra = widget.selectedExtraSubtitleId;
    final current = selected.subtitle.id;
    final subtitleId = extra != null
        ? 'extra:$extra'
        : current == 'no' || current == 'auto'
        ? 'off'
        : embedded.any((t) => t.id == current)
        ? 'embedded:$current'
        : null;
    final groups = <TrackGroup>[
      if (audio)
        (
          title: widget.strings.audio,
          selected: selected.audio.id,
          options: [
            for (final t in tracks.audio)
              if (t.id != 'auto')
                SsTrackOption(
                  id: t.id,
                  label: ssAudioTrackLabel(
                    widget.strings,
                    id: t.id,
                    title: t.title,
                    language: t.language,
                  ),
                  subtitle: t.title == null ? null : t.language,
                ),
          ],
          choose: (String id) {
            if (!mounted) return;
            final track = tracks.audio.firstWhere((t) => t.id == id);
            unawaited(widget.player.setAudioTrack(track));
          },
        ),
      if (subs)
        (
          title: widget.strings.subtitles,
          selected: subtitleId,
          options: ssSubtitleMenuOptions(
            strings: widget.strings,
            embedded: embedded,
            externalFiles: _subtitleFiles,
            extras: widget.extraSubtitles,
            pending: widget.pendingSubtitleFiles,
          ),
          choose: (String id) {
            if (!mounted) return;
            final choice = ssSubtitleChoiceOfMenuId(id, embedded);
            if (choice != null) unawaited(widget.onSubtitleChosen(choice));
          },
        ),
    ];
    final title = _trackLabel(audio, subs);
    final player = widget.player;
    _sheetStyle.value = (accent: _accent, scale: widget.subtitleScale);
    final route = PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: true,
      barrierColor: const Color(0x70000407),
      transitionDuration: const Duration(milliseconds: 160),
      reverseTransitionDuration: const Duration(milliseconds: 130),
      pageBuilder: (ctx, _, _) => ValueListenableBuilder(
        valueListenable: _sheetStyle,
        builder: (context, style, _) => TrackPanel(
          title: title,
          accent: style.accent,
          groups: groups,
          subtitleScale: subs ? style.scale : null,
          volume: _Volume(player, style.accent),
          done: () => Navigator.pop(ctx),
        ),
      ),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    );
    setState(() => _tracks = route);
    try {
      await Navigator.of(context).push(route);
    } finally {
      if (mounted) {
        setState(() => _tracks = null);
        _scheduleHide();
      }
    }
  }

  Color get _accent => playerAccent(SsTheme.of(context));
  bool get _hasHeader =>
      widget.title != null ||
      widget.onBack != null ||
      widget.topBarActions.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final showControls = _visible && _tracks == null;
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: _surfaceTap,
          child: const SizedBox.expand(),
        ),
        IgnorePointer(
          child: _Subtitles(
            player: widget.player,
            scale: widget.subtitleScale,
            host: widget.subtitleHost?.line,
            hostSelected: widget.selectedExtraSubtitleId != null,
            controlsVisible: showControls,
            header: _hasHeader,
            status: widget.error.isNotEmpty || widget.torrentStatus != null,
          ),
        ),
        IgnorePointer(
          ignoring: !showControls,
          child: AnimatedOpacity(
            opacity: showControls ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            child: LayoutBuilder(builder: _panel),
          ),
        ),
        if (!_visible) Center(child: _loading()),
        if (widget.subtitleHost != null || widget.appWait != null)
          HoldTransport(
            wrap: (button) => !_visible
                ? button
                : _Transport(
                    playing: _playing,
                    toggle: _playOrPause,
                    jump: (step) => _seekTo(widget.timeline.skip(step)),
                    wrap: (_) => button,
                  ),
            child: _wait(),
          ),
      ],
    );
  }

  Widget _wait() {
    final host = widget.subtitleHost;
    final appWait = widget.appWait;
    final hostPanel = host == null
        ? const SizedBox.shrink()
        : SsHoldOverlay.host(host, strings: widget.strings);
    if (appWait == null) return hostPanel;
    // A visible app wait uses the host's own pause policy. Keep only one
    // actionable waiting panel when both sources are active.
    return ValueListenableBuilder<SsHold?>(
      valueListenable: appWait,
      builder: (context, wait, _) => wait?.visible == true
          ? SsAppWaitOverlay(
              wait: appWait,
              playing: _playing,
              onPlayOrPause: _playOrPause,
              strings: widget.strings,
              host: host,
            )
          : hostPanel,
    );
  }

  void _playOrPause() {
    final playing = _playing.value;
    widget.player.playOrPause();
    widget.onPlayPause?.call(isPlaying: !playing);
    _onInteraction();
  }

  Widget _tools(bool wide) => StreamBuilder<Tracks>(
    stream: widget.player.stream.tracks,
    initialData: widget.player.state.tracks,
    builder: (context, snap) {
      final tracks = snap.data;
      final audio =
          (tracks?.audio.where((t) => t.id != 'auto').length ?? 0) > 1;
      final subs = ssHasSubtitleChoices(
        tracks?.subtitle ?? const [],
        hasExternalFiles: _hasExternalSubtitles,
        extras: widget.extraSubtitles,
      );
      final label = _trackLabel(audio, subs);
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _Action(
            label: label,
            onTap: () => _showTracks(audio, subs),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(!subs ? _audiotrack : _subtitles, size: 22, color: _ivory),
                if (wide) ...[
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 190),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _small,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (widget.onFullscreenToggle != null)
            _Action(
              label: widget.isFullscreen
                  ? (_italian(context)
                        ? 'Esci da schermo intero'
                        : 'Exit fullscreen')
                  : (_italian(context) ? 'Schermo intero' : 'Fullscreen'),
              onTap: () {
                widget.onFullscreenToggle!();
                _onInteraction();
              },
              child: Icon(
                widget.isFullscreen ? _fullscreenExit : _fullscreen,
                color: _ivory,
                size: 29,
              ),
            ),
        ],
      );
    },
  );

  Widget _loading() => IgnorePointer(
    child: SsLoadingCircle(
      buffering: widget.player.stream.buffering,
      bufferingNow: widget.player.state.buffering,
      playing: _playing,
      appWait: widget.appWait,
      circle: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          RepaintBoundary(
            child: SsTheme(
              data: SsTheme.of(context).copyWith(primary: _accent),
              child: const SsSpinner(size: 74),
            ),
          ),
          Positioned(
            top: 78,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xE6091115),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 7,
                ),
                child: Text(
                  widget.strings.buffering,
                  style: _small.copyWith(fontSize: 12),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _transport() => ValueListenableBuilder<bool>(
    valueListenable: _scrubbing,
    // Preserve the buffering subscription across a drag. A fresh stream
    // builder on release can miss the first event of a new request.
    builder: (context, scrubbing, child) =>
        Visibility(visible: !scrubbing, maintainState: true, child: child!),
    child: ListenableBuilder(
      listenable: Listenable.merge([
        ?widget.appWait,
        ?widget.subtitleHost?.held,
      ]),
      builder: (context, _) {
        final hold = widget.appWait?.value ?? widget.subtitleHost?.held.value;
        if (hold?.visible == true) {
          return const SizedBox.shrink();
        }
        return Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: [
            _Transport(
              playing: _playing,
              toggle: _playOrPause,
              jump: (step) => _seekTo(widget.timeline.skip(step)),
              wrap: (button) => SsWaitPlayButton(
                plain: button,
                size: 64,
                center: true,
                playing: _playing,
                onPlayOrPause: _playOrPause,
                strings: widget.strings,
                host: widget.subtitleHost,
                wait: widget.appWait,
                onTap: _onInteraction,
              ),
            ),
            if (_visible) Positioned(width: 74, height: 74, child: _loading()),
          ],
        );
      },
    ),
  );

  Widget _panel(BuildContext context, BoxConstraints size) {
    final wide = size.maxWidth >= 600;
    final short = size.maxHeight < 320;
    final margin = wide
        ? 32.0
        : size.maxWidth >= 360
        ? 24.0
        : 14.0;
    final insets = MediaQuery.maybePaddingOf(context) ?? EdgeInsets.zero;
    final padding = EdgeInsets.fromLTRB(
      margin + insets.left,
      (short ? 0 : 12) + insets.top,
      margin + insets.right,
      (short ? 0 : 8) + insets.bottom,
    );
    final top = _hasHeader;
    final theme = SsTheme.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: RepaintBoundary(
            child: _Shade(top: top, padding: padding),
          ),
        ),
        Padding(
          padding: padding,
          child: Column(
            children: [
              if (top)
                SizedBox(
                  height: 48,
                  child: RepaintBoundary(
                    child: Row(
                      children: [
                        if (widget.onBack != null)
                          _Action(
                            label: _italian(context) ? 'Indietro' : 'Back',
                            onTap: widget.onBack!,
                            child: const Icon(
                              _arrowBack,
                              size: 24,
                              color: _ivory,
                            ),
                          ),
                        Expanded(
                          child: Text(
                            widget.title ?? '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                              color: _ivory,
                            ),
                          ),
                        ),
                        ...widget.topBarActions,
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: Align(
                  alignment: Alignment(
                    0,
                    // On a short screen the header and two subtitle lines
                    // need the gap above transport. Keep all touch targets.
                    short && top
                        ? 1
                        : size.maxHeight > size.maxWidth
                        ? 0.62
                        : top
                        ? 0.18
                        : 0.43,
                  ),
                  child: _transport(),
                ),
              ),
              _SeekBar(
                timeline: widget.timeline,
                visible: _visible,
                tools: _tools(wide),
                compact: short,
                onStart: () {
                  _hideTimer?.cancel();
                  _scrubbing.value = true;
                },
                onCancel: () {
                  _scrubbing.value = false;
                  _scheduleHide();
                },
                onSeek: (target) {
                  _scrubbing.value = false;
                  _seekTo(target);
                },
              ),
              if (widget.error.isNotEmpty || widget.torrentStatus != null)
                ConstrainedBox(
                  // Keep the 64 dp transport, 96 dp timeline and optional
                  // header reachable with large text on a short screen.
                  constraints: BoxConstraints(
                    maxHeight:
                        (size.maxHeight -
                                padding.vertical -
                                160 -
                                (top ? 48 : 0))
                            .clamp(0.0, size.maxHeight),
                  ),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.error.isNotEmpty)
                          Text(
                            widget.error,
                            style: theme.captionStyle.copyWith(
                              color: theme.error,
                            ),
                          ),
                        if (widget.torrentStatus != null)
                          SsPlayerStatusBar(status: widget.torrentStatus!),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Keep the slider mounted for the whole playback session. A drag changes
/// the preview only, without rebuilding the other controls or host actions.
class _SeekBar extends StatefulWidget {
  final SsPlayerTimeline timeline;
  final bool visible;
  final bool compact;
  final Widget tools;
  final VoidCallback onStart;
  final VoidCallback onCancel;
  final ValueChanged<Duration> onSeek;

  const _SeekBar({
    required this.timeline,
    required this.visible,
    required this.compact,
    required this.tools,
    required this.onStart,
    required this.onCancel,
    required this.onSeek,
  });

  @override
  State<_SeekBar> createState() => _SeekBarState();
}

/// A single contact on the movie timeline. Work in global deltas because
/// resizing a time label can move the rail underneath a stationary finger.
class _Scrub {
  _Scrub(PointerDownEvent event, double width, this.duration, this.origin)
    : pointer = event.pointer,
      down = event.position,
      perPixel = duration / width,
      lastX = event.position.dx {
    final x = event.localPosition.dx;
    final onThumb = (x - origin / perPixel).abs() <= 12;
    value = onThumb ? origin : (x * perPixel).clamp(0, duration);
  }

  static const fineStep = 1000 / 8;
  final int pointer;
  final Offset down;
  final double duration;
  final double origin;
  final double perPixel;
  double lastX;
  late double value;
  bool fine = false;

  void move(Offset position) {
    final nextFine = perPixel > fineStep && down.dy - position.dy >= 44;
    if (fine == nextFine) {
      final delta = (position.dx - lastX) * (fine ? fineStep : perPixel);
      value = (value + delta).clamp(0, duration);
    }
    // Crossing in either direction anchors the new scale here.
    fine = nextFine;
    lastX = position.dx;
  }
}

class _SeekBarState extends State<_SeekBar> with WidgetsBindingObserver {
  Duration? _preview;
  Timer? _release;
  _Scrub? _drag;

  @override
  void dispose() {
    _release?.cancel();
    if (_drag != null) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() => _cancel();

  void _start(
    PointerDownEvent event,
    double width,
    double max,
    double position,
  ) {
    if (_drag != null ||
        event.buttons != kPrimaryButton ||
        max <= 0 ||
        width <= 0) {
      return;
    }
    _release?.cancel();
    final drag = _Scrub(event, width, max, position);
    // A second grab can start at the exact same time still held on the rail.
    setState(() {
      _drag = drag;
      _preview = Duration(milliseconds: drag.value.round());
    });
    WidgetsBinding.instance.addObserver(this);
    widget.onStart();
  }

  void _cancel() {
    if (_drag == null) return;
    WidgetsBinding.instance.removeObserver(this);
    _drag = null;
    setState(() => _preview = null);
    widget.onCancel();
  }

  void _move(PointerEvent event) {
    final drag = _drag;
    if (drag == null || drag.pointer != event.pointer) return;
    final fine = drag.fine;
    drag.move(event.position);
    final target = Duration(milliseconds: drag.value.round());
    if (drag.fine != fine || target != _preview) {
      setState(() => _preview = target);
    }
  }

  void _finish(PointerUpEvent event) {
    final drag = _drag;
    if (drag == null || drag.pointer != event.pointer) return;
    _move(event);
    if (drag.value.round() == drag.origin.round()) {
      _cancel();
      return;
    }
    WidgetsBinding.instance.removeObserver(this);
    // Hide the panel on release even when the last move has already painted.
    // Keep the thumb steady while the player catches up with the seek.
    setState(() => _drag = null);
    _commit(drag.value);
  }

  void _commit(double value) {
    // The Android driver calls this same callback directly on SsSlider.
    widget.onSeek(Duration(milliseconds: value.round()));
    if (_preview == null) return;
    _release?.cancel();
    _release = Timer(const Duration(seconds: 1), () {
      setState(() => _preview = null);
    });
  }

  Widget _rail(SsThemeData theme, double position, double max) {
    // The player owns this gesture from contact to release. Generic
    // horizontal-drag recognizers lose the vertical lift and its origin.
    final next = (position + 1000).clamp(0.0, max);
    final previous = (position - 1000).clamp(0.0, max);
    String label(double ms) =>
        formatDuration(Duration(milliseconds: ms.round()));
    return LayoutBuilder(
      builder: (context, constraints) {
        return Semantics(
          container: true,
          slider: true,
          label: _italian(context)
              ? 'Posizione di riproduzione'
              : 'Playback position',
          value: label(position),
          increasedValue: position < max ? label(next) : null,
          decreasedValue: position > 0 ? label(previous) : null,
          onIncrease: position < max ? () => _commit(next) : null,
          onDecrease: position > 0 ? () => _commit(previous) : null,
          excludeSemantics: true,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (event) =>
                _start(event, constraints.maxWidth, max, position),
            onPointerMove: _move,
            onPointerCancel: (event) {
              if (_drag?.pointer == event.pointer) _cancel();
            },
            onPointerUp: _finish,
            child: RawGestureDetector(
              gestures: {
                EagerGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      EagerGestureRecognizer
                    >(EagerGestureRecognizer.new, (_) {}),
              },
              child: MediaRail(
                child: SsSlider(
                  height: 48,
                  value: position,
                  max: max > 0 ? max : 1,
                  activeColor: playerAccent(theme),
                  trackColor: const Color(0x75FFFFFF),
                  onChangeEnd: _commit,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = SsTheme.of(context);

    final timeline = widget.timeline;
    return RepaintBoundary(
      child: StreamBuilder<Duration>(
        stream: timeline.durations,
        builder: (context, _) {
          final duration = timeline.duration;
          final maxMs = duration.inMilliseconds.toDouble();
          // Duration remains live even when hidden. Read the timeline
          // directly on reveal, including a target still being reopened.
          return StreamBuilder<Duration>(
            stream: widget.visible && _preview == null
                ? timeline.positions
                : null,
            builder: (context, _) {
              final position = _preview ?? timeline.position;
              final posMs = maxMs > 0
                  ? position.inMilliseconds.toDouble().clamp(0.0, maxMs)
                  : 0.0;
              final drag = _drag;
              return Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _rail(theme, posMs, maxMs),
                      SizedBox(
                        height: 48,
                        child: Row(
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        formatDuration(position),
                                        style: _small,
                                      ),
                                      const Text(
                                        '   /   ',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: Color(0x88FFFFFF),
                                        ),
                                      ),
                                      RepaintBoundary(
                                        child: Text(
                                          formatDuration(duration),
                                          style: _small.copyWith(
                                            color: const Color(0xFFD0D8DA),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            RepaintBoundary(child: widget.tools),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (drag != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: widget.compact ? 96 : 118,
                      child: Center(
                        child: _Preview(
                          position,
                          drag,
                          playerAccent(theme),
                          widget.compact,
                        ),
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
}

/// The host can translate a native track without exposing its source text.
/// Unsubscribe from native cues while it owns the display.
class _Subtitles extends StatelessWidget {
  final Player player;
  final ValueListenable<double> scale;
  final ValueListenable<String?>? host;
  final bool hostSelected;
  final bool controlsVisible;
  final bool header;
  final bool status;
  const _Subtitles({
    required this.player,
    required this.scale,
    required this.host,
    required this.hostSelected,
    required this.controlsVisible,
    required this.header,
    required this.status,
  });

  @override
  Widget build(BuildContext context) {
    final line = host;
    if (line == null) return _native();
    return ValueListenableBuilder<String?>(
      valueListenable: line,
      builder: (context, text, _) =>
          text == null ? _native() : _cue(context, text, markup: true),
    );
  }

  Widget _native() {
    if (hostSelected || (player.platform?.configuration.libass ?? false)) {
      return const SizedBox.shrink();
    }
    return StreamBuilder<List<String>>(
      key: ObjectKey(player),
      stream: player.stream.subtitle,
      initialData: player.state.subtitle,
      builder: (context, snapshot) => _cue(
        context,
        (snapshot.data ?? const <String>[])
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .join('\n'),
      ),
    );
  }

  Widget _cue(BuildContext context, String text, {bool markup = false}) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    // Mirror an asymmetric cutout so the text stays centred on the picture.
    final insets = MediaQuery.maybePaddingOf(context) ?? EdgeInsets.zero;
    final margin = max(16.0, max(insets.left, insets.right));
    return SafeArea(
      minimum: EdgeInsets.symmetric(horizontal: margin),
      child: LayoutBuilder(
        builder: (context, size) {
          // With the chrome up, use the larger clear space above the
          // transport on short screens and above the rail on tall screens.
          final high = controlsVisible && size.maxHeight < 600;
          final top = high
              ? (header ? 48.0 : 0.0) + (size.maxHeight < 320 ? 0 : 12)
              : 0.0;
          final bottom = !controlsVisible
              ? 24.0
              : high
              ? 0.0
              : status
              ? 176.0
              : 108.0;
          return Padding(
            padding: EdgeInsets.only(top: top, bottom: bottom),
            child: Align(
              alignment: high ? Alignment.topCenter : Alignment.bottomCenter,
              child: RepaintBoundary(
                child: ValueListenableBuilder<double>(
                  valueListenable: scale,
                  builder: (_, value, _) => SubtitleText(
                    text,
                    percent: subtitlePercent(value),
                    markup: markup,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
