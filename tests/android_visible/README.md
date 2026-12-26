# Android frame and gesture lab

This suite uses a **headless, dedicated Android emulator**, a local release APK, an Android build of SeekServe and generated videos. It can run with network access disabled once the tools and dependencies are installed. There is no public torrent, tracker or external media server. The host needs Python 3.11+, FFmpeg and ffprobe. The emulator needs a working hardware-accelerated GLES backend and Android 15 `screenrecord` with Winscope v2 timestamps.

| Script | Question | Saved evidence |
|---|---|---|
| [capture.py](capture.py) | When is an identifiable video frame composed? | Recording, marker times, decoded counter, per-request rows and presentation timestamps |
| [compare.py](compare.py) | Does one engine or APK improve over another? | File digests, balanced pairs, failures, paired medians and p95 |
| [ui_frames.py](ui_frames.py) | Can the actual Flutter controls meet the 60 Hz refresh budget? | Phase markers, per-frame Flutter timings, SurfaceFlinger refreshes and a strict pass/fail report |
| [cycles.py](cycles.py) | What remains seven seconds after each disposal? | Thirty checkpoints in a single process, file descriptor categories, threads and memory |

The [results](../../docs/benchmarks/android-visible.md) explain what can be inferred from these measurements. The [resource protocol](../android_player/measurement.md) covers memory and descriptor accounting.

## Build the isolated lab

Run in Bash from the repository root. Start in an empty output directory. Set `ANDROID_HOME` and add `platform-tools`, `emulator` and the SDK command-line tools to `PATH`. Build inputs can be placed on an external SSD. Use an SDK whose Java and Gradle versions meet the [consumer requirements](../../docs/benchmarks/consumers.md).

```bash
set -euo pipefail
out="$PWD/build/visible"
mkdir -p "$out/tmp"
export TMPDIR="$out/tmp/"
export PYTHONDONTWRITEBYTECODE=1
export GRADLE_USER_HOME="$out/gradle"
export ANDROID_AVD_HOME="$out/avd"
export ANDROID_EMULATOR_HOME="$out/emulator-home"
mkdir -p "$ANDROID_AVD_HOME" "$ANDROID_EMULATOR_HOME"

./scripts/build-android.sh
source scripts/android-toolchain.sh
native="$PWD/build/android-arm64-v8a"
cmake --build "$native" --target seekserve-chart -j 2
./tests/android_player/build.sh
apk="$PWD/build/android-player/fork/build/app/outputs/flutter-apk/app-release.apk"
sdk="$native/stripped/libseekserve.so"
test -s "$apk" && test -s "$sdk"
python3 tests/android_visible/fixture.py "$out/fixtures"
(cd tests/android_visible && python3 -m unittest -v)
```

`seekserve-chart` is excluded from normal builds. It links the shared SDK, creates only loopback peers and serves the chart files. The engine is loaded into this separate process for controlled A/B swaps. The release APK contains the Flutter player, mpv and its helper. Its signing key is for local testing only.

## Start a private headless emulator

These commands target an Apple Silicon Mac. The emulator must have its own free even-numbered port and a fresh AVD. Do not select a personal phone. Only the test application's surface should be visible inside this emulator during recordings.

```bash
image='system-images;android-35;google_apis;arm64-v8a'
sdkmanager "$image" platform-tools emulator
echo no | avdmanager create avd --name seekserve_lab --package "$image"
export ANDROID_SERIAL=emulator-5582
emulator -avd seekserve_lab -port 5582 -no-window -no-snapshot \
  -no-boot-anim -no-audio -gpu host -memory 2304 -cores 4 \
  -camera-back none -camera-front none >"$out/emulator.log" 2>&1 &
device() { adb -s "$ANDROID_SERIAL" "$@"; }
device wait-for-device
until [ "$(device shell getprop sys.boot_completed | tr -d '\r')" = 1 ]; do sleep 1; done
test "$(device shell getprop ro.kernel.qemu | tr -d '\r')" = 1
device shell wm size 720x1280
device shell wm density 320
device shell input keyevent KEYCODE_WAKEUP
device shell wm dismiss-keyguard
device install -r "$apk"
remote="$(device shell mktemp -d /data/local/tmp/ss-chart-XXXXXXXX | tr -d '\r')"
[[ "$remote" =~ ^/data/local/tmp/ss-chart-[A-Za-z0-9]+$ ]]
device push "$native/seekserve-chart" "$remote/serve"
device push "$sdk" "$remote/libseekserve.so"
device shell chmod 755 "$remote/serve"
device push "$out/fixtures/." "$remote/"
```

## Capture composition, playback and seeking

The default fixture is a 40-second, 24 fps H.264 chart. The identical video elementary stream is remuxed into fast-start MP4, tail-index MP4 and MKV. Two inverse bit patterns encode the frame number. The separate interactive MKV lasts 180 seconds and has two labeled silent audio tracks.

```bash
cd tests/android_visible
python3 capture.py "$remote" "$out/warm" --diagnostics
python3 capture.py "$remote" "$out/resume" --start 8625 --seeks ''
python3 capture.py "$remote" "$out/cold" --cold --delay 10000 --seeks ''
python3 capture.py "$remote" "$out/prepared" --prepared --delay 6000 --seeks ''
```

