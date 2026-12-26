import 'package:flutter/widgets.dart';

/// The host owns the waiting button. The player supplies the same skip
/// controls around it while the ordinary controls are visible.
class HoldTransport extends InheritedWidget {
  final Widget Function(Widget) wrap;
  const HoldTransport({super.key, required super.child, required this.wrap});

  static Widget around(BuildContext context, Widget button) =>
      context.dependOnInheritedWidgetOfExactType<HoldTransport>()?.wrap(
        button,
      ) ??
      button;

  @override
  bool updateShouldNotify(HoldTransport oldWidget) => wrap != oldWidget.wrap;
}
