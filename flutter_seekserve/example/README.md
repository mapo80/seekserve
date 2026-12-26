# SeekServe plugin example

A small Flutter app that connects [SeekServeClient](../README.md) to [SsVideoPlayer](../../flutter_seekserve_ui/lib/src/player/ss_video_player.dart) through Provider. The [standalone app](../../flutter_seekserve_app/) uses the same player with a different library screen.

[![Flutter playback controls over a fixed test image](../../docs/player/landscape.png)](../../docs/design/README.md)

The [scene test](../../flutter_seekserve_ui/test/player_scene_test.dart) renders these controls over a still. The app plays the video you select.

## Try a stream

1. Paste a magnet link or enter the path of a readable `.torrent` file and tap **Add**. The app starts without a sample torrent.
2. Open the torrent. The file list appears when the metadata arrives, even if you opened it earlier.
3. Pick a video. Audio and subtitle files stay visible without starting playback. The app opens only the selected video.
4. Double-tap either side to skip ten seconds. For precision, keep touching the timeline, slide up, then move sideways. Release to seek.
5. Open **Text size** in the subtitle controls to preview and adjust captions. The example remembers your choice while this app session is open. The [standalone app](../../docs/benchmarks/subtitle-preferences.md) also saves it across launches.
6. In fullscreen, **Back** restores the system bars and rotation. Press it again to return to the file list.

The example uses BitTorrent directly, so peers can see your network address. Choose a source you have permission to access. The [provider](lib/providers/seekserve_provider.dart) passes the stream URL to the [player route](lib/screens/player_screen.dart) without printing it. Player errors omit the address and raw decoder text. **Retry** opens the same source.

## Build for Android

Follow the [SDK prerequisites](../../docs/SDK_REFERENCE.md#android) and run these commands from the repository root for arm64. The SDK guide also covers x64 emulators. The example uses a development signing key for local builds.

```sh
./scripts/build-flutter-natives.sh android
cd flutter_seekserve/example
flutter pub get
flutter build apk --release --target-platform android-arm64
```

## Check the integration

From this package directory run the [player route tests](test/player_screen_test.dart) and [provider tests](test/seekserve_provider_test.dart). They use a fake engine and controlled HTTP responses. The [playback benchmarks](../../docs/benchmarks/player.md) cover the shared controls separately.

```sh
flutter pub get
flutter test --no-pub -j 1 -r expanded
```
