import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve/seekserve.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'router.dart';
import 'subtitle_preference.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const SeekServeApp());
}

class SeekServeApp extends StatefulWidget {
  const SeekServeApp({super.key});

  @override
  State<SeekServeApp> createState() => _SeekServeAppState();
}

class _SeekServeAppState extends State<SeekServeApp> {
  final SsTorrentManager _manager = SsTorrentManager();
  SubtitlePreference? _subtitleScale;
  bool _initialised = false;

  @override
  void initState() {
    super.initState();
    _initEngine();
  }

  Future<void> _initEngine() async {
    final dir = await getApplicationDocumentsDirectory();
    final savePath = '${dir.path}${Platform.pathSeparator}seekserve';
    await Directory(savePath).create(recursive: true);

    if (!mounted) return;
    final dbPath = '$savePath${Platform.pathSeparator}seekserve_cache.db';
    _manager.init(
      savePath,
      config: SeekServeConfig(
        savePath: savePath,
        cacheDbPath: dbPath,
        streamPort: 0,
        controlPort: 0,
        logLevel: 'warn',
      ),
    );
    _subtitleScale = SubtitlePreference(
      File('${dir.path}${Platform.pathSeparator}seekserve-subtitle-size'),
    );
    setState(() => _initialised = true);
  }

  @override
  void dispose() {
    _subtitleScale?.dispose();
    _manager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SsTheme(
      data: SsThemeData.dark(),
      child: ManagerScope(
        manager: _manager,
        subtitleScale: _subtitleScale,
        child: WidgetsApp(
          title: 'SeekServe',
          color: const Color(0xFF7C4DFF),
          onGenerateRoute: AppRouter.generateRoute,
          initialRoute: '/',
          builder: (ctx, child) {
            if (!_initialised) {
              return const ColoredBox(
                color: Color(0xFF121212),
                child: Center(
                  child: Text(
                    'Starting engine...',
                    style: TextStyle(color: Color(0xFF9E9E9E), fontSize: 14),
                  ),
                ),
              );
            }
            return child ?? const SizedBox.shrink();
          },
        ),
      ),
    );
  }
}

/// Session objects owned by the app above all player routes.
class ManagerScope extends InheritedWidget {
  final SsTorrentManager manager;
  final ValueNotifier<double>? subtitleScale;

  const ManagerScope({
    super.key,
    required this.manager,
    required this.subtitleScale,
    required super.child,
  });

  static SsTorrentManager of(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<ManagerScope>()!.manager;
  }

  @override
  bool updateShouldNotify(ManagerScope old) =>
      manager != old.manager || subtitleScale != old.subtitleScale;
}

/// Extension for easy access to the manager from any widget.
extension ManagerContext on BuildContext {
  SsTorrentManager get manager => ManagerScope.of(this);
}
