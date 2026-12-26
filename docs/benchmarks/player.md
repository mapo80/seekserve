# Flutter player measurements

The host tests below isolate work inside `SsVideoPlayer`. They use Flutter on
macOS with `media_kit` 1.2.6 and `media_kit_video` 2.0.1. The Android package
`media_kit_libs_android_video` 1.3.8 references the v1.1.7 binary bundle.
The arm64 library in the device test build identifies itself as
`v0.36.0-549-g78d43740f5-dirty`. The [upstream options reference for that revision](https://github.com/mpv-player/mpv/blob/78d43740f5/DOCS/man/options.rst)
documents the mpv behavior discussed below. Check effective settings in the
running binary as the build carries local changes.

## Measured boundaries

| Test and controlled input | Earlier behavior | Candidate |
| --- | --- | --- |
| `player_start_test.dart`, 500 µs HEAD and 16,667 µs between simulated frames | Controller first requested its native handle at 16,667 µs | Requested in the mounting frame at simulated time 0 |
| `player_view_test.dart`, retry replaces a controller with no intervening loading frame | No Flutter texture after the replacement supplied its dimensions | Texture 2 mounted and survived a size reset from controller 1 |
| `reopen_queue_test.dart`, eight simultaneous +10 s skips during buffering, 20 ms per serialized open | 8 opens and 8 track restores in 160 ms | 2 opens at 10 and 80 s, 1 restore at 80 s in 40 ms |
| `player_start_test.dart`, unrecognized format on loopback | First retry scheduled after 4,000 ms | First retry after 250 ms, subsequent retries after 4,000 ms |

The first two rows compare the implementation after the initial [streaming
benchmarks](streaming-2026-12-26.md) with the subsequent Android preparation
and video widget fixes. The other rows describe the earlier round. The values
measure separate operations and cannot be added to predict startup latency.

The mounting test uses the real Dart `VideoController` and a test
`PlatformPlayer` that stops at the native handle request. The simulated
clock shows when the callback can start. It excludes CPU time, the native
decoder, Android scheduling, playback and display. The texture regression
uses the real `Video` widget with controlled dimension streams and texture
identifiers. The seek test uses the real Dart `Player` interface and a
serialized test backend. A separate [HTTP loopback comparison](streaming-2026-12-26.md#regression-checks-and-limits)
exercised the same burst with a 20 ms delay per request.

## Startup and retry

`VideoController` registers a post-frame callback before creating its platform
output. Waiting for HEAD first can move that callback to the next frame even
when loopback HTTP takes less than a millisecond. On Android the candidate
starts the loopback HEAD request and prepares one controller before yielding
the mounting frame. Media opening still requires the accepted HTTP status,
200 through 399. Files bypass HEAD. Remote hosts and other platforms keep
the sequential path.

The trade-off is native setup work for a local URL that might fail or be
superseded. The tests exercise cancellation, HTTP 503, a socket failure,
successful ownership transfer, switching A → B → A and the untouched remote
path. A failed or superseded probe releases the prepared player once.
The device test should include rapid episode switches and track peak memory
during native teardown. Native disposal can outlive the Dart widget.

`VideoState.initState` subscribes to the player's width, height and playing
streams. The dependency's `didUpdateWidget` updates view parameters without
moving these subscriptions. A key tied to the controller rebuilds that state
only on replacement. Ordinary rebuilds keep the active video. A reported
first frame or a new reopen cancels the obsolete format retry.

## Reading Android timing

Use one monotonic clock starting at the host's play or seek action. Record
these markers separately.

| Marker | What it establishes |
| --- | --- |
| `SsPlayerStage.created` | Diagnostics attached after the HTTP gate. Earlier preparation is outside this clock. |
| `opened` | The asynchronous media open command returned. |
| `firstFrame` | The controller signaled readiness. On Android this can follow `VideoOutputManager.SetSurfaceSize` as soon as nonzero video dimensions arrive. |
| `visible` | mpv reports `vo-configured=yes` with a nonempty `current-vo` other than `null`. |
| First matching screen sample | A known image or frame counter from the target timestamp appeared in the composed output. |

Android initially uses `vo=null`. When the surface identifier changes,
`AndroidVideoController.updateSurface` sets the surface size, identifier and
video output in order and seeks to the player's current position. This
additional seek can coincide with a blocked read. Flutter also waits for
dimensions and a texture identifier before mounting the texture. Consequently
neither controller readiness nor output configuration proves that the user
saw the requested frame. Measure the first matching screen sample, record
sampling cadence, and flag wrong-frame arrivals and missing samples.

## Device experiments

See the [on-screen Android results](android-visible.md) and [raw observations](data/android/) for completed trials.

Keep the production mpv profile unchanged during a Flutter A/B comparison.
A direct player used as an experimental control needs the same loopback
`network-timeout=0` as SeekServe. The default from `media_kit` is 5 seconds.
Use the same file, start offset, seek targets, audio settings, diagnostics
and network script. Alternate order and report sample count, median, p95,
failures and peak memory. Test a warm file, a partially available file,
bandwidth near the encoded bitrate and a forced outage. Count stalls and
total stalled time over the same playback window, even when the first
restart is quick.

Use `paused-for-cache` alongside screen progress for the stall count.
`media_kit` also emits `stream.buffering` on load and on changes to
`core-idle`. In [mpv's playback loop](https://github.com/mpv-player/mpv/blob/78d43740f5/player/playloop.c#L650-L699),
the initial pause option gates cache waiting during restart. With that
option off, reducing the refill threshold has no direct effect on startup.
After restart, a low cache plus demuxer and output underruns can trigger a
pause. The threshold is in seconds of buffered media, so the wall-clock
wait depends on throughput.

Each row below is a hypothesis for a separate experiment. None changes the
shipped codec or subtitle configuration.

| Variable | What to check |
| --- | --- |
| `hr-seek-framedrop=yes`, retaining `hr-seek=yes` | Allow dropping pre-target frames during precise seeking. Verify the first matching frame on long GOPs, timestamp filters and deinterlaced material. |
| `cache-on-disk=no` | Compare disk traffic, memory and backward seeks. With disk caching enabled, mpv applies demuxer byte limits to metadata. Turning it off changes the meaning of the 32 MiB forward and backward budgets set by media_kit. |
| `cache-pause-wait=0.5` or `0.25`, with `cache-pause=yes` | Compare recovery with the upstream default of 1 second of media. Lower thresholds can increase repeated stalls. Initial cache pausing also affects seeks when enabled. |
| `cache-secs=8` with `demuxer-readahead-secs=1` | Check whether limiting read-ahead reduces interference with seeks. With the cache enabled mpv uses the larger duration. Check resilience to stalls before choosing a shorter window. |

Keep stream probing and track discovery intact. Exercise embedded and
external subtitles, audio-language selection, paused seeking and resume.
The player preserves the first tap's track and play choices while a burst
of reopens is pending. A superseded restoration cannot apply a delayed track
change to the latest target.

## Flutter control updates during a seek

The [overlay widget tests](../../flutter_seekserve_ui/test/player_overlay_test.dart)
mount the controls that `SsVideoPlayer` gives to `Video`. They use a real
`SsPlayerTimeline` and a test playback backend. Flutter's
`debugOnRebuildDirtyWidget` counts builds after mounting. The baseline
moved the existing overlay into an internal file for testing and retained
its original behavior. Each counter covers only the specified input.

| Input | Widget counted | Before | After |
| --- | --- | ---: | ---: |
| 60 drag movements, 3 logical pixels every 16 simulated ms | Full controls overlay | 60 | 0 |
| Same drag | Track selector builder | 60 | 0 |
| Same drag | Boolean stream builders | 120 | 0 |
| Same drag | Slider preview | 60 | 60 |
| 60 position events after the controls faded out | Slider | 60 | 0 |
| 10 changes between playing and paused | Redundant transport stream builder | 10 | 0 |

The preview follows every movement. The normal and fine release tests
reproduce a panel that remained visible over the transport when the last
movement had already painted. The panel now disappears in the first
frame after release. The thumb holds the selected time for up to one
second while playback catches up. Grabbing it again within that second
restores the preview immediately. Cancelling the second grab restores
the latest external position, and only the first gesture sends a seek.

The hide timer pauses during a drag and resumes after release or cancellation.
Cancelling an accepted gesture previously sent a seek to 327.439 s in the
test fixture. It now restores the current position and sends zero seeks.

The slider stays mounted while hidden. It listens for duration changes and
accepts the same release callback used by the Android benchmark. Revealing
the controls reads the current timeline, including the target of an open
still in progress. The test previously displayed the stale position of
65 s and now displays the pending 92 s. The single play button observes the
existing playing notifier. Host waits, pause behavior and the public API
are unchanged.

The counts measure Flutter widget work. They do not measure display latency,
network time, decoded frames, battery use or total frame time.

## Timeline painting during a drag

The [paint tests](../../flutter_seekserve_ui/test/player_paint_test.dart) replay
two 180-move gestures against the production overlay on a 1280 × 720 host
surface. The 108-minute film starts at 42:16. The normal gesture travels
from 15% to 70% of the rail. The fine gesture starts at 75%, lifts 54 dp
and moves left by 60% of the rail. Each move advances the simulated clock
by 16,667 µs. The tests issue one seek on release and none during preview.

Flutter's debug paint hook counts existing render objects without inserting
layers into the test. The scene is a plain background to expose any paint
propagation outside the controls. Both gestures gave the same counts.

| Render object observed | Before | With isolation |
| --- | ---: | ---: |
| Scene behind the controls | 0 | 0 |
| Top and bottom gradients, each | 180 | 0 |
| Title and audio selector, each | 180 | 0 |
| Duration and precision hint, each | 180 | 0 |
| Slider with thumb, elapsed time and preview, each | 180 | 180 |

The test also prints host wall time for pointer dispatch and each debug
pump. Host load affects those values. Only the paint counts and seek
behavior are assertions. Neither the simulated frame spacing nor the
debug timings establish a device refresh rate. Recomposition and video
decoding are outside this measurement.

Flutter 3.38.9 produced six byte-identical [captures](../player/) after
the change. A separate comparison ran three passes of each version in one
isolate, in the order A, B, A, B, B, A. A was the earlier overlay and B
isolated the gradients, title, timeline, duration, tools and hint in
`RepaintBoundary` widgets. The table gives the median of each run's p50
and p95 over 180 movements, in milliseconds.

| Host debug time | A p50 | B p50 | A p95 | B p95 |
| --- | ---: | ---: | ---: | ---: |
| Normal drag | 0.577 | 0.518 | 1.034 | 0.913 |
| Fine drag | 0.469 | 0.473 | 0.773 | 0.765 |

The fine-drag timings were essentially unchanged. Host load and JIT
warm-up affected these short runs. The static paint counts were identical
across passes of each version.

An additional A, B, B, A check exercised the other controls. In each pass,
ten hide/show cycles reduced paragraph paints from 220 to 100. The scene
painted 40 times with either version. Opening and closing Audio four
times reduced paragraph paints from 208 to 80. Moving the volume slider
180 times repainted no observed part of the underlying overlay in either
version. The slider sent one volume update on release and zero seeks.

## Thumb pickup and precision seeking

The [player overlay tests](../../flutter_seekserve_ui/test/player_overlay_test.dart)
use the production `SsSlider` and timeline in a 390 × 844 logical pixel view.
The original control placed times beside the slider, leaving 222 logical
pixels for a film lasting 1 h 48 min in the test font. Each pixel spanned
29.19 seconds. Last Light places both times below the slider, giving the
same screen a 342 dp timeline. Each pixel now spans 18.95 seconds at
normal speed. Precision mode covers 0.125 seconds per dp in both layouts.

| Input on a paused film at 42:16 | Previous controls | Current controls |
| --- | --- | --- |
| Touch 5 dp right of the thumb centre and release | Seek to 44:41.945 | Stay at 42:16, zero seeks |
| Start at the same offset and lift 44 dp | Preview 44:41.945 | Preview 42:16 |
| Then move 40 dp left in eight steps and release | Seek to 25:14.378 | One seek to 42:11.000 |
| Rotate during a separate 40 dp drag | Unintended seek to 1:01:43.567 | Zero seeks, next tap works |
| Tap the centre of the rail away from the thumb | Direct seek | Direct seek to 54:00 |

Within 12 dp of the thumb centre the player measures motion from the
displayed time. Further away, a tap maps directly to the whole film. Moving
the finger up at least 44 dp enables 8 dp per second when that is finer than
the normal scale. Raising and lowering the finger both preserve the current
target when the scale changes. A 10 s clip keeps its finer natural scale.
Pointer cancellation and a display metrics change both abandon the drag.
The generic slider has no time units. The player supplies the gesture
handling and keeps the release callback available to the Android driver.

The 60-movement and 60-hidden-event build counts were unchanged after
adding precision. Eight fine movements rebuilt the slider eight times.
The release now adds one local rebuild to dismiss the preview, for nine
in total. The overlay and track selector both stayed at zero. Keeping the
transport mounted during a drag removed one buffering stream builder
reconstruction on release, taking its count from one to zero. These are
target calculations and command counts. The decoder's landing frame and
network response time require separate playback measurements.

The small-screen fixture uses 568 × 280 dp. It checks a tap 1 dp from the
corner of the forward button, a tap 23 dp from the rail centreline and a
screen-reader increment of one second. The seek rail and the waiting
transport button grew from 32 to 48 dp. The fullscreen case with torrent
status first overflowed vertically by 3 dp. Letting the centre control use
the space between the bars resolved it. Primary controls provide Italian
and English accessibility labels using the Flutter locale. Audio,
subtitles and wait labels keep the host's existing strings.

## Last Light controls and theme checks

The [overlay tests](../../flutter_seekserve_ui/test/player_overlay_test.dart)
found two play buttons in the former layout. The single 64 dp button now
sits between two 48 dp skip controls. The 568 × 280 dp case also exercises
200% text, safe insets, a long title, a host action and torrent status.
Before reserving space for transport, that combination left only 47 dp for
the play button. A scrollable status area keeps transport usable.

The first tap toggles visibility immediately, even while paused. A second
tap on the same side within Flutter's double-tap window restores the
previous visibility and requests a ten-second skip. During a host wait the
host owns the pause button and the skips stay available. The [opening
tests](../../flutter_seekserve_ui/test/player_start_test.dart) cover going
back during HEAD, a controlled 503 error, a single fresh HEAD on retry and
back navigation after a second failure. The [scene test](../../flutter_seekserve_ui/test/player_scene_test.dart)
selects Spanish audio and English captions, ignores a disabled subtitle,
and verifies the volume commands 0, 100 and 50 independently of the seek bar.

The [default](../player/landscape.png) and [custom](../player/custom.png)
captures use the same mounted player and the same playback position.
Scope the existing theme to the player to leave the surrounding app alone.

```dart
SsTheme(
  data: SsTheme.of(context).copyWith(primary: const Color(0xFF54E5D6)),
  child: SsVideoPlayer(streamUrl: url),
)
```

Unmodified dark and light presets use amber. Custom theme data supplies
its primary colour, including either preset's exact purple. The scene
test checks the rendered RGBA pixels while the theme changes. The counts
below use the host test font and a 1× raster. Text and antialiasing can
change the exact counts across Flutter builds. The checks require a
visible sample of the requested colour within each component.

| Sample | Before | After |
| --- | ---: | ---: |
| Explicit dark preset purple, 30 × 4 dp rail sample | 0 | 120 |
| Explicit light preset purple, same sample | 0 | 120 |
| Turquoise action label in an already open track sheet | 0 | 840 |
| Turquoise buffering arc, before the next animation tick | 0 | 256 |
| Turquoise host wait ring | 0 | 93 |

The rail, marker, fine-seek offset and ruler also passed the turquoise
checks. The buffering arc now repaints directly from the animation clock
and responds to colour changes without rebuilding a widget on each tick.

To reproduce the [Flutter captures](../player/) from the repository
root, run

```sh
cd flutter_seekserve_ui
flutter test --no-pub -j 1 --dart-define=PLAYER_DOCS="$(cd ../docs && pwd)" test/player_scene_test.dart
```

The test renders the production overlay over the [fictional still](../design/scene.md)
at 2× resolution. It reads the Flutter SDK's Roboto and icon fonts and
crops the still to illustrate both orientations. Production playback
keeps its existing video fit. No still or additional font is bundled by the
player. These captures use controlled player streams and do not measure
decoding speed or device frame rate.

## Run the host checks

From the repository root with Flutter available, run

```sh
cd flutter_seekserve_ui
flutter pub get
flutter test --no-pub -j 2 -r expanded test/player_start_test.dart test/player_view_test.dart test/reopen_queue_test.dart test/player_overlay_test.dart test/player_paint_test.dart test/player_scene_test.dart
flutter test --no-pub -j 2 -r expanded
flutter analyze --no-pub
```

Before the [subtitle editor](subtitle-size.md), all 201 UI tests passed on Flutter 3.38.9 and 3.50.4, including 19
overlay checks and two painting tests with identical counts on both
SDKs. Each measured run loaded all test groups in one isolate to reduce
local disk traffic. The commands above use the usual per-file isolation.
The host checks need neither a connected phone nor a public torrent.

## Local video fork and resource lifetime

[The native video package](../../external/media_kit/media_kit_video/) starts
from the published 2.0.1 sources and retains their [MIT license](../../external/media_kit/media_kit_video/LICENSE).
Its dependency on the sibling `media_kit` fork is intentional. On Android,
the core must finish native mpv destruction before running the video release
callbacks. Desktop render contexts have a different teardown order. The
package retains Android, iOS, macOS, Linux and Windows sources. Web, bundled
example projects and the duplicate adaptive and Material controls are
excluded. `Video` draws controls only when the host supplies a
`VideoControlsBuilder`. Both Flutter apps keep the same
`SsVideoPlayer` state across fullscreen transitions.

The Android channel identifies an output independently of the mpv address.
Each JNI global reference has its own owner even when Android reuses a
numeric value. A replacement retires the previous reference. Dart serializes
updates and acknowledges retirement only after reading back the disconnected
output and the new window identifier. Outstanding references are released
at confirmed native destruction. Repeated cleanup and delayed replies are
idempotent. The producer owns its surface and closes once.

An abrupt Flutter engine detach releases the texture producer and requests
disconnection. If Dart can no longer reply and the native player has not
reported destruction, a JNI reference may remain live until process exit.
Deleting it on a fixed timer could invalidate a surface still used by mpv.
The tests distinguish this unresolved shutdown path from acknowledged detach.

| Regression test | Before | With the local fork |
| --- | --- | --- |
| `VideoOutputTest` | Five checks failed, including duplicate allocations and two producer releases | Eleven checks pass with a simulated JNI allocator, late confirmations, reused numeric IDs and repeated cleanup |
| `android_output_test.dart` | Two players at the same native address shared one disposal ID | Separate IDs, video subscriptions cancelled, failed detach readback withheld acknowledgement |
| [Example transport](../../flutter_seekserve/example/test/player_screen_test.dart) | The example had a separate transport. In an earlier version 16 updates triggered 16 seeks. | The shared player owns fullscreen, title and transport. One player state and one HEAD survive the fullscreen round trip. |
| Example HEAD cleanup | A socket failure and closing the player during HEAD both left a client open | Each client closes once, including a late failure after disposal |
| [App status updates](../../flutter_seekserve_app/test/player_screen_test.dart) | Ten identical reports created ten new player widgets | Zero new widgets for ten identical reports. A changed peer count updates the same state and keeps one HEAD. |

During investigation, the original mobile and desktop controls left timers
pending after disposal. A double tap in either direction could access a
deactivated widget 400 ms later. Both apps now use the same Last Light
controls in `SsVideoPlayer`. The example waits for an explicit file
selection. Both apps keep the stream URL out of the player and connection
errors. The shared player owns playback, ±10 s skips, scrubbing, track
selection, volume and fullscreen. Its paint tests cover the single seek on release.

The current app and example checks passed on Flutter 3.38.9. The app ran
seven checks, including six player cases. The example ran eleven, including
seven player and four provider checks.

To run the checks with Flutter and a JDK, from the repository root run

```sh
cd external/media_kit/media_kit_video
flutter pub get
flutter test --no-pub -j 1 -r expanded
flutter analyze --no-pub
./test/android/run.sh
cd ../../../flutter_seekserve/example
flutter pub get
flutter test --no-pub -j 1 -r expanded
flutter analyze --no-pub
cd ../../flutter_seekserve_app
flutter pub get
flutter test --no-pub -j 1 -r expanded
flutter analyze --no-pub
```

The JVM script compiles the production output classes against small host
stand-ins for the texture registry, surface and JNI allocator. These tests
exercise ownership and scheduling. Android heap and decoder behavior require
a separate instrumented run. The normal GPU attachment retains the seek to
the current position. Skipping the first automatic seek is an isolated
experiment outside the shipped package.

## Screen ownership and dependency count

The [Android player lab](../../tests/android_player/pubspec.yaml) resolved
`wakelock_plus` 1.6.1 through `media_kit_video`. We removed that edge and
resolved the same lab again with Flutter 3.50.4 and Dart 3.14.4. Every
surviving package kept its version. The runtime set matched the prediction
from traversing the original graph without that single edge.

| Packages reachable from the lab | Before | After | Removed |
| --- | ---: | ---: | ---: |
| Runtime, including the lab itself | 39 | 18 | 21 (53.8%) |
| All packages, including tests | 50 | 34 | 16 (32%) |

Five packages remain reachable through test dependencies only. The original
APK also packaged `wakelock_plus/assets/no_sleep.js` at 13,669 bytes, or
4,666 compressed bytes. Package counts and individual asset sizes cannot
predict the final APK size or the time to first frame.

Run the following in `tests/android_player` after `flutter pub get` for each
revision. Only `dependencies` edges contribute to the runtime total.

```sh
python3 - <<'PY'
import json
from pathlib import Path
graph = json.loads(Path('.dart_tool/package_graph.json').read_text())
packages = {p['name']: p for p in graph['packages']}
pending = graph['roots'].copy()
runtime = set()
while pending:
    name = pending.pop()
    if name not in runtime:
        runtime.add(name)
        pending.extend(packages[name]['dependencies'])
print(len(runtime), len(packages))
PY
```

`Video.wakelock` still defaults to true. The [Dart owner count](../../external/media_kit/media_kit_video/lib/src/utils/wakelock.dart)
sends a boolean through the existing video channel when the first playing
view acquires the display and when the last one releases it. Background
audio can continue while the display request is off. A failed acquisition
can retry on a subsequent play event or return to the foreground. A late
failure from an earlier request cannot invalidate its replacement.

| Reproduced during integration | Regression check |
| --- | --- |
| Disposing the player while keeping its widget mounted left the channel log at `[true]`. | [Texture tests](../../external/media_kit/media_kit_video/test/texture_test.dart) now observe `[true, false]` before widget removal. Two simultaneous players also send just one acquire and one release. |
| An immediate Android reattachment lost its view when Flutter installed the new activity content. | [ScreenWakeTest](../../external/media_kit/media_kit_video/test/android/ScreenWakeTest.java) simulates this order. A cancellable post restores the request after installation. Detach cancels a pending post. |

All 15 video package tests passed on Flutter 3.38.9 and 3.50.4, including
the decoder and output tests. Both analyzers reported no issues. The JVM
harness passed 11 screen checks and 11 output checks. The production Java
sources also compiled against Android API 36 and both Flutter embedding JARs.
Actual OS sleep behavior and battery consumption remain unmeasured.

| Platform | Ownership boundary and verification |
| --- | --- |
| Android | Each engine adds a zero-sized view with [keepScreenOn](https://developer.android.com/develop/background-work/background-tasks/awake/screen-on) to the current activity. Removing that view leaves the host’s flags intact. JVM stand-ins cover rotation, two engines and repeated registration. |
| iOS | Engines share the [application idle timer](https://developer.apple.com/documentation/uikit/uiapplication/isidletimerdisabled) and preserve a pre-existing host request. UIKit exposes one boolean, so an unrelated writer during playback cannot be identified. |
| macOS | Each engine owns a [display activity](https://developer.apple.com/documentation/foundation/processinfo/activityoptions/idledisplaysleepdisabled) token and ends it on release or destruction. |
| Linux | The [GTK inhibition cookie](https://docs.gtk.org/gtk3/method.Application.inhibit.html) belongs to its application. An unavailable or refusing session can leave the display free to sleep while playback continues. |
| Windows | A separate handle owns the [system and display requests](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-powersetrequest). If the second request fails the first is rolled back. |

The Swift plugins passed type checks against the iOS and macOS 26.2 SDKs
and Flutter 3.38.9 headers with a stand-in video manager. Host tests exercised
both Swift helpers and the two desktop C++ helpers with simulated OS APIs.
These checks do not establish end-to-end playback on Apple, Linux or Windows.
