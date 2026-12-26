import 'package:flutter/widgets.dart';

/// The stored value is a factor. Work in integer percentages in the editor
/// so a sequence of steps can return to exactly 100%.
const minSubtitlePercent = 75;
const maxSubtitlePercent = 200;
const subtitleStep = 5;

int subtitlePercent(double factor) {
  if (!factor.isFinite) return 100;
  final bounded = factor.clamp(
    minSubtitlePercent / 100,
    maxSubtitlePercent / 100,
  );
  return (bounded * 100 / subtitleStep).round() * subtitleStep;
}

/// Text, never video pixels, sets the size. Both menu and film use the same
/// viewport and apply the platform text scaler once, including non-linear ones.
class SubtitleText extends StatelessWidget {
  final String text;
  final int? percent;
  final bool markup;
  const SubtitleText(
    this.text, {
    super.key,
    required this.percent,
    this.markup = false,
  });

  @override
  Widget build(BuildContext context) {
    final shortest = MediaQuery.maybeSizeOf(context)?.shortestSide ?? 390;
    // The standalone SsSubtitleLine keeps its original 24 dp styling.
    final size = percent == null
        ? 24.0
        : (shortest / 20).clamp(20.0, 32.0) * percent! / 100;
    return RichText(
      textAlign: TextAlign.center,
      textScaler: percent == null
          ? TextScaler.noScaling
          : MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling,
      text: TextSpan(
        style: TextStyle(
          fontFamily: DefaultTextStyle.of(context).style.fontFamily,
          height: 1.4,
          fontSize: size,
          color: const Color(0xFFFFFFFF),
          backgroundColor: const Color(0xAA000000),
        ),
        text: markup ? null : text,
        children: markup ? _spans(text) : null,
      ),
    );
  }

  /// `<i>…</i>` as italic spans; any other tag is dropped.
  static List<TextSpan> _spans(String text) {
    final spans = <TextSpan>[];
    var italic = false;
    var at = 0;
    for (final m in RegExp(
      r'<(/?)i>|<[^>]*>',
      caseSensitive: false,
    ).allMatches(text)) {
      if (m.start > at) {
        spans.add(
          TextSpan(
            text: text.substring(at, m.start),
            style: italic ? const TextStyle(fontStyle: FontStyle.italic) : null,
          ),
        );
      }
      if (m.group(0)!.toLowerCase() == '<i>') italic = true;
      if (m.group(0)!.toLowerCase() == '</i>') italic = false;
      at = m.end;
    }
    if (at < text.length) {
      spans.add(
        TextSpan(
          text: text.substring(at),
          style: italic ? const TextStyle(fontStyle: FontStyle.italic) : null,
        ),
      );
    }
    return spans;
  }
}
