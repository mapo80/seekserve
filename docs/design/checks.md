# Mobile prototype checks

December 26, 2026 · [Design and research](README.md) · [Flutter measurements](../benchmarks/player.md)

**25 checks passed in Chromium and 25 in WebKit.** The same suite passed against the self-contained HTML file. The cover, paused frame and fine-seek screenshots matched the source build byte for byte in both engines.

These tests exercise local controls on macOS using a still image and a simulated clock. A seek count records a requested position. Decoder latency, network traffic, actual frame presentation and power consumption require separate measurements.

## Run the checks

Open [index.html](index.html) from a local checkout to try the player. To run [test-player.cjs](test-player.cjs), install the browser tools in the ignored `.check` folder. This step requires the packages and browsers in a local cache or a network connection. The browsers run headless and load the prototype offline. The Flutter build has no dependency on these tools.

```sh
cd docs/design
npm install --prefix .check --ignore-scripts --no-save --no-package-lock playwright@1.66.0 axe-core@4.14.1
./.check/node_modules/.bin/playwright install chromium webkit
NODE_PATH="$PWD/.check/node_modules" node test-player.cjs
```

For a clean capture, open `index.html?preview=1&state=paused`. The other states are `cover`, `playing`, `precision`, `buffering`, `tracks` and `locked`. The [design board](board.jpg) shows portrait, landscape and close-ups of fine seeking and buffering.

The self-contained version can be tested by copying it into a separate directory as `index.html`, placing the same test file alongside it and using the same `NODE_PATH`. The player waits for the document to load when its script runs inline. This keeps the ten-second test fixture and the default film on the same initialization path.

## What failed during development

These observations came from earlier iterations of the prototype. The test names match the final run below. The English build was tested again after translating the original Italian interface.

| Check | Reproduced behavior | Verified outcome |
|---|---|---|
| Lock prevents accidental seeks | A press effect moved the unlock button away from the pointer. The tap landed on the background. | The target stays put. Unlock requires two distinct actions. |
| No serious or critical axe violations | The accessible names for elapsed time and duration omitted the visible labels. | Both names begin with the displayed time and include the action. |
| Precision anchors to the thumb | Picking up the playhead 5 px to the right showed 2,631 seconds instead of 2,536. | Pickup stays at 2,536 seconds. Dragging 40 px left at fine scale reaches 2,531. |
| Crossing either way anchors the next scale | A diagonal return from fine to normal moved the target to 2,532 seconds. | The transition preserves 2,531 seconds. The next movement uses the normal scale. |
| A ten-second clip keeps its finer natural scale | The hard-coded resume position exceeded the clip length, so the display showed 10 seconds. | The timeline supplies the initial 5 seconds. Lifting the finger keeps the finer scale. |
| Late initial size notification | The first resize notification could cancel an active drag even when the bounds stayed the same. | One seek for unchanged bounds. Zero after a real rotation. |
| Time controls enlarge to 200% | Doubling the root font size left the time display at 14 px in portrait. | It reaches 28 px at 320 × 568. The controls use a second row. |
| The paused player has no periodic clock | A repeating timer fired six times in 1,500 simulated milliseconds while paused. | Zero periodic callbacks while paused. During playback the display advances two seconds in 2,100 simulated milliseconds. |

One early WebKit drag failure did not recur in 30 isolated attempts. The late-notification test deliberately delivers the first size callback during a drag. It verifies that specific ordering. The original intermittent failure could have had a different cause.

## Reading controls over bright scenes

The white-frame test substitutes solid white for the artwork and keeps the browser’s actual gradients. It samples the background behind the title or cover label, the lock, the skip number and the duration. It then compares each sample with the foreground color. For the progress track, it reads the pixels both with the track visible and with it hidden. Assertions use unrounded ratios.

| Chromium sample at 568 × 320 | Earlier design | Final design |
|---|---:|---:|
| Title | 3.03:1 | 7.09:1 |
| Lock icon | 2.93:1 | 7.14:1 |
| Skip number | 3.72:1 | 5.47:1 |
| Duration | 5.34:1 | 9.85:1 |
| Played segment | 1.52:1 | 5.07:1 |
| Remaining segment, measured after the first gradient adjustment | 2.72:1 | 3.30:1 |

The thresholds are 4.5:1 for [ordinary text](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html) and 3:1 for [graphical indicators](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html). Six samples at five sizes per engine cover the chosen SDR palette. Other scenes and HDR displays still need visual checks.

