# Last Light

**Design research and interactive prototype for the SeekServe player** · December 26, 2026

![Beyond the Tide on the resume screen, in landscape and during fine seeking and buffering](board.jpg)

[Design guidelines](guidelines.md) · [Subtitle research](subtitles.md) · [Open the interactive prototype](index.html) · [Test results](checks.md) · [Flutter measurements](../benchmarks/player.md)

A thumb lands five pixels to the right of the playhead. On a two-hour film, that tiny miss can skip an entire scene. Last Light keeps the first touch anchored to the current time, then lets the viewer choose how fast to move.

The board above and three portraits below show the browser prototype. It uses a [still from a fictional film](scene.md), a simulated clock and a simulated connection. Open `index.html` from a local copy of this folder to try all seven states. For the implemented controls, see the [Flutter screenshots](../player/landscape.png) and [widget measurements](../benchmarks/player.md).

## Try it with one hand

<table>
  <tr>
    <td width="33%" align="center"><a href="resume.jpg"><img src="resume.jpg" width="246" alt="Portrait cover with a play button and ten-second skips"></a></td>
    <td width="33%" align="center"><a href="fine-seek.jpg"><img src="fine-seek.jpg" width="246" alt="Time ruler showing a move from 42:16 to 42:24"></a></td>
    <td width="33%" align="center"><a href="tracks.jpg"><img src="tracks.jpg" width="246" alt="Track picker with English audio and captions selected"></a></td>
  </tr>
  <tr>
    <td valign="top"><strong>Resume</strong><br>Tap Play to see the full frame. Tap the picture to hide every control, even while paused.</td>
    <td valign="top"><strong>Find a line</strong><br>Drag along the bar. Slide up to fine-tune by the second. Release to seek, or tap the elapsed time to enter a timestamp.</td>
    <td valign="top"><strong>Follow the dialogue</strong><br>Open Languages, choose a subtitle track and tap Done. A checkmark identifies the selected track.</td>
  </tr>
</table>

To try a stalled stream, select **Network drop**. Pause, skip ahead ten seconds, then tap **Retry**. The simulation restores the connection, keeps the new target and respects the explicit pause.

## What changed in Flutter

The [production overlay](../../flutter_seekserve_ui/lib/src/player/ss_player_overlay.dart) now has one 64 dp play button between two ten-second skips. A tap hides the controls even when paused. Double-tap either side for a ten-second jump. Slide up from the timeline without lifting your finger to reveal a ruler, the destination and the time difference. The track sheet groups audio, subtitles, volume and mute. If the opening request fails, Retry makes a new request for the selected stream.

[Portrait](../player/portrait.png) · [Landscape](../player/landscape.png) · [Fine seeking](../player/fine-seek.png) · [Track sheet](../player/tracks.png) · [Buffering](../player/buffering.png) · [Custom accent](../player/custom.png)

