import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve/seekserve.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:provider/provider.dart';

import '../providers/seekserve_provider.dart';

class PlayerScreen extends StatefulWidget {
  final String streamUrl;
  final String torrentId;
  final String fileName;

  const PlayerScreen({
    super.key,
    required this.streamUrl,
    required this.torrentId,
    required this.fileName,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  static final _strings = SsStrings(
    cannotReachBuilder: (_) => 'Could not connect to the stream.',
    playerErrorBuilder: (_) => 'Could not play this video.',
  );
  bool _fullscreen = false;

  void _toggleFullscreen() {
    setState(() => _fullscreen = !_fullscreen);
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
    if (_fullscreen) _systemUi(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<Object?>(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen) _toggleFullscreen();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Selector<SeekServeProvider, TorrentStatus?>(
          selector: (_, source) =>
              _fullscreen ? null : source.getStatus(widget.torrentId),
          shouldRebuild: (before, after) => _stats(before) != _stats(after),
          builder: (context, status, _) => SsVideoPlayer(
            subtitleScale: context.read<SeekServeProvider>().subtitleScale,
            streamUrl: widget.streamUrl,
            title: widget.fileName,
            onBack: () => Navigator.of(context).maybePop(),
            isFullscreen: _fullscreen,
            onFullscreenToggle: _toggleFullscreen,
            torrentStatus: status,
            strings: _strings,
            showStreamUrl: false,
          ),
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
