import 'package:flutter/widgets.dart';

/// The player uses a narrow marker for long timelines. Other sliders use
/// their original round thumb and have no dependency on playback units.
class MediaRail extends InheritedWidget {
  const MediaRail({super.key, required super.child});
  @override
  bool updateShouldNotify(MediaRail oldWidget) => false;
}