[Android recommends 48 dp touch targets](https://support.google.com/accessibility/android/answer/7101858?hl=en). The browser tests separately check 48 CSS pixels. Numeric time entry provides an [alternative to dragging](https://www.w3.org/WAI/WCAG22/Understanding/dragging-movements). The [text resizing](https://www.w3.org/WAI/WCAG22/Understanding/resize-text.html) check enlarges the root font and exercises the time and waiting controls down to 320 × 480. Automated checks cover part of the accessibility review. Screen readers and one-handed use still need testing with viewers.

## Recorded run

The two package layouts produced the same output. Each browser runs axe on six player states.

```text
chromium 160.0.8195.19
PASS Poster switches to uncropped playback
PASS Paused frame can be inspected with all controls hidden
PASS Repeated skips are additive, bounded and do not unpause
PASS Only the final scrub causes a seek, including precision mode
PASS Abort restores the original position without a seek
PASS A tap and an exact time are alternatives to dragging
PASS A simulated stall preserves user pause and a new target
PASS Track choice changes captions and restores keyboard focus
PASS Lock prevents accidental seeks and requires confirmation
PASS Touch targets, local artwork and clipping in 5 viewport sizes
PASS Precision anchors to the thumb without a jump on lift
PASS Crossing either way anchors the next scale, as in Flutter
PASS Returning to the original millisecond cancels, one pixel away commits
PASS Reversing from the end of the rail has no dead travel
PASS A ten-second clip keeps its finer natural scale
PASS Late initial size notification does not discard an active drag
PASS A cancelled pointer or a rotation cannot commit a seek
PASS Touch double-tap works from a clean frame on either side
PASS Time dialog rejects overflow and invalid values, cancel is inert
PASS No touching controls overlap or escape the smallest screens
PASS Time controls enlarge to 200% without leaving the viewport
  Contrast 320 #lock svg 5.69, #backward svg 15.09, #remaining 13.29, .poster-title span 7.32, played 10.33, unplayed 4.62
  Contrast 390 #lock svg 5.63, #backward svg 16.29, #remaining 13.29, .poster-title span 8.60, played 10.50, unplayed 4.63
  Contrast 568 .film 7.09, #lock svg 7.14, #backward svg 5.47, #remaining 9.85, played 5.07, unplayed 3.30
  Contrast 844 .film 7.20, #lock svg 7.14, #backward svg 5.47, #remaining 9.85, played 5.04, unplayed 3.30
  Contrast 1280 .film 6.87, #lock svg 7.03, #backward svg 5.47, #remaining 9.17, played 4.99, unplayed 3.29
PASS White frame contrast at the title, lock, time, jump and timeline
PASS No serious or critical axe violations in 6 states
PASS The paused player has no periodic clock and playback advances once a second
PASS No script errors or external requests
25 checks passed
webkit 27.2
PASS Poster switches to uncropped playback
PASS Paused frame can be inspected with all controls hidden
PASS Repeated skips are additive, bounded and do not unpause
PASS Only the final scrub causes a seek, including precision mode
PASS Abort restores the original position without a seek
PASS A tap and an exact time are alternatives to dragging
PASS A simulated stall preserves user pause and a new target
PASS Track choice changes captions and restores keyboard focus
PASS Lock prevents accidental seeks and requires confirmation
PASS Touch targets, local artwork and clipping in 5 viewport sizes
PASS Precision anchors to the thumb without a jump on lift
PASS Crossing either way anchors the next scale, as in Flutter
PASS Returning to the original millisecond cancels, one pixel away commits
PASS Reversing from the end of the rail has no dead travel
PASS A ten-second clip keeps its finer natural scale
PASS Late initial size notification does not discard an active drag
PASS A cancelled pointer or a rotation cannot commit a seek
PASS Touch double-tap works from a clean frame on either side
PASS Time dialog rejects overflow and invalid values, cancel is inert
PASS No touching controls overlap or escape the smallest screens
PASS Time controls enlarge to 200% without leaving the viewport
  Contrast 320 #lock svg 5.61, #backward svg 15.09, #remaining 13.37, .poster-title span 7.30, played 10.26, unplayed 4.67
  Contrast 390 #lock svg 5.63, #backward svg 16.29, #remaining 13.37, .poster-title span 8.52, played 10.50, unplayed 4.65
  Contrast 568 .film 7.09, #lock svg 7.14, #backward svg 5.47, #remaining 9.85, played 5.07, unplayed 3.34
  Contrast 844 .film 7.20, #lock svg 7.14, #backward svg 5.47, #remaining 9.75, played 4.99, unplayed 3.28
  Contrast 1280 .film 6.98, #lock svg 7.03, #backward svg 5.47, #remaining 9.17, played 4.99, unplayed 3.28
PASS White frame contrast at the title, lock, time, jump and timeline
PASS No serious or critical axe violations in 6 states
PASS The paused player has no periodic clock and playback advances once a second
PASS No script errors or external requests
25 checks passed
```
