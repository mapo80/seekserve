import 'package:flutter/widgets.dart';

import '../theme/ss_theme.dart';
import 'ss_track_panel.dart';
import 'ss_player_accent.dart';

/// A single option in a [SsTrackSelector].
class SsTrackOption {
  final String id;
  final String label;
  final String? subtitle;

  /// A disabled option shows dimmed and does not respond.
  final bool enabled;

  const SsTrackOption({
    required this.id,
    required this.label,
    this.subtitle,
    this.enabled = true,
  });
}

/// A bottom-anchored overlay panel for selecting audio or subtitle tracks.
///
/// Use [SsTrackSelector.show] to display it as a route overlay.
class SsTrackSelector extends StatelessWidget {
  final String title;
  final List<SsTrackOption> options;
  final String? selectedId;
  final ValueChanged<String> onSelected;

  const SsTrackSelector({
    super.key,
    required this.title,
    required this.options,
    this.selectedId,
    required this.onSelected,
  });

  /// Shows the selector as a bottom-anchored overlay.
  static Future<String?> show(
    BuildContext context, {
    required String title,
    required List<SsTrackOption> options,
    String? selectedId,
  }) {
    return Navigator.of(context).push<String>(
      PageRouteBuilder(
        opaque: false,
        barrierDismissible: true,
        barrierColor: const Color(0x80000000),
        pageBuilder: (ctx, anim, anim2) {
          final theme = SsTheme.of(ctx);
          return DefaultTextStyle(
            style: theme.bodyStyle.copyWith(decoration: TextDecoration.none),
            child: SsTrackSelector(
              title: title,
              options: options,
              selectedId: selectedId,
              onSelected: (id) => Navigator.of(ctx).pop(id),
            ),
          );
        },
        transitionsBuilder: (ctx, anim, anim2, child) {
          return SlideTransition(
            position: Tween(begin: const Offset(0, 1), end: Offset.zero)
                .animate(
                  CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
                ),
            child: child,
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => TrackPanel(
    title: title,
    accent: playerAccent(SsTheme.of(context)),
    groups: [
      (
        title: title,
        selected: selectedId,
        options: options,
        choose: onSelected,
      ),
    ],
  );
}
