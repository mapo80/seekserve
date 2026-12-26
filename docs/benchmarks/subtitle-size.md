# Subtitle size in Last Light

Open **Subtitles** or **Audio and subtitles** and tap **Text size**.
Use A−, A+ or the slider to choose 75% through 200% in five-point
steps. The white mark on the rail and **Reset** both indicate 100%.
The sample works between cues and with subtitles off. Back returns to
the selected track. **Done** closes the sheet. Adjustments take effect
immediately.

| [Tracks](../player/tracks.png) | [Portrait editor](../player/subtitle-size.png) |
| --- | --- |
| ![Audio and subtitle tracks with the size entry](../player/tracks.png) | ![Text size at 125 percent](../player/subtitle-size.png) |

[Landscape editor](../player/subtitle-landscape.png) and
[the matching cue during playback](../player/subtitle-playback.png) show
the same 125% setting. The [capture test](../../flutter_seekserve_ui/test/player_scene_test.dart)
sends a controlled text cue through the media_kit stream over a fictional
still and renders the real Flutter layer. This verifies the UI after the
decoder has supplied text. The still is used only by the test.

## Ownership and persistence

A Flutter route test pushed a movie, wrote 1.35 into PageStorage under a
profile-specific PageStorageKey, verified the read and popped the route.
A fresh movie route with the same key read null. A retry in one player
and a later film on a different route have different lifetimes.

The player therefore accepts one optional host-owned notifier. Keep it
above the movie routes, load its initial value from the active profile
and save changes in the app if they should survive restart.

```dart
final subtitleScale = ValueNotifier<double>(1.0);

Widget movie(String url) => SsVideoPlayer(
  streamUrl: url,
  subtitleScale: subtitleScale,
);
```

The host may update the notifier after an asynchronous read. Changing
profiles can also replace it while the sheet is open. The owner disposes
the notifier after the last player using it has gone. A player with no
notifier retains the choice in its own state through retries, fullscreen
and changes of URL. The UI package writes no global preference or file.

## Rendering

[SubtitleText](../../flutter_seekserve_ui/lib/src/player/ss_subtitle_text.dart)
uses the viewport's shorter side divided by 20, bounded to 20–32 logical
pixels. It multiplies that base by the chosen factor and applies the
platform text scaler once. Finite input is clamped and rounded to the
nearest step. Non-finite input displays 100%. Reading a malformed value
leaves the host's data untouched.

One layer presents text delivered by media_kit and lines supplied by the
app. Native plain text keeps literal angle brackets and line breaks.
Host markup retains italics. Selecting a host overlay hides the source
track even while waiting for a translation. Empty lines have no text
layout. White text and a black translucent background stay independent
of the theme accent, which colours the size rail and Done button.

These controls operate on text cues. They cannot resize text baked into
video frames, image subtitles or subtitles drawn directly by libass.
Standalone media_kit Video retains its own subtitle configuration.

## Checks on Flutter 3.50.4

The [widget tests](../../flutter_seekserve_ui/test/player_view_test.dart)
mount the production Video and controls with a simulated playback backend.
They check cue text, presentation, geometry and interaction. Captures use
the SDK's Roboto and icon fonts. They do not measure decode time or GPU
throughput.

| Case | Earlier observation | Verified result |
| --- | --- | --- |
| 390 × 844, two lines at the default size | Native 12.749 dp, host 24 dp | Both 20 dp with line breaks and host italics intact |
| Size editor without a live cue | No size entry | Preview at 100%, then 105% after one increment. The next cue uses 21 dp. |
| 640 × 360, 52 dp left or right inset | Horizontal centres 338 and 302 dp | Both 320 dp, with controls shown, hidden and with host text |
| 568 × 280 with a title and Back | Two lines overlapped the play button by 13.5 dp | Text ends at y = 104, play begins at y = 120 |
| 390 × 844, controls visible | Text crossed the seek rail | Cue ends at y = 736 and rail starts at y = 740 |
| Replacing a movie route | A route-local bucket lost the value | Shared notifier retained 105% on a new VideoState |
| 180 horizontal movements in the size slider | No editor | 24 distinct value changes, zero video control rebuilds, zero track selections |

Additional cases cover right-to-left input, 200% system text scaling,
48 dp targets, screen reader adjustments, 75% and 200% endpoints,
reset, rotation, changing profiles with the editor open, silent gaps,
invalid preferences and listener cleanup. The colour test switched
the open sheet to turquoise and measured 433 matching pixels on its
size control. Rasterization can vary, so the test requires a visible
sample rather than that exact count.

Controls move out of the way when the editor opens. During normal
playback the text sits 24 dp above the safe bottom. With the controls
visible, the cue sits above the timeline on tall screens and near the
top on short ones. The geometry tests cover two lines at the default
size. Long paragraphs or maximum text scaling can occupy more of the
video on small screens.

The test named `Italian size controls update the same active cue at 100, 150 and 200 percent`
originally found no Italian size action in an English-only test host.
The [host configuration](../ADOPTION.md#subtitle-rendering) now resolves
Italian and passes its translated track labels. The sample and the same
active cue rendered at 20, 30 and 40 logical pixels. Reset restored 20.
No video control rebuild or track selection occurred during adjustment.

All 218 tests in the UI package passed. The measured run loaded all
groups in one isolate. Use the following commands from the repository
root for the usual per-file checks. The final command regenerates the
Flutter captures in the documentation directory.

```sh
cd flutter_seekserve_ui
flutter pub get
flutter test --no-pub -j 1 -r expanded test/player_view_test.dart test/player_scene_test.dart
flutter test --no-pub -j 1 -r expanded
flutter test --no-pub -j 1 --dart-define=PLAYER_DOCS="$(cd ../docs && pwd)" test/player_scene_test.dart
```
