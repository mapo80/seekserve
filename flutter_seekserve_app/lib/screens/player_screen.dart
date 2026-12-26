import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve/seekserve.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';

import '../main.dart';

class AppPlayerScreen extends StatefulWidget {
  final String streamUrl;
  final String torrentId;
  final String fileName;

  const AppPlayerScreen({
    super.key,
    required this.streamUrl,
    required this.torrentId,
    required this.fileName,
  });

  @override
  State<AppPlayerScreen> createState() => _AppPlayerScreenState();
}

class _AppPlayerScreenState extends State<AppPlayerScreen> {
  static final _strings = SsStrings(
    cannotReachBuilder: (_) => 'Could not connect to the stream.',
    playerErrorBuilder: (_) => 'Could not play this video.',
  );
  bool _fullscreen = false;
  SsTorrentManager? _manager;
  TorrentStatus? _status;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final manager = context.manager;
    if (_manager == manager) return;
    _manager?.removeListener(_onTransfer);
    _manager = manager;
    manager.addListener(_onTransfer);
    _syncStatus();
  }

  @override
  void didUpdateWidget(AppPlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.torrentId != oldWidget.torrentId) _syncStatus();
  }

  void _syncStatus() {
    _status = _fullscreen ? null : _manager!.getStatus(widget.torrentId);
  }

  void _onTransfer() {
    if (_fullscreen) return;
    final next = _manager!.getStatus(widget.torrentId);
    if (_stats(next) != _stats(_status)) setState(() => _status = next);
  }

  void _toggleFullscreen() {
    setState(() {
      _fullscreen = !_fullscreen;
      _syncStatus();
    });
    _systemUi(_fullscreen);
  }

  void _systemUi(bool fullscreen) {
    SystemChrome.setEnabledSystemUIMode(
      fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    SystemChrome.setPreferredOrientations(
      fullscreen
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : DeviceOrientation.values,
    );
  }

  @override
  void dispose() {
    _manager?.removeListener(_onTransfer);
    if (_fullscreen) _systemUi(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<ManagerScope>()!;
    return PopScope<Object?>(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen) _toggleFullscreen();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: SsVideoPlayer(
          streamUrl: widget.streamUrl,
          subtitleScale: scope.subtitleScale,
          title: widget.fileName,
          onBack: () => Navigator.of(context).maybePop(),
          isFullscreen: _fullscreen,
          onFullscreenToggle: _toggleFullscreen,
          torrentStatus: _status,
          strings: _strings,
          showStreamUrl: false,
        ),
      ),
    );
  }
}

// A poll produces fresh objects even when every visible value is unchanged.
Record? _stats(TorrentStatus? status) => status == null
    ? null
    : (
        status.state,
        status.progress,
        status.downloadRate,
        status.uploadRate,
        status.numPeers,
        status.numSeeds,
        status.streamMode,
      );
