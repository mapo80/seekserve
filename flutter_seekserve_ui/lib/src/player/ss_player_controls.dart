part of 'ss_player_overlay.dart';

const _ivory = Color(0xFFFFFAF1);
const _ink = Color(0xFF10191B);
const _small = TextStyle(
  fontSize: 14,
  fontWeight: FontWeight.w600,
  color: _ivory,
  fontFeatures: [FontFeature.tabularFigures()],
);

class _Shade extends StatelessWidget {
  final bool top;
  final EdgeInsets padding;
  const _Shade({required this.top, required this.padding});

  @override
  Widget build(BuildContext context) => FractionallySizedBox(
    child: Stack(
      fit: StackFit.expand,
      children: [
        if (top)
          Align(
            alignment: Alignment.topCenter,
            child: FractionallySizedBox(
              widthFactor: 1,
              heightFactor: .32,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: const [
                      Color(0xDB000306),
                      Color(0xA6000306),
                      Color(0x00000306),
                    ],
                    stops: [0, (0.36 + padding.top / 260).clamp(0, 0.75), 1],
                  ),
                ),
              ),
            ),
          ),
        const Align(
          alignment: Alignment.bottomCenter,
          child: FractionallySizedBox(
            widthFactor: 1,
            heightFactor: .50,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Color(0xF2000407),
                    Color(0xBB000407),
                    Color(0x00000407),
                  ],
                  stops: [0, .43, 1],
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class _Action extends StatefulWidget {
  final String label;
  final VoidCallback onTap;
  final Widget child;
  const _Action({
    required this.label,
    required this.onTap,
    required this.child,
  });
  @override
  State<_Action> createState() => _ActionState();
}

class _ActionState extends State<_Action> {
  bool pressed = false;
  void _press(bool value) {
    if (pressed != value) setState(() => pressed = value);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    excludeSemantics: true,
    button: true,
    label: widget.label,
    onTap: widget.onTap,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onTapDown: (_) => _press(true),
      onTapUp: (_) => _press(false),
      onTapCancel: () => _press(false),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Transform.scale(
            scale: pressed ? 0.94 : 1,
            child: widget.child,
          ),
        ),
      ),
    ),
  );
}

class _Transport extends StatelessWidget {
  final ValueListenable<bool> playing;
  final VoidCallback toggle;
  final ValueChanged<Duration> jump;
  final Widget Function(Widget) wrap;
  const _Transport({
    required this.playing,
    required this.toggle,
    required this.jump,
    required this.wrap,
  });

  @override
  Widget build(BuildContext context) {
    final italian = _italian(context);
    Widget skip(bool forward) => _Action(
      label: forward
          ? (italian ? 'Avanti di 10 secondi' : 'Forward 10 seconds')
          : (italian ? 'Indietro di 10 secondi' : 'Back 10 seconds'),
      onTap: () => jump(Duration(seconds: forward ? 10 : -10)),
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: const Color(0x9C040C12),
          border: Border.all(color: const Color(0x36FFFFFF)),
        ),
        child: Icon(
          forward
              ? _PlayerOverlayState._forward10
              : _PlayerOverlayState._replay10,
          color: _ivory,
          size: 32,
        ),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 244),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          skip(false),
          ValueListenableBuilder<bool>(
            valueListenable: playing,
            builder: (ctx, active, _) => wrap(
              _Action(
                label: active
                    ? (italian ? 'Pausa' : 'Pause')
                    : (italian ? 'Riproduci' : 'Play'),
                onTap: toggle,
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: _ivory,
                    boxShadow: [
                      BoxShadow(
                        color: Color(0x33000000),
                        blurRadius: 12,
                        offset: Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Icon(
                    active
                        ? _PlayerOverlayState._pause
                        : _PlayerOverlayState._playArrow,
                    color: _ink,
                    size: active ? 34 : 40,
                  ),
                ),
              ),
            ),
          ),
          skip(true),
        ],
      ),
    );
  }
}

