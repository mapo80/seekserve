part of 'ss_track_panel.dart';

class _SizeEntry extends StatelessWidget {
  final ValueNotifier<double> scale;
  final VoidCallback onTap;
  const _SizeEntry({required this.scale, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final label = Localizations.maybeLocaleOf(context)?.languageCode == 'it'
        ? 'Dimensione testo'
        : 'Text size';
    return ValueListenableBuilder<double>(
      valueListenable: scale,
      builder: (_, value, _) {
        final percent = '${subtitlePercent(value)}%';
        return Semantics(
          label: label,
          value: percent,
          button: true,
          container: true,
          excludeSemantics: true,
          onTap: onTap,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(13),
                color: const Color(0x0FFFFFFF),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: const TextStyle(
                        color: _white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    percent,
                    style: const TextStyle(
                      color: _white,
                      fontSize: 14,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(
                    IconData(
                      0xe15f,
                      fontFamily: 'MaterialIcons',
                      matchTextDirection: true,
                    ),
                    color: _muted,
                    size: 20,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SizeButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final Widget child;
  const _SizeButton({
    required this.label,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onTap != null,
    label: label,
    excludeSemantics: true,
    container: true,
    onTap: onTap,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Center(widthFactor: 1, heightFactor: 1, child: child),
      ),
    ),
  );
}

class _SizeEditor extends StatelessWidget {
  final ValueNotifier<double> scale;
  final Color accent;
  const _SizeEditor({required this.scale, required this.accent});

  void _change(int percent) {
    scale.value = percent.clamp(minSubtitlePercent, maxSubtitlePercent) / 100;
  }

  @override
  Widget build(BuildContext context) {
    final italian = Localizations.maybeLocaleOf(context)?.languageCode == 'it';
    final reset = italian ? 'Ripristina' : 'Reset';
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep every control stationary while a sample wraps to another line.
        final previewHeight = (constraints.maxHeight - 106).clamp(
          64.0,
          constraints.maxWidth > 480 ? 112.0 : 146.0,
        );
        return SingleChildScrollView(
          child: ValueListenableBuilder<double>(
            valueListenable: scale,
            builder: (_, value, _) {
              final percent = subtitlePercent(value);
              final decrease = percent <= minSubtitlePercent
                  ? null
                  : () => _change(percent - subtitleStep);
              final increase = percent >= maxSubtitlePercent
                  ? null
                  : () => _change(percent + subtitleStep);
              Widget step(bool up) {
                final action = up ? increase : decrease;
                return _SizeButton(
                  label: up
                      ? (italian
                            ? 'Aumenta dimensione sottotitoli'
                            : 'Increase subtitle size')
                      : (italian
                            ? 'Riduci dimensione sottotitoli'
                            : 'Decrease subtitle size'),
                  onTap: action,
                  child: Text(
                    up ? 'A+' : 'A−',
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      color: action == null ? _muted : _white,
                      fontWeight: FontWeight.w600,
                      fontSize: up ? 21 : 17,
                    ),
                  ),
                );
              }

              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      alignment: Alignment.center,
                      height: previewHeight,
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFF34464F), Color(0xFF19262E)],
                        ),
                      ),
                      child: SingleChildScrollView(
                        child: SubtitleText(
                          italian ? 'Cambia la marea.' : 'The tide is turning.',
                          percent: percent,
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        step(false),
                        Expanded(
                          child: _SizeRail(
                            label: italian
                                ? 'Dimensione sottotitoli'
                                : 'Subtitle size',
                            percent: percent,
                            accent: accent,
                            decrease: decrease,
                            increase: increase,
                            change: _change,
                          ),
                        ),
                        step(true),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '$percent%',
                              style: const TextStyle(
                                color: _white,
                                fontSize: 21,
                                fontWeight: FontWeight.w700,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                          _SizeButton(
                            label: reset,
                            onTap: () => _change(100),
                            child: Text(
                              reset,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                                color: _white,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _SizeRail extends StatelessWidget {
  final String label;
  final int percent;
  final Color accent;
  final VoidCallback? decrease;
  final VoidCallback? increase;
  final ValueChanged<int> change;
  const _SizeRail({
    required this.label,
    required this.percent,
    required this.accent,
    required this.decrease,
    required this.increase,
    required this.change,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    label: label,
    slider: true,
    value: '$percent%',
    container: true,
    excludeSemantics: true,
    onIncrease: increase,
    onDecrease: decrease,
    increasedValue: increase == null ? null : '${percent + subtitleStep}%',
    decreasedValue: decrease == null ? null : '${percent - subtitleStep}%',
    child: LayoutBuilder(
      builder: (context, constraints) {
        final rtl = Directionality.of(context) == TextDirection.rtl;
        const span = maxSubtitlePercent - minSubtitlePercent;
        const inset = 10.0;
        final width = constraints.maxWidth - 2 * inset;
        void position(double x) {
          if (width <= 0) return;
          final t = ((x - inset) / width).clamp(0.0, 1.0);
          change(
            minSubtitlePercent +
                ((rtl ? 1 - t : t) * span / subtitleStep).round() *
                    subtitleStep,
          );
        }

        final progress = (percent - minSubtitlePercent) / span;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (event) => position(event.localPosition.dx),
          onHorizontalDragStart: (event) => position(event.localPosition.dx),
          onHorizontalDragUpdate: (event) => position(event.localPosition.dx),
          child: SizedBox(
            height: 48,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: inset),
              child: Stack(
                alignment: AlignmentDirectional.centerStart,
                clipBehavior: Clip.none,
                children: [
                  _track(const Color(0x50FFFFFF)),
                  FractionallySizedBox(
                    widthFactor: progress,
                    child: _track(accent),
                  ),
                  PositionedDirectional(
                    start: width * (100 - minSubtitlePercent) / span - 1,
                    child: Container(width: 2, height: 10, color: _white),
                  ),
                  PositionedDirectional(
                    start: width * progress - 9,
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: accent,
                        border: Border.all(width: 1.5, color: _white),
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
  );

  Widget _track(Color color) => Container(
    height: 4,
    width: double.infinity,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(2),
    ),
  );
}
