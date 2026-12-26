part of 'ss_player_overlay.dart';

/// Volume is independent of the movie timeline and never queues a seek.
class _Volume extends StatefulWidget {
  final Player player;
  final Color accent;
  const _Volume(this.player, this.accent);
  @override
  State<_Volume> createState() => _VolumeState();
}

class _VolumeState extends State<_Volume> {
  double _restore = 100;
  double? _drag;
  void _set(double level) {
    final value = level.clamp(0.0, 100.0);
    if (value > 0) _restore = value;
    unawaited(widget.player.setVolume(value));
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<double>(
    stream: widget.player.stream.volume,
    initialData: widget.player.state.volume,
    builder: (context, snapshot) {
      final value = _drag ?? (snapshot.data ?? 100).clamp(0.0, 100.0);
      final muted = value == 0;
      final it = _italian(context);
      String percent(double v) => '${v.round()}%';
      return Row(
        children: [
          _Action(
            label: muted
                ? (it ? 'Riattiva audio' : 'Unmute')
                : (it ? 'Disattiva audio' : 'Mute'),
            onTap: () {
              if (!muted) _restore = value;
              _set(muted ? _restore : 0);
            },
            child: Icon(
              muted
                  ? const IconData(0xe6c4, fontFamily: 'MaterialIcons')
                  : const IconData(0xe6c5, fontFamily: 'MaterialIcons'),
              size: 22,
              color: _ivory,
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                double level(double dx) =>
                    (100 * dx / constraints.maxWidth).clamp(0.0, 100.0);
                return Semantics(
                  container: true,
                  slider: true,
                  excludeSemantics: true,
                  label: 'Volume',
                  value: percent(value),
                  onIncrease: value < 100 ? () => _set(value + 5) : null,
                  onDecrease: value > 0 ? () => _set(value - 5) : null,
                  increasedValue: percent((value + 5).clamp(0, 100)),
                  decreasedValue: percent((value - 5).clamp(0, 100)),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (event) => _set(level(event.localPosition.dx)),
                    onHorizontalDragStart: (event) =>
                        setState(() => _drag = level(event.localPosition.dx)),
                    onHorizontalDragUpdate: (event) =>
                        setState(() => _drag = level(event.localPosition.dx)),
                    onHorizontalDragCancel: () => setState(() => _drag = null),
                    onHorizontalDragEnd: (_) {
                      final target = _drag;
                      if (target != null) _set(target);
                      setState(() => _drag = null);
                    },
                    child: SizedBox(
                      height: 48,
                      child: Stack(
                        alignment: Alignment.centerLeft,
                        children: [
                          Container(
                            height: 4,
                            decoration: BoxDecoration(
                              color: const Color(0x40FFFFFF),
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          FractionallySizedBox(
                            widthFactor: value / 100,
                            child: Container(
                              height: 4,
                              decoration: BoxDecoration(
                                color: widget.accent,
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                          Align(
                            alignment: Alignment(2 * value / 100 - 1, 0),
                            child: Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                color: widget.accent,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          SizedBox(
            width: 62,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(percent(value), style: _small),
            ),
          ),
        ],
      );
    },
  );
}