class _Preview extends StatelessWidget {
  final Duration target;
  final _Scrub drag;
  final Color accent;
  final bool compact;
  const _Preview(this.target, this.drag, this.accent, this.compact);
  @override
  Widget build(BuildContext context) {
    final italian = _italian(context);
    final seconds = ((target.inMilliseconds - drag.origin) / 1000).round();
    final offset = seconds.abs() < 60
        ? '${seconds.abs()} s'
        : formatDuration(Duration(seconds: seconds.abs()));
    final hint = drag.fine
        ? (italian ? 'Precisione al secondo' : 'Fine seeking')
        : drag.perPixel > _Scrub.fineStep
        ? (italian ? 'Sali per affinare' : 'Slide up to fine-tune')
        : (italian ? 'Posizione' : 'Playback position');
    return IgnorePointer(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 310),
        padding: EdgeInsets.symmetric(
          horizontal: 18,
          vertical: compact ? 6 : 14,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: const Color(0xF20B1216),
          border: Border.all(color: const Color(0x30FFFFFF)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            RepaintBoundary(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  hint,
                  style: _small.copyWith(
                    fontSize: 12,
                    color: const Color(0xFFD4DADC),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    formatDuration(target),
                    style: _small.copyWith(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '${seconds < 0 ? '−' : '+'}$offset',
                    style: _small.copyWith(color: accent, fontSize: 16),
                  ),
                ],
              ),
            ),
            if (drag.fine) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 26,
                child: CustomPaint(
                  painter: _Ruler(target.inMilliseconds, accent),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Ruler extends CustomPainter {
  final int milliseconds;
  final Color accent;
  const _Ruler(this.milliseconds, this.accent);
  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.width / 2;
    final paint = Paint()..strokeWidth = 1;
    final start = (milliseconds / 1000 - middle / 8).ceil();
    for (var second = start; ; second++) {
      final x = middle + 8 * (second - milliseconds / 1000);
      if (x > size.width) break;
      final major = second % 5 == 0;
      final fade = (1 - (x - middle).abs() / middle).clamp(0.0, 1.0);
      paint.color = _ivory.withValues(alpha: (major ? 1 : .6) * fade);
      canvas.drawLine(Offset(x, major ? 5 : 14), Offset(x, 24), paint);
    }
    canvas.drawLine(
      Offset(middle, 1),
      Offset(middle, 25),
      paint
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = accent,
    );
  }

  @override
  bool shouldRepaint(_Ruler old) =>
      old.milliseconds != milliseconds || old.accent != accent;
}

/// The public standalone controls have no video view or reconnect policy.
/// Adapt their player streams to the same controls used over the movie.
class InlineTransport extends StatefulWidget {
  final Player player;
  final ValueChanged<Duration>? onSeek;
  final void Function({required bool isPlaying})? onPlayPause;
  const InlineTransport({
    super.key,
    required this.player,
    this.onSeek,
    this.onPlayPause,
  });

  @override
  State<InlineTransport> createState() => _InlineTransportState();
}

class _InlineTransportState extends State<InlineTransport> {
  final timeline = SsPlayerTimeline();
  final playing = ValueNotifier(false);
  final scrubbing = ValueNotifier(false);
  final subscriptions = <StreamSubscription<dynamic>>[];

  @override
  void initState() {
    super.initState();
    final player = widget.player;
    playing.value = player.state.playing;
    timeline.heardPosition(player.state.position);
    timeline.heardDuration(player.state.duration);
    subscriptions.addAll([
      player.stream.position.listen(timeline.heardPosition),
      player.stream.duration.listen(timeline.heardDuration),
      player.stream.playing.listen((value) => playing.value = value),
    ]);
  }

  @override
  void dispose() {
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    timeline.dispose();
    playing.dispose();
    scrubbing.dispose();
    super.dispose();
  }

  void _seek(Duration target) {
    scrubbing.value = false;
    unawaited(widget.player.seek(target));
    widget.onSeek?.call(target);
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: _ink,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: scrubbing,
            builder: (context, active, child) => Visibility(
              visible: !active,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: child!,
            ),
            child: _Transport(
              playing: playing,
              wrap: (button) => button,
              toggle: () {
                final wasPlaying = playing.value;
                unawaited(widget.player.playOrPause());
                widget.onPlayPause?.call(isPlaying: !wasPlaying);
              },
              jump: (delta) => _seek(timeline.skip(delta)),
            ),
          ),
          _SeekBar(
            timeline: timeline,
            visible: true,
            compact: true,
            tools: const SizedBox.shrink(),
            onStart: () => scrubbing.value = true,
            onCancel: () => scrubbing.value = false,
            onSeek: _seek,
          ),
        ],
      ),
    ),
  );
}

/// The same navigation and focus targets before the player owns a texture.
class PlayerOpening extends StatelessWidget {
  final VoidCallback? onBack;
  final VoidCallback retry;
  final String error;
  final String message;
  final String? url;
  const PlayerOpening({
    super.key,
    required this.onBack,
    required this.error,
    required this.message,
    required this.url,
    required this.retry,
  });
  @override
  Widget build(BuildContext context) {
    final theme = SsTheme.of(context);
    final accent = playerAccent(theme);
    final label = _italian(context) ? 'Riprova' : 'Retry';
    return ColoredBox(
      color: theme.background,
      child: SafeArea(
        child: Column(
          children: [
            if (onBack != null)
              Align(
                alignment: Alignment.topLeft,
                child: _Action(
                  label: _italian(context) ? 'Indietro' : 'Back',
                  onTap: onBack!,
                  child: Icon(
                    _PlayerOverlayState._arrowBack,
                    color: theme.onBackground,
                  ),
                ),
              ),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (error.isEmpty)
                        Text(
                          message,
                          style: theme.captionStyle,
                          textAlign: TextAlign.center,
                        )
                      else ...[
                        Text(
                          error,
                          style: theme.bodyStyle.copyWith(color: theme.error),
                          textAlign: TextAlign.center,
                        ),
                        if (url != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              url!,
                              style: theme.monoStyle.copyWith(fontSize: 10),
                              textAlign: TextAlign.center,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        const SizedBox(height: 16),
                        _Action(
                          label: label,
                          onTap: retry,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 13,
                            ),
                            decoration: BoxDecoration(
                              color: accent,
                              borderRadius: BorderRadius.circular(28),
                            ),
                            child: Text(
                              label,
                              style: _small.copyWith(
                                color: accent.computeLuminance() > .179
                                    ? _ink
                                    : _ivory,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