- **Warm** uses a complete verified local file. The start marker is issued before opening the player. Scheduled seeks land at 31.375, 8.625, 35.125 and 17.625 seconds. The target frames are 753, 207, 843 and 423.
- **Cold** starts with an empty download folder. The lab records an in-app tap marker, adds a torrent using local metadata and a single known loopback seed, selects its file, obtains the real stream URL and then calls the player. The default downlink is 1,048,576 bytes/s. `--cap` is in bytes per second.
- **Prepared** waits for edge fetching to finish before the tap. Preparation, idle time, selection and playback are separate measurements. `tap_to_visible_ms` includes the loopback handoff from Flutter. The tap is synthetic and begins in a ready app. Neither case includes app installation, app launch, peer discovery or physical touch latency.
- **Validation** requires two matching inverse barcodes. The first accepted frame must be in the requested interval and no more than five frames after the target. An exact match is reported separately. A black screen, spinner, stale frame, missing marker, late recording or incompatible clock is a failure. No player-ready callback substitutes for visible pixels.

The [AOSP screen recorder](https://android.googlesource.com/platform/frameworks/av/+/refs/heads/main/cmds/screenrecord/screenrecord.cpp) writes elapsed timestamps. The decoder aligns the metadata with the actual recording and only accepts a trailing unmatched timestamp after checking all preceding presentation times. For each decoded sample, [visible.py](visible.py) also checks the [SurfaceFlinger frame history](https://android.googlesource.com/platform/frameworks/native/+/refs/heads/main/services/surfaceflinger/FrameTracker.cpp). It reports a presentation time only when one ready frame matches the clock-adjusted sample within one refresh. This is corroboration. The virtual recording and primary surface share no frame identifier, and neither measures light from a physical display.

## Compare one variable at a time

Build the baseline shared object in a separate clean checkout with the same toolchain. Supply its absolute path through `BASELINE_SO`. Reuse the same APK to isolate the SDK. To compare APKs, hold the SDK constant. Keep the emulator idle and record any concurrent host work.

```bash
python3 compare.py "$remote" "$out/paired" \
  --control "$BASELINE_SO" "$apk" --candidate "$sdk" "$apk" \
  --rounds 4 --cold --delay 10000 --seeks ''
```

The execution order alternates by round and container. The report lists each attempt and each missing arm. Only complete pairs enter the comparison. A failure is never replaced with a timeout or a zero. The p95 is the nearest rank, which is the maximum in small samples. Replay each scenario into a new output directory. Use `--prepared` for a comparison with edge fetching or omit both modes for local seeking.

## Separate player cache hits from SDK reads

Run this diagnostic separately from latency measurements. It uses the same charts and the SDK's existing status fields. The chart process takes one snapshot after initial buffering and one after a sequence of five seeks. The test rejects a late first sample, missing seek markers or counters that reset. Each snapshot contains only the boot clock and four counters. The ordinary timing runs never request these snapshots.

```bash
device install -r "$apk"
device push "$sdk" "$remote/libseekserve.so"
python3 -B warm_reads.py "$remote" "$out/read-deltas.jsonl"
```

Each line gives the counts before and after the seeks, their difference and the markers bracketing the trial. A difference of zero means the SDK did no new work on those counters during the observed interval. Larger movies or jumps outside the player's buffered data can still cause new HTTP and storage reads.

## Check UI smoothness and lifetime

```bash
device install -r "$apk"
device push "$sdk" "$remote/libseekserve.so"
python3 cycles.py "$remote" "$out/memory" --cycles 30
python3 ui_frames.py "$remote" "$out/ui"
python3 ui_frames.py replay "$out/ui"
```

The UI test runs **without screen recording**. Flutter reports UI and raster time independently because they run in a pipeline. The drag and fine-seek phases require continuous presentation, at least 59.5 Hz, no missed refresh intervals and no over-budget UI or raster samples. Menu phases can be stationary. A failed gate returns a nonzero exit status and writes the report for inspection. Memory tests run separately without forcing GC.

## Check the displayed subtitle size

Use a fresh chart folder for this separate test. Run from `tests/android_visible` with the same release APK and Bash variables. The script refuses to overwrite an existing movie.

```bash
caption_dir="$(device shell mktemp -d /data/local/tmp/ss-chart-XXXXXXXX | tr -d '\r')"
[[ "$caption_dir" =~ ^/data/local/tmp/ss-chart-[A-Za-z0-9]+$ ]]
device push "$native/seekserve-chart" "$caption_dir/serve"
device push "$sdk" "$caption_dir/libseekserve.so"
device shell chmod 755 "$caption_dir/serve"
python3 -B captions.py "$caption_dir" "$out/captions"
```

The chart has a uniform dark background and a single embedded English SubRip track. The release driver opens the track list, selects the cue, taps the increase button six times and finally resets it. It checks the selected language and rejects a seek or visible controls before each capture. [captions.py](captions.py) measures the white pixels in the actual Android image with the menu closed. Both width and height must grow by 20–40% for a 30% setting increase. Reset must restore both original dimensions within one pixel. This check is separate from frame timing. The interval used to take a screenshot is never reported as playback latency.

## Finish

On the disposable emulator only, shut it down when all checks are complete. Keep the host reports for comparison.

```bash
device emu kill
```
