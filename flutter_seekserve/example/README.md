# flutter_seekserve_example

The smallest use of `flutter_seekserve`: an engine, a torrent, the choice of a file and `media_kit` on its stream URL. The whole app, with the widgets of `flutter_seekserve_ui`, is [flutter_seekserve_app](../../flutter_seekserve_app/README.md).

The native library comes first ([flutter_seekserve](../README.md)), then `flutter run`. It uses BitTorrent directly, with no proxy.

`flutter analyze` reports one error here, known: a `switch` on `SeekServeEvent` that does not handle `TorrentPaused` and `TorrentResumed` (`lib/providers/seekserve_provider.dart`).
