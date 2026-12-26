import 'package:flutter/widgets.dart';

import '../theme/ss_theme.dart';

/// The two unmodified presets use Last Light amber. A custom theme owns
/// the accent, even when its primary happens to match a preset's colour.
Color playerAccent(SsThemeData theme) =>
    identical(theme, SsThemeData.dark()) ||
        identical(theme, SsThemeData.light())
    ? const Color(0xFFFFB077)
    : theme.primary;
