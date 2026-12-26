# SeekServe Flutter app

Browse torrents, pick a video and play it as it downloads. This app uses [SeekServe widgets](../flutter_seekserve_ui/) for the library and the player. The [plugin example](../flutter_seekserve/example/) uses Provider and Material for the library. Both open the same [SsVideoPlayer](../flutter_seekserve_ui/lib/src/player/ss_video_player.dart).

<table>
  <tr>
    <td align="center"><a href="../docs/player/portrait.png"><img src="../docs/player/portrait.png" width="216" alt="Playback controls in portrait"></a></td>
    <td align="center"><a href="../docs/player/fine-seek.png"><img src="../docs/player/fine-seek.png" width="216" alt="Fine seeking and the selected time"></a></td>
    <td align="center"><a href="../docs/player/tracks.png"><img src="../docs/player/tracks.png" width="216" alt="Audio, volume and subtitle options"></a></td>
  </tr>
</table>

The [Flutter scene test](../flutter_seekserve_ui/test/player_scene_test.dart) renders the production controls over a still. It crops the still for portrait. Live playback preserves the video's aspect ratio.

## Find your way around

| Screen | What you can do |
|---|---|
| [Library](lib/screens/home_screen.dart) | Add a magnet or a readable torrent file. Open an existing torrent or remove it. |
| [Torrent details](lib/screens/torrent_detail_screen.dart) | Inspect progress, choose a file and start streaming. |
| [Player](lib/screens/player_screen.dart) | Tap to hide controls, double-tap either side to jump ten seconds, or slide up from the timeline and drag sideways for fine seeking. Open the track sheet for volume, mute, audio and captions. |

The file name, back action and fullscreen behavior come from the route. Playback controls, errors and retries come from the player. Fullscreen hides transfer statistics. The first **Back** restores system bars and rotation. The next **Back** closes the player.

### Subtitle size

In the subtitle controls, open **Text size** to preview a change, drag the slider or tap **A−** and **A+**. **Reset** returns to 100%. The app remembers the size across films and app launches. Playback without text captions or their controls never reads the preference. See [storage and regression checks](../docs/benchmarks/subtitle-preferences.md).

This app uses BitTorrent directly. Peers can see your network address. Choose a source you have permission to access.

## Build for Android

Read the [Android build guide](../docs/SDK_REFERENCE.md#android) for prerequisites and x64 emulator targets. For arm64, run the following from the repository root. Local release builds use the sample project's development signing key.

```sh
./scripts/build-flutter-natives.sh android
cd flutter_seekserve_app
flutter pub get
flutter build apk --release --target-platform android-arm64
```

## Check the player route

Run the [widget tests](test/player_screen_test.dart) from this directory. They exercise the named route, fullscreen transitions, back navigation, duplicate transfer reports and failed stream requests. The tests use controlled responses. See the [player measurements](../docs/benchmarks/player.md) and [design study](../docs/design/README.md) for the controls themselves.

```sh
flutter pub get
flutter test --no-pub -j 1 -r expanded
```
