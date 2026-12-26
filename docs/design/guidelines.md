# Last Light player guidelines

Design for the moment a viewer wants to replay one line. The picture stays in place. The thumb finds one control. The player shows where the action will land and gets out of the way.

Use these rules for changes to [SsVideoPlayer](../../flutter_seekserve_ui/lib/src/player/ss_video_player.dart) in both apps. The source links identify the implementation. The review criteria below also cover cases that still need manual verification. The [browser prototype](README.md#what-remains-experimental) explores additional ideas. Its artwork and controls have no runtime role.

[Portrait](../player/portrait.png) · [Landscape](../player/landscape.png) · [Fine seeking](../player/fine-seek.png) · [Tracks](../player/tracks.png) · [Subtitle size](../player/subtitle-size.png) · [Buffering](../player/buffering.png) · [Custom accent](../player/custom.png)

## Start with the picture

Keep one mounted video surface across orientation, fullscreen and progress updates. Fit the full frame. An editorial crop of the [sample still](scene.md) belongs only in design captures. Let the host supply the title, back action, optional actions and fullscreen policy. Both [the plugin demo](../../flutter_seekserve/example/lib/screens/player_screen.dart) and [the standalone app](../../flutter_seekserve_app/lib/screens/player_screen.dart) use the same transport.

- **Top edge** · Place Back, the single-line title and any essential host action inside the safe area. Omit an empty header. Truncate the title before shrinking an action.
- **Thumb reach** · One bright play or pause button sits between two ten-second skips. Keep the group low in portrait and closer to the center in landscape. A wait or pause state must leave one clear transport action.
- **Bottom edge** · Give the timeline the full usable width. Put elapsed time and duration below it, with tracks and fullscreen at the other end. When space runs out, keep the controls reachable and let optional transfer details scroll.
- **One sheet** · Anchor track selection above the bottom inset. Keep Done reachable. Scroll lists inside the sheet. Use columns when the content has room. A size adjustment replaces the sheet body and returns to the same selection. Hide the underlying transport so a second rail never competes with the size control.

Use [the overlay layout](../../flutter_seekserve_ui/lib/src/player/ss_player_overlay.dart) for breakpoints and insets and [TrackPanel](../../flutter_seekserve_ui/lib/src/player/ss_track_panel.dart) for sheet geometry. Derive layout from available space, including cutouts and system bars. Never subtract the same inset in both host and player.

## Resolve color and type in code

The Flutter components own the tokens. Refer to their roles in mockups and reviews. Change a value in its owner and refresh the affected captures. Keep prototype CSS, screenshot pixels and theme examples out of runtime color resolution.

| Role | Source of truth | How to use it |
| --- | --- | --- |
| Player accent | [playerAccent](../../flutter_seekserve_ui/lib/src/player/ss_player_accent.dart) and [SsTheme](../../flutter_seekserve_ui/lib/src/theme/ss_theme.dart) | The two untouched presets use amber. A custom theme supplies its primary, including an explicit match to a preset primary. Scope a brand color to the player. Update an already open sheet too. |
| Picture controls | [Transport, shades and seek preview](../../flutter_seekserve_ui/lib/src/player/ss_player_controls.dart) | Ivory on a dark scrim carries labels. The inverse pair marks Play. Use the existing edge gradients and compact dark preview to preserve the center of the image. |
| Selection | [TrackPanel](../../flutter_seekserve_ui/lib/src/player/ss_track_panel.dart) | Combine the accent tint with a checkmark and selected semantics. Put secondary information below the main label. Explain unavailable tracks in text. |
| Progress | [MediaRail](../../flutter_seekserve_ui/lib/src/atoms/ss_slider_skin.dart), [volume](../../flutter_seekserve_ui/lib/src/player/ss_player_volume.dart) and [wait indicator](../../flutter_seekserve_ui/lib/src/player/ss_buffering_overlay.dart) | The narrow time marker communicates position. Round controls communicate levels. Keep their gestures, units and callbacks independent. |
| Dialogue | [Shared subtitle text](../../flutter_seekserve_ui/lib/src/player/ss_subtitle_text.dart) | Apply a single type treatment to embedded text, external text, host lines and the size sample. Keep the app accent out of dialogue. |

Use the host’s normal sans serif and script fallbacks. Reuse the existing icon font. The [scene test](../../flutter_seekserve_ui/test/player_scene_test.dart) loads Roboto and Material Icons for repeatable host captures. Those test files are unnecessary in the app bundle.

Keep the title subordinate to the film. Use tabular figures for times and percentages to avoid horizontal jumps. In the seek preview the destination is largest, followed by the signed change and a short hint. Preserve emphasis, punctuation, diacritics and explicit line breaks in subtitles. Check actual text wrapping with two speakers and a long translation. Never shrink a preview to make a size choice look as though it fits.

**Check the host accent before approval.** Over a white frame, the nominal contrast of Done against the dark sheet is about 10.04 to 1 with the default amber. A custom theme explicitly reusing [the light preset’s primary](../../flutter_seekserve_ui/lib/src/theme/ss_theme_data.dart) gives about 2.32 to 1. Both can pass a test that checks only the requested color. These estimates use sRGB alpha compositing followed by the [relative luminance calculation](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html). Inspect the rendered state on light and dark scenes too.

## Touch and motion

| Input | Required response |
| --- | --- |
| Tap the picture | Toggle controls immediately, including while paused. Hide idle controls after four seconds. Suspend the timer during a drag or while the sheet is open. |
| Double-tap an outer third | Replay or advance ten seconds. Restore the original control visibility. Keep visible skip buttons for people who prefer them. |
| Pick up the playhead | Anchor a touch within 12 dp of the marker. A tap farther away selects that point. Dragging previews locally and sends no intermediate seeks. |
| Slide up while dragging | At 44 dp, use 8 dp per second when that is finer. Crossing either way keeps the current target. The ruler, destination and signed delta replace transport during the gesture. |
| Release or cancel | Commit one changed target. Send zero seeks after cancellation, rotation or returning to the original time. Preserve explicit pause during recovery. |
| Adjust volume or text | Update that control alone. Retain the selected tracks. Keep playback requests and network activity independent of size and volume. |

Follow [the overlay timers](../../flutter_seekserve_ui/lib/src/player/ss_player_overlay.dart) for visibility and sheet fades. Give press feedback inside the touch target. Avoid delays before responding to a tap, bouncing values, moving hit regions and continuous animation on a stationary menu. Check the [reduced-motion setting](https://api.flutter.dev/flutter/widgets/MediaQueryData/disableAnimations.html). Keep the destination, selection and waiting state understandable without motion.

During buffering, keep the active transport reachable. A single status indication is enough. An explicit [host wait](../../flutter_seekserve_ui/lib/src/player/ss_hold_overlay.dart) owns its message and recovery actions. A stopped wait has no moving progress. On opening failure keep Back and Retry available. Exclude credentials, local paths and raw stream URLs from messages and screenshots.

## Accessibility and subtitle review

- Keep interactive targets at least [48 × 48 dp](https://developer.android.com/guide/topics/ui/accessibility/apps). Separate adjacent targets. Check actual hit regions and semantic bounds, including the edges of rails.
- Give every action a localized accessible name and its correct role. Announce state through words or shape as well as color. Use adjustable semantics with current and neighboring values. Keep the timeline’s one-second screen-reader step separate from the ten-second skip.
- Make the sheet reachable with one hand and without a drag. Check focus order, Back, Done and return to the opener. Hidden controls must stop receiving input. Test English and Italian labels, large text, mirrored layouts and a screen reader.
- Aim for [at least 4.5 to 1](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html) for normal text and [3 to 1](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html) for essential control shapes against adjacent colors. Check the composited result over white, black and a bright horizon. Test the title, time, selection, marker, small labels and actual subtitle background. A color match alone cannot establish readability. Have the host supply a legible accent when a brand color fails.
- Follow the [subtitle decision](subtitles.md) for sizing. Test minimum, default and maximum with the [system text scaler](https://api.flutter.dev/flutter/painting/TextScaler-class.html) at normal and large settings. Keep the sample’s type size synchronized with the active cue. Switching tracks or going fullscreen must preserve the choice. With captions off, adjusting size must leave them off.

## Protect the 60 Hz interaction budget

At 60 Hz a display interval is about **16.67 ms**. Keep the UI and raster stages individually inside that interval during a continuous drag. Isolate changing text, progress and paint from the video surface, toolbar and static labels. Avoid polling the entire overlay, rebuilding on identical values or allocating another player for a visual change. An empty cue should produce no text layout.

Use [Flutter’s performance view](https://docs.flutter.dev/tools/devtools/performance) for diagnosis in profile mode. For comparisons follow the [release gesture protocol](../benchmarks/android-visible.md#ui-at-60-hz). Report the scene, SDK, display rate, run count, UI and raster percentiles, missed presentations and command counts. Retain failed runs. A stationary panel can stop drawing. Video cadence, UI refresh rate and release-to-visible-frame latency are separate measurements.

[Widget and paint tests](../benchmarks/player.md) count commands, builds and paints for controlled input. Pumping 60 test frames does not establish 60 fps. A new animated interaction needs its own timing evidence before making a performance claim.

## Review a change

1. Reproduce the problem with a named test. Keep its failure, then run the same case after the change. Check [gesture coverage](../../flutter_seekserve_ui/test/player_overlay_test.dart), [paint isolation](../../flutter_seekserve_ui/test/player_paint_test.dart), [caption rendering](../../flutter_seekserve_ui/test/player_view_test.dart) and the [scene test](../../flutter_seekserve_ui/test/player_scene_test.dart).
2. Compare the same film frame and playback time in both themes and a custom accent. Review portrait at 320 × 568 and 390 × 844, landscape at 844 × 390 and the compact 568 × 280 case. Include safe insets, 200% interface text, a long title, a pending track and two-line dialogue. Inspect edge clipping at full resolution, then check hierarchy at phone size.
3. Exercise hidden and visible controls, normal and fine seeking, tracks, size, waiting, errors and retry. Record anything covered only by a mock or by inspection. Keep screenshots from the production overlay visibly distinct from concept art.

Run the suite from the repository root after resolving the package dependencies. The optional capture step writes to a review folder under `build`. Compare its output before replacing any checked-in image.

```sh
cd flutter_seekserve_ui
flutter test --no-pub -j 1 -r expanded
flutter analyze --no-pub
review="$(cd .. && pwd)/build/player-design-review"
mkdir -p "$review/design" "$review/player"
cp ../docs/design/scene.webp "$review/design/"
flutter test --no-pub -j 1 --dart-define="PLAYER_DOCS=$review" test/player_scene_test.dart
```

Record whether an image came from the controlled scene, the browser prototype or visible playback. The scene uses a still and simulated player events. It cannot establish decoder behavior, network recovery time or physical display latency.
