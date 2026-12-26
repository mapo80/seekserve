import 'package:flutter/widgets.dart';

import 'ss_track_selector.dart';

const _white = Color(0xFFFFFAF1);
const _muted = Color(0xFFA8B5BB);

typedef TrackGroup = ({
  String title,
  String? selected,
  List<SsTrackOption> options,
  ValueChanged<String> choose,
});

/// Shared by the standalone selector and the combined player sheet.
class TrackPanel extends StatefulWidget {
  final String title;
  final List<TrackGroup> groups;
  final Color accent;
  final VoidCallback? done;
  final Widget? volume;
  const TrackPanel({
    super.key,
    required this.title,
    required this.groups,
    required this.accent,
    this.done,
    this.volume,
  });
  @override
  State<TrackPanel> createState() => _TrackPanelState();
}

class _TrackPanelState extends State<TrackPanel> {
  late final _selected = [for (final group in widget.groups) group.selected];
  @override
  void didUpdateWidget(TrackPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.groups != oldWidget.groups) {
      _selected
        ..clear()
        ..addAll(widget.groups.map((group) => group.selected));
    }
  }

  Widget _option(int index, SsTrackOption option) {
    final selected = _selected[index] == option.id;
    final color = option.enabled ? (selected ? widget.accent : _white) : _muted;
    final note = option.subtitle;
    void choose() {
      widget.groups[index].choose(option.id);
      if (mounted) setState(() => _selected[index] = option.id);
    }

    return Semantics(
      container: true,
      button: true,
      enabled: option.enabled,
      selected: selected,
      label: option.label,
      hint: note,
      excludeSemantics: true,
      onTap: option.enabled ? choose : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: option.enabled ? choose : null,
        child: Container(
          margin: const EdgeInsets.only(bottom: 3),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          constraints: const BoxConstraints(minHeight: 48),
          decoration: BoxDecoration(
            color: selected
                ? widget.accent.withValues(alpha: .115)
                : const Color(0x00000000),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      option.label,
                      style: TextStyle(
                        color: color,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (note != null && note != option.label)
                      Text(
                        note,
                        style: const TextStyle(color: _muted, fontSize: 12),
                      ),
                  ],
                ),
              ),
              if (selected)
                Icon(
                  const IconData(0xe159, fontFamily: 'MaterialIcons'),
                  size: 21,
                  color: widget.accent,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _group(int i) {
    final group = widget.groups[i];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.groups.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 9),
            child: Text(
              group.title.toUpperCase(),
              style: const TextStyle(
                letterSpacing: 1.55,
                fontSize: 11,
                color: _muted,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        for (final option in group.options) _option(i, option),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final done = Localizations.maybeLocaleOf(context)?.languageCode == 'it'
        ? 'Fine'
        : 'Done';
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 580),
          margin: const EdgeInsets.all(12),
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
          decoration: BoxDecoration(
            color: const Color(0xFC0E1519),
            border: Border.all(color: const Color(0x34FFFFFF)),
            borderRadius: BorderRadius.circular(24),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: _white,
                          fontWeight: FontWeight.w700,
                          fontSize: 19,
                          letterSpacing: -.35,
                        ),
                      ),
                    ),
                    if (widget.done != null)
                      Semantics(
                        button: true,
                        label: done,
                        onTap: widget.done,
                        container: true,
                        excludeSemantics: true,
                        child: GestureDetector(
                          onTap: widget.done,
                          behavior: HitTestBehavior.opaque,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: 48,
                              minWidth: 48,
                            ),
                            child: Center(
                              child: Text(
                                done,
                                style: TextStyle(
                                  color: widget.accent,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (widget.volume != null) widget.volume!,
              const SizedBox(height: 6),
              Flexible(
                child: LayoutBuilder(
                  builder: (_, constraints) => SingleChildScrollView(
                    child:
                        constraints.maxWidth > 480 && widget.groups.length > 1
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (var i = 0; i < widget.groups.length; i++)
                                Expanded(child: _group(i)),
                            ],
                          )
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < widget.groups.length; i++)
                                _group(i),
                            ],
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