These screenshots come from the [Flutter scene test](../../flutter_seekserve_ui/test/player_scene_test.dart). The test draws the real controls over a cropped still with controlled media events. Playback preserves the source aspect ratio. The player ships without the still. The [theme check](../benchmarks/player.md#last-light-controls-and-theme-checks) shows how the host can supply an accent color.

The earlier seek bar and the lower wait button were 32 dp tall. In the [current Flutter controls](../../flutter_seekserve_ui/lib/src/player/ss_player_overlay.dart), the bar and primary actions have touch targets of at least 48 dp. A screen reader can increase or decrease the time by one second. The player owns the time calculations, keeping [SsSlider](../../flutter_seekserve_ui/lib/src/atoms/ss_slider.dart) usable for other values.

The [Flutter tests](../benchmarks/player.md#thumb-pickup-and-precision-seeking) use a 108-minute film paused at 42:16. Moving the timestamps below the timeline increased usable width from 222 to 342 dp on the same 390 × 844 logical pixel screen.

| Gesture | Earlier Flutter controls | Current Flutter controls |
|---|---|---|
| Pick up the playhead 5 dp to its right and release | Jump to 44:41.945 | Stay at 42:16, zero seeks |
| Start there, slide up 44 dp, then drag left 40 dp | Jump to 25:14.378 | One seek to 42:11.000 |
| Rotate during a separate drag | Jump to 1:01:43.567 | Zero seeks |
| Tap the middle of the bar away from the playhead | Direct seek | Direct seek to 54:00 |

The [widget tests](../../flutter_seekserve_ui/test/player_overlay_test.dart) also cover 568 × 280 dp screens and count how often the controls rebuild. The results above measure the target requested from the player. Measuring when that frame appears on screen requires a playback test.

### How the apps use the player

The [plugin demo](../../flutter_seekserve/example/lib/screens/player_screen.dart) and [standalone app](../../flutter_seekserve_app/lib/screens/player_screen.dart) both mount [SsVideoPlayer](../../flutter_seekserve_ui/lib/src/player/ss_video_player.dart) across the entire route. The host supplies the title, back action and fullscreen policy. The player supplies playback, seeking and tracks. In fullscreen, Back restores the system bars and rotation first. The next Back closes the route.

Both hosts show transfer statistics with the controls in windowed playback. Fullscreen hides these statistics. The video stays mounted when the orientation changes or a transfer report arrives. Both hosts suppress the stream URL in player errors. The demo waits for the viewer to select a video, even when a smaller preview appears first in the file list.

The [standalone route tests](../../flutter_seekserve_app/test/player_screen_test.dart) compare the earlier host with the current one in Flutter 3.38.9 on macOS. A controlled HTTP client holds the opening request. Each simulated poll delivers a fresh status object with the same displayed values.

| Check | Earlier host | Current host |
|---|---:|---:|
| Height available to the player inside an 800 × 600 dp route | 552 dp | 600 dp |
| New player widgets after 10 unchanged reports | 10 | 0 |

When the peer count changes, the current host updates the statistics while retaining the same Flutter state and the original HTTP request. This measures widget updates and available space. Neither count measures decoding or network latency.

The [demo route tests](../../flutter_seekserve/example/test/player_screen_test.dart) reproduced two file-selection errors with a fake engine. The earlier demo started a small preview without a tap. Opening the file list before metadata arrived could also leave the list empty. Now the test sees zero requests before selection, one request for the chosen feature and one file-list read when metadata arrives. A separate socket failure test verifies that Retry requests the same address, each client closes once and the sample token stays off screen.

On Flutter 3.38.9 for macOS, all 11 checks in the plugin demo and all 7 checks in the standalone app passed. Static analysis reported no issues in either package. To repeat the checks, run the following in each app directory.

```sh
flutter pub get
flutter test --no-pub -j 1 -r expanded
flutter analyze --no-pub
```

### Why sliding up helps

For the same 6,480-second film the browser prototype leaves roughly 342 CSS pixels for the timeline. Each pixel covers about 18.95 seconds. Before the pickup fix, touching 5 px to the right moved the preview from **42:16 to 43:51**. The previous Flutter layout left only 222 dp, which explains the larger initial error of 145.945 seconds.

Both implementations now use the same rules, in CSS pixels for the prototype and dp for Flutter.

1. Within 12 units of the playhead, start at the displayed time. A tap farther away jumps directly to that point.
2. Slide up by 44 units to switch to 8 units per second. A 40-unit drag moves five seconds. Short clips keep their natural scale when it is already finer.
3. Return to the normal scale by lowering the finger. Crossing the threshold in either direction keeps the current target, even on a diagonal.
4. Release at a new time to send one seek. Return to the original millisecond, interrupt the gesture or rotate the screen to cancel.

## What remains experimental

The browser prototype includes a portrait cover, numeric time entry, a touch lock and a preset eight-second move with explicit confirmation and cancellation. The simulated connection lets you rehearse a stall. The Flutter player commits a drag on release and leaves resume artwork and network recovery decisions to the host.

The prototype keeps transfer statistics in download details. The Flutter overlay accepts an optional [torrent status bar](../../flutter_seekserve_ui/lib/src/player/ss_player_status_bar.dart). Downloaded pieces can be scattered across a torrent, so overall progress cannot tell the viewer how far the film can play without a stall.

### Visual and interaction decisions

The values below specify the browser prototype. The Flutter measurements above cover the controls implemented in the SDK.

| Design choice | What the viewer sees | Integration constraint |
|---|---|---|
| Preserve the frame | Portrait crop on the cover. The whole image stays visible during playback and pause. | Use artwork the host already has. Avoid fetching an extra frame at startup. |
| Show the destination | A 4 px track, a 6 × 20 px apricot playhead in `#FFB077` and tabular digits. | Keep the requested position in [SsPlayerTimeline](../../flutter_seekserve_ui/lib/src/player/ss_player_timeline.dart) while reopening. |
| Make playback easy to reach | An ivory `#FFFAF1` play button measuring 64–90 px, flanked by 52–56 px skips. Other player actions have at least 48 × 48 px. | Allow for system insets, give every control an accessible name and check the physical size on target devices. |
| Keep bright scenes legible | Dark gradients follow the controls at the edges. The center stays clear. | Static colors and gradients avoid a live blur over the video surface. |
| Prevent stray touches | Visible skips, a double-tap shortcut and a separate unlock confirmation. | Cancel an active drag when the pointer is interrupted or the screen rotates. |
| Keep control while waiting | A ring around Pause, a short message and the last frame. An explicit pause stops the ring. | Preserve host-controlled waits. Offer Retry only when the host can act on it. |
| Change tracks in one place | One sheet for audio and subtitles, checkmarks and a disabled track with an explanation. | Preserve external tracks, pending files and the host’s selection. Keep volume available when a film has a single track. |

## Patterns from five players

This review compares documented interactions as of December 26, 2026. The last column describes a design decision for SeekServe. The review did not benchmark competing players.

| Product | Documented behavior | Decision |
|---|---|---|
| YouTube · Commercial | Android supports [lifting the scrubber to navigate thumbnails and cancel](https://support.google.com/youtube/answer/12825599?hl=en&co=GENIE.Platform%3DAndroid) and [ten-second jumps](https://support.google.com/youtube/answer/7509567?hl=en&co=GENIE.Platform%3DAndroid). | Keep the upward slide gesture. A local ruler avoids decoding thumbnail previews while the finger moves. |
| Netflix · Commercial | The mobile [screen lock asks for confirmation](https://help.netflix.com/en/node/115018). A single action opens [audio and subtitles](https://help.netflix.com/en/node/372). | Use a deliberate two-step unlock and a track sheet close to the thumb. |
| Infuse · Commercial | On iPhone and iPad, [repeated taps add up](https://support.firecore.com/hc/en-us/articles/215090987-Playback-Controls). A two-finger tap toggles playback. | Count from the last requested point. Keep every action reachable with one finger. |
| VLC for Android · Open source | The [player guide](https://docs.videolan.me/vlc-android-user/video/video_player.html) describes horizontal seeking, vertical volume and brightness gestures, locking and jumping to an exact time. | Offer numeric time entry. Leave the screen edges free for system gestures. |
| Just (Video) Player · Open source | The [Android project](https://github.com/moneytoo/Player) supports horizontal swiping and double-tapping to seek. | Keep the shortcut. Restrict dragging to the visible timeline to prevent an accidental stream request. |

## What viewers reported

The public feedback below is a self-selected sample across different platforms and versions. Reports can describe bugs that have since been fixed. They suggest cases to test and cannot establish how common a problem is.

| Evidence | What people reported | How it affects the design |
|---|---|---|
| Conflicting preferences | In a [YouTube discussion](https://www.reddit.com/r/youtube/comments/ugt8oz/), some people value the double-tap shortcut and others want different visible controls. A [Next Player report](https://github.com/anilbeesetti/nextplayer/issues/1552) describes the gesture failing on selected videos. | Provide buttons as well as double-tap. Test both sides with the controls hidden. |
| Repeated theme | In [2020](https://www.reddit.com/r/youtube/comments/jeom00/) and [2024](https://www.reddit.com/r/youtube/comments/1ci6o6w/), viewers missed direct timeline taps. The earlier thread also discusses accidental touches. | Keep direct taps on the visible timeline. Anchor the first touch near the playhead. |
| Repeated theme | Two requests describe an intrusive fine-seek hint, [one in 2024](https://www.reddit.com/r/youtube/comments/1g56npw/) and [one in 2025](https://www.reddit.com/r/youtube/comments/1m1qfd4/). | Show the hint only during a drag. Replace it with the ruler when the finger slides up and dismiss it on release. |
| Conflicting preferences | A [Netflix viewer](https://www.reddit.com/r/netflix/comments/1dffcst/) wants to inspect the paused frame. A [December 13, 2026 Just Player review](https://play.google.com/store/apps/details?hl=en&id=com.brouken.player) praises the lightweight app and requests tap-anywhere pause. | Reserve a single tap for revealing or hiding controls. Test this choice with viewers who prefer direct pause. |
| Individual experience | A parent [describes a child accidentally speeding up playback](https://www.reddit.com/r/netflix/comments/1jvra9h/) while holding the phone. | Include a lock and confirmation. Leave press-and-hold unassigned. |
| Independent reports | A [Jellyfin Android issue](https://github.com/jellyfin/jellyfin-android/issues/1897) describes repeated jumps returning to the start. A [November 12, 2026 Just Player review](https://play.google.com/store/apps/details?hl=en&id=com.brouken.player) describes lag after double-tapping an HDR film. Store reviews can vary by location and date. | Exercise repeated jumps, one seek per drag and connection loss during a jump. Count commands in the prototype and measure visible frames in the SDK. |

## What to validate with viewers

- Ask viewers to find 42:21 from 42:16, replay a line and inspect a paused frame. Alternate the existing and proposed layouts and test each hand. Record time to first success, errors and accidental touches.
- Repeat track selection, locking and focus recovery with TalkBack and VoiceOver. Include small screens, larger text, two-line captions and long titles.
- With real playback, count stream requests and confirm the first frame after each seek. Measure release-to-frame time on both a local stream and a controlled unstable connection.
- Preserve the host’s [existing player behavior](../../flutter_seekserve_ui/lib/src/player/ss_video_player.dart) for resume, reopening, track selection, waiting and localization. The prototype adds no plugin API.
