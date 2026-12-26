# Android playback, presentation and memory

**26 December 2026** · [Run the lab](../../tests/android_visible/README.md) · [Player implementation](player.md) · [Host and network tests](recovery.md) · [Measurement files](data/android/)

The native SDK, Flutter, mpv and Android's compositor each have their own clock. A callback can fire before the next image is visible. The release app in this test displays a silent, synthetic chart through the real `SsVideoPlayer`. The chart has a frame number and its inverse. Each new position must match both patterns before it counts.

## What was measured

| Stage | Start | End | Includes |
|---|---|---|---|
| Cold tap | In-app tap marker | First correct composed image | Add local metadata, select a file, issue the real URL, mount the player, download missing data, decode and compose |
| Prepared tap | Same marker after the prefetch reports both ends ready | First correct composed image | Select and play, with time spent before the tap reported separately |
| Player open | Immediately before mounting the widget | First correct composed image | Initialization, HTTP, decoding and composition, excluding selection |
| Seek | Release of the actual timeline, just before dispatch | First image in the requested scene | Player, any required HTTP requests, decoding and composition |
| Presentation | The same start as the corresponding row | Matching Flutter layer presentation timestamp | Reported only when exactly one eligible frame is ready and presented in the same refresh window |

- **Environment** · Apple Silicon host, headless arm64 Android 15 emulator, 720 × 1280 at 320 dpi in landscape, 60 Hz display, host GLES, Flutter release mode. Hardware decoding is disabled on this emulator. No public swarm, title service, external tracker, Internet route or Tor circuit participates.
- **Input** · A 40-second, 24 fps, 960 × 540 H.264 chart with a 48-frame GOP, remuxed into front-index MP4, MKV and tail-index MP4. The three files use the same video stream. The torrent has 512 KiB pieces. The SDK and private seeder are already running. A loopback socket triggers selection on the device. Flutter receives the URL from the engine after selection. The configured lead-in for instrumentation is excluded.
- **Clocks** · The [AOSP recorder](https://android.googlesource.com/platform/frameworks/av/+/refs/heads/master/cmds/screenrecord/screenrecord.cpp) writes Winscope v2 elapsed-time timestamps. [visible.py](../../tests/android_visible/visible.py) compares them with Android's elapsed-time markers. A separate correlation uses the Flutter surface's presentation timestamps. This observes the composed emulator image. It cannot measure touch hardware, scanout to a physical panel or the time until a human sees it.
- **Validity** · Missing markers, late recordings, damaged H.264 packets and unverified timestamp mismatches fail the test. A single trailing timestamp is accepted only when every preceding video packet independently agrees within one muxer tick. An image qualifies from the requested frame through five subsequent frames. Exact positions are counted separately. A failure stays in the attempt count. [compare.py](../../tests/android_visible/compare.py) alternates order and calculates comparisons on complete pairs only.
- **Why pixels matter** · In one unmodified upstream Android run, the controller reported `firstFrame` but the chart never appeared at the opening or any of the four seek positions. The emulator rejected an EGL context attribute with zero flags. The [EGL fix](../../external/media_kit/patches/0001-android-egl.patch) omits this unused attribute. Both arms of the native comparisons include that fix.

## Same player, different engine under load

The first controlled run used Flutter 3.50.4, one release APK in both arms, the 0.5.7 engine from `41bb711` and a 0.6.0 engine with patches through 0013. It predates the final multi-file fix. The cap was 1 MiB/s per seed connection. The host was shared and busy. Its one-minute load average ranged from 15.79 to 41.17 at launch. A cap is an upper bound and does not guarantee delivery at that rate.

| Container | Pairs | Tap to image, 0.5.7 | Tap to image, candidate | Player open to image, 0.5.7 | Player open to image, candidate |
|---|---:|---:|---:|---:|---:|
| MP4, front index | 2 | 4,416 ms | 2,525 ms | 3,590 ms | 2,503 ms |
| MKV | 2 | 6,828 ms | 1,460 ms | 6,390 ms | 1,432 ms |
| MP4, tail index | 2 | 4,599 ms | 3,600 ms | 4,546 ms | 3,370 ms |
| **Pooled median** | **6** | **5,105 ms** | **2,525 ms** | **5,071 ms** | **2,350 ms** |

All 12 starts were valid, with 12 matching presentation samples. The newer engine won five of six pairs. The pooled tap median was **50.5% lower**. The corresponding tap-to-presentation medians were 5,105.5 and 2,525.7 ms. Read the [individual samples and binary hashes](data/android/pressure.json). The pooled median is calculated across observations, so the component medians do not add up.

### Higher ceiling

The [4 MiB/s experiment](data/android/fast-link.json) kept the 512 KiB pieces and used a later release APK with 0.5.7 and the candidate through 0014. It was another stress run. The one-minute load ranged from 51.48 to 188.86. Four of six pairs were complete. One control recording started late and one had no matching frame in the observation window. All six candidate starts were visible.

Among the four complete pairs, tap medians were **2,690 → 1,172 ms**, with three candidate wins. All six candidate taps ranged from 432 to 4,229 ms. These are small, noisy samples. Neither a higher ceiling nor the engine changes alone guarantee a cold start under a second. Avoid comparing the two bandwidth tables as if only the link had changed.

## Recheck with disk write protection

The 0015 build includes the priority boundary fix and defers file-completion alerts while writes are pending. To isolate the engine, we kept the same Flutter release APK in both arms. These engine comparisons precede the text size editor. The SHA-256 values for the engine, APK, Flutter, app, JNI and mpv entries are in each linked report. The two attempts for each container use opposite execution orders.

| Experiment | Valid 0.5.7 / 6 | Valid candidate / 6 | Complete pairs | 0.5.7 tap median | Candidate tap median | Candidate wins |
|---|---:|---:|---:|---:|---:|---:|
| [Cold, 0015, 1 MiB/s](data/android/cold-final.json) | 6 | 6 | 6 | 4,842 ms | **1,732 ms** | 5 |
| [Prepared, 0015](data/android/prep-final.json) | 6 | 5 | 5 | 448 ms | **297 ms** | 3 |
| [Prepared, earlier 0014 stress trial](data/android/prep-link.json) | 3 | 5 | 3 | 144 ms | **199 ms** | 0 |

Cold tap latency fell **64.2%** in the 0015 comparison. The slowest candidate tap was 2,846 ms. All twelve observations also matched a SurfaceFlinger presentation, with paired presentation medians of 4,842 and 1,733 ms. At the start of these trials the host's one-minute load ranged from 8.22 to 14.69. A single trial had a faster control, so the median reduction is not a guarantee for each file.

Prepared starts separate the time spent fetching data before the tap. In the 0015 trial the preparation medians were 2,912 and 2,975 ms. Paired tap latency fell **33.7%**. The tap-to-presentation medians were 449 and 297 ms. One candidate recording on tail-index MP4 had no verifiable frame for a timestamp. Host load ranged from 15.40 to 27.14.

The earlier 0014 stress trial went in the opposite direction. **All three paired candidate taps were slower** even though preparation fell from 2,972 to 2,660 ms. Two late recordings and two timestamp mismatches left only three complete pairs. Host load ranged from 26.71 to 237.93. A repeat with different CPU and I/O pressure does not establish that the write fix caused the reversal.

### Final engine and subtitle editor

The final comparison uses the 0016 arm64 library and the player with the text size editor. The APK, Flutter, application, JNI and mpv hashes match between the two arms. The process opens a fresh session for each file at a 1 MiB/s ceiling. All twelve starts produced a verified picture and a matching presentation. One-minute host load ranged from 3.52 to 7.13 at launch.

| Tap to composed picture | MP4, front index | MKV | MP4, tail index | Median |
|---|---:|---:|---:|---:|
| [Cold](data/android/start-0016.json), 0.5.7 | 5,681 ms | 4,727 ms | 5,687 ms | 5,681 ms |
| Cold, 0016 | 1,151 ms | 1,527 ms | 2,261 ms | **1,527 ms** |
| [Prepared](data/android/prepared-0016.json), 0.5.7 | 219 ms | 404 ms | 236 ms | 236 ms |
| Prepared, 0016 | 143 ms | 152 ms | 227 ms | **152 ms** |

With one pair per container in each scenario, the newer SDK won all six comparisons. The cold median fell **73.1%** and the prepared median fell **35.5%**. Fetching the two ends before the tap took a median of 2,961 ms on 0.5.7 and 2,916 ms on 0016. The test deliberately waits after preparation to arm the recorder. Neither the prefetch nor that idle delay belongs to the tap measurement. These are small samples. Keep the larger trials above and the failed attempts in view when setting a target.

## Opening, seeking and preparation

A separate instrumented smoke run on the front-index chart observed these milestones. Each row is **one capture**, not a distribution.

| Setup | Work before tap | Tap to composed frame | Open to composed frame | Open to matched presentation |
|---|---:|---:|---:|---:|
| Cold, 1 MiB/s cap | No prefetch | 2,020.1 ms | 1,807.3 ms | 1,807.6 ms |
| Both edges ready | 2,859.0 ms | 130.4 ms | 127.9 ms | 128.1 ms |
| Fully local | File already present | — | 268.2 ms | 268.5 ms |

The prepared run also spent 3,417.9 ms idle after preparation and before the test tap. That idle time is excluded from both intervals. A prepared tap can still stall if the required next pieces are missing. The [Dart and service integration guide](../ADOPTION.md#5-make-playback-fast) shows how to verify readiness.

The [local chart](data/android/clock-examples.json) then reached frames **753, 207, 843 and 423** exactly, after **98.8, 61.7, 76.8 and 58.5 ms** respectively. The matching presentation intervals were 99.3, 62.0, 77.2 and 58.8 ms. Missing pieces on a distant seek require another measurement. The [network report](recovery.md) includes cache misses, throttling and outages.

### Warm seek comparisons

Each run uses complete local files, the same release player and the four scene changes above. Each paired attempt contributes four observations per engine. The observations within one playback are related. Heavy host load, recording and GPU scheduling are part of these runs. This is a more demanding measurement than decoding one frame with FFmpeg on the host.

| SDK candidate | Matched starts / attempted pairs | Control seek median | Candidate seek median | Faster candidate seeks | Exact candidate frames |
|---|---:|---:|---:|---:|---:|
| [0014 stress](data/android/warm-link.json) | 3 / 6 | 360.9 ms | 634.3 ms | 3 / 12 | 11 / 12 |
| [0015 repeat](data/android/warm-replay.json) | 4 / 6 | 63.9 ms | 79.3 ms | 5 / 16 | 16 / 16 |

**Neither comparison established a faster warm seek.** In the 0014 run, launch load ranged from 34.94 to 296.90. One composed frame followed the exact target. In the 0015 repeat the range was 18.40 to 134.21. One candidate recording missed two requested scenes and another could not be matched to the recording clock. All 32 seeks in the complete pairs had matching display timestamps. These results rule out using the single fast example as a general claim of improvement.

A separate [0015 front-index smoke test](data/android/warm-0015.json) recorded 202.3 ms from mount to picture and four exact seeks at 66.4, 85.9, 65.1 and 252.0 ms.

### Release player with reversed target order

With the subtitle editor and 0016 engine, the [release comparison](data/android/warm-release.json) reversed the four targets and added a jump to a keyframe at 12 seconds. Each engine ran six sessions with the **same release APK**. One MKV pair could not be verified. The older SDK missed a requested scene in that recording, and the other recording began late. One-minute host load ranged from 17.90 to 188.91.

| Complete pairs only | 0.5.7 | 0016 |
|---|---:|---:|
| Sessions | 5 | 5 |
| Verified scene changes | 25 | 25 |
| Exact target frames | 25 | 24 |
| Matched presentation samples | 25 | 24 |
| Median seek to composed frame | **75.5 ms** | **106.6 ms** |
| Median excluding the extra keyframe | 79.7 ms | 109.6 ms |
| Median at the added keyframe | 64.3 ms | 68.0 ms |

The newer build won seven of 25 comparisons. Several jumps in the same session took over one second. This is a regression in the observed distribution. The test does not isolate a cause and gives no evidence that weakening frame accuracy would help.

**Where are the bytes?** A [separate diagnostic](data/android/read-deltas.json) sampled SDK counters on either side of the same five seek commands per file. Before the first seek, front-index MP4 and MKV each had 2 requests and 199 disk reads. The tail-index MP4 had 4 requests and 231 disk reads. After the five jumps, those counts were unchanged for every file. Across all **15 jumps**, the four counters recorded **zero additional HTTP requests, disk reads, piece reads or read timeouts**. This demonstrates that the SDK can stay idle during a seek on these short buffered files. It does not show what was in cache during the separate recorded trials or during a jump outside the buffer. [Reproduce the read snapshots](../../tests/android_visible/README.md#separate-player-cache-hits-from-sdk-reads)

**How much can identical builds vary?** In a [control run with identical binaries](data/android/warm-aa.json), both labels used the same 0016 SDK, APK and native libraries. Each label reached all 15 target frames exactly. The medians were 83.4 and 76.7 ms. The slowest jumps took 419.4 and 94.6 ms. Five slower jumps clustered in one MKV session. Host load ranged from 42.56 to 171.56. Session-level variability makes it difficult to attribute the paired regression to the SDK alone.

**Repeating the release comparison.** A [second series](data/android/warm-repeat-0016.json) used the same hashes, targets, timing and order as the first 0016 series. Host load started at 5.18 and reached 227.97. A late recording and a frame with no timestamp match invalidated the first tail-index MP4 pair. All 25 jumps per engine in the five complete pairs reached their exact frame. The median rose from **70.9 to 74.2 ms**. The newer engine won 13 of the 25 comparisons. The slowest observed jumps took 1,126 and 749 ms. The two 0016 trials agree on the direction of the median change and disagree on its magnitude. Neither demonstrates a consistent advantage for warm jumps.

## Playback changes tested and left out

**Removing a seek during initial GPU setup.** The [resume experiment](data/android/resume.json) opened fully local media at 8.625 seconds, jumped to 31.375 seconds and then back to 17.625 seconds. All 12 runs reached the requested frames exactly, giving 36 matching images and presentations. Six used the production controller and six used a private experiment skipping the first GPU attachment seek. Opening medians were 177 and 180 ms. Subsequent seeks were 132 and 80 ms. In the [cold comparison](data/android/probe-surface.json), the experimental build lost **all four complete pairs**, 1,711 → 3,240 ms. Three of the twelve individual captures failed validation. SeekServe keeps the initial synchronization.

**Reducing demuxer probing or cache wait.** A separate [24-attempt option sweep](data/android/probe-options.json) used the direct player, one seed capped at 1 MiB/s, diagnostics enabled and the production loopback timeout. Recordings were rejected for a late start in one baseline run and decoder errors in two experiments. Only valid recordings enter each descriptive median. Different missing samples and changing host load limit the comparison.

| mpv options | Valid / attempted | Open to composed image, median |
|---|---:|---:|
| Current profile | 5 / 6 | 2,553 ms |
| `demuxer-lavf-probe-info=no` | 5 / 6 | 2,901 ms |
| `demuxer-lavf-probesize=65536` and `demuxer-lavf-analyzeduration=0.1` | 5 / 6 | 3,144 ms |
| `cache-pause-initial=no` and `cache-pause-wait=0.1` | 6 / 6 | 3,163 ms |

These runs gave no evidence for shortening the probing window or changing the initial cache policy. The production media configuration remains unchanged for those options.

## UI at 60 Hz

The [release gesture driver](../../tests/android_player/lib/ui_driver.dart) uses the real Flutter gesture handlers and a playing 180-second synthetic MKV with two silent audio tracks. It moves the timeline 180 times, releases, repeats with fine seeking and selects the other audio track. The run must commit exactly two seeks and complete one track selection. Screen recording is off. [ui_frames.py](../../tests/android_visible/ui_frames.py) gathers Flutter frame timings and actual SurfaceFlinger refreshes for this layer.

The strict check requires both [Flutter pipeline stages](https://docs.flutter.dev/perf/ui-performance) to stay within one display interval, about 16.67 ms. Both continuous gestures must present at least 59.5 Hz without a missed interval. An open stationary menu can legitimately stop drawing. Video content remains at 24 fps.

In the first nine trials on the same APK, **one passed every check**. The table shows that run, `ui-v8-08`. The [nine reports](data/android/ui-initial.json) include every failure, including severe host contention. Reporting only the fastest run would misrepresent reliability.

| Phase | Flutter frames | UI p95 / max | Raster p95 / max | Total span p95 | Presentations | Cadence |
|---|---:|---:|---:|---:|---:|---:|
| Controls | 51 | 0.97 / 1.05 ms | 2.53 / 3.07 ms | 6.00 ms | 51 | Stationary |
| Drag | 180 | 1.08 / 1.92 ms | 2.30 / 3.78 ms | 5.19 ms | 180 | 59.992 Hz |
| Fine seeking | 180 | 1.15 / 2.40 ms | 2.63 / 5.11 ms | 5.64 ms | 180 | 59.970 Hz |
| Tracks | 42 | 0.76 / 1.26 ms | 2.81 / 6.09 ms | 5.71 ms | 42 | Stationary |

There were no missed intervals during either gesture in that run. Other trials fell as low as 13.53 Hz for the normal drag and 11.88 Hz for the fine drag. One-minute host load can lag a short test. These measurements establish feasibility on the emulator, with no universal minimum frame rate.

[Three additional trials](data/android/ui-repeat.json) used the same APK bytes with the 0015 engine. In the first two, all 360 motion frames were built and rasterized within budget. Each recorded a single long presentation interval on the fine gesture and failed the strict check despite averaging about 60 Hz. The third failed both motion budgets. No failed run was converted to a pass by changing a threshold.

### Release with the subtitle editor

The [first 15 trials with the final APK](data/android/ui-release.json) produced **two complete passes**, runs 11 and 13. Host load at launch ranged from 8.97 to 200.02. The following table shows [run 11 with original event timestamps and presentation fences](data/android/ui-release-pass/). Both gestures also passed in run 13 at 59.993 Hz. Runs 5 and 6 each missed a single presentation interval and failed.

| Phase | Flutter frames | UI p95 / max | Raster p95 / max | Total span p95 | Presentations | Cadence |
|---|---:|---:|---:|---:|---:|---:|
| Controls | 50 | 0.48 / 0.66 ms | 2.13 / 2.58 ms | 4.70 ms | 50 | Stationary |
| Drag | 180 | 0.95 / 2.51 ms | 1.53 / 6.03 ms | 4.73 ms | 180 | 60.017 Hz |
| Fine seeking | 180 | 0.80 / 1.17 ms | 1.57 / 5.98 ms | 3.98 ms | 180 | 59.992 Hz |
| Tracks | 44 | 0.95 / 1.85 ms | 3.46 / 7.39 ms | 6.69 ms | 44 | Stationary |

[Three more trials](data/android/ui-repeat-release.json) started with host load between 5.29 and 5.90. The first exceeded its raster budget. In the second, Flutter's two stages stayed within budget on both gestures, but a single presentation gap during fine seeking failed the check. The third passed at 60.013 and 60.004 Hz. Overall, **3 of 18** release trials passed every phase. These results rule out a blanket 60 fps guarantee, including under relatively low host load.

Run the following offline from the repository root to recalculate the paired medians, resume accuracy, descriptor counts and gesture budget from the [first](data/android/ui-pass/) and [release](data/android/ui-release-pass/) per-frame samples. The tests also check that the failed UI trials remain in the report.

```bash
(cd tests/android_visible && python3 -B -m unittest -v test_evidence)
```

## Subtitle size on the Android display

This is a release APK using the production Flutter player, the local media fork and the engine through 0016 on the headless Android 15 emulator. A [119-second English cue](data/android/captions/english.srt) starts at 0 in a locally verified MKV. It lives long enough that the player cannot rely on another line being emitted during the test. The runner explicitly taps the current language, dismisses the sheet, increases text six times, returns to playback, then opens the editor again and resets it. Screenshots are taken with the controls hidden. The same [pixel test](../../tests/android_visible/test_captions.py) reads live captures and archived PNGs.

| Step | White glyph bounds at 1280 × 720 | Horizontal center | Pixels at luma ≥ 200 | Display capture |
|---|---:|---:|---:|---|
| Before the fix, automatically selected | 184 × 39 px | 692 px | 1,426 | [Initial line](data/android/captions/before-selection.png) |
| Before the fix, tap the same language | Empty | — | **0** | [Lost line](data/android/captions/before-fix.png) |
| Corrected, tap the same language at 100% | 184 × 39 px | 640 px | 1,426 | [Normal](data/android/captions/normal.png) |
| Increase to 130% | **240 × 51 px** | 640 px | 2,494 | [Enlarged](data/android/captions/large.png) |
| Reset to 100% | 184 × 39 px | 640 px | 1,426 | [Reset](data/android/captions/reset.png) |

**Two defects reproduced.** The Dart side reset the cue when selecting a track that mpv was already displaying. Since the native subtitle did not change, mpv had no new text to emit. The native [track check](../../external/media_kit/media_kit/lib/src/player/native/player/real.dart) now retains that cue. Asymmetric safe insets also moved the line 52 physical pixels off center. The [overlay](../../flutter_seekserve_ui/lib/src/player/ss_player_overlay.dart) balances the left and right margins.

Width increased 30.4% and height 30.8% with integer rasterization. The original and reset PNGs are byte-identical. The driver also checked that no seek fired and the same language remained selected. [Raw measurements](data/android/captions/captions.json) · [Event markers](data/android/captions/events.log) · [Reproduction](../../tests/android_visible/README.md#check-the-displayed-subtitle-size) · [Widget coverage](subtitle-size.md) · [Saving across launches](subtitle-preferences.md)

The earlier APK hash was `904a9644b716811c17757584324e82c388b4ebec0150aa9c68360ed9035ac75f`. The corrected APK was `130eb94f048c735647b29b7ee1108ccb40116770c6f3fe784e167be086da59a9`. It uses SDK `294a153188cdc50619a63c93b97f878d27df2f73ddb6c17f7033c12c40e0095b`. These hashes identify this lab run. The APK contains the test driver and uses a local signing key.

## Resource lifetime

Each of the three runs below used **30 opens, 30 seeks and 30 disposals in one process**. Measurements were taken at least seven seconds after each disposal with no forced collection. Android file descriptors include graphics synchronization objects. The [resource protocol](../../tests/android_player/measurement.md) defines each field. The CSV files contain counters only.

| Build | Descriptors, min / median / peak | Sync fences, min / peak | Other descriptors | Threads | Samples |
|---|---:|---:|---:|---:|---|
| Flutter 3.38.9, control | 156 / 500 / 1,024 | 20 / 888 | 136 | 26–28 | [CSV](data/android/embedding-before.csv) |
| Same app with immediate fence close | 151 / 151 / 151 | 15 / 15 | 136 | 26–28 | [CSV](data/android/embedding-fix.csv) |
| Updated player on official Flutter 3.50.4 | 159 / 170 / 170 | 21 / 33 | 137–138 | 26–28 | [CSV](data/android/embedding-stock.csv) |

Only the first two rows isolate the Android embedding change. The second row is a diagnostic build. **Use official Flutter for adoption.** The [Flutter release notes](https://docs.flutter.dev/release/release-notes/release-notes-3.47.0) document the upstream fix to close texture fences immediately after waiting. No patched Dart VM or custom Flutter engine is required.

On 3.50.4, descriptors reached a plateau after the initial cycles. Native heap allocation was 35,871,296 bytes after the first cycle and 36,088,992 after the last, an increase of 217,696 bytes. The last five samples had a median of 36,063,152 bytes. These counters do not cover all graphics memory. They cannot establish that every platform and workload is free of leaks. The [native and FFI tests](../SDK_REFERENCE.md#flutter-and-ffi-checks) cover additional ownership paths.
