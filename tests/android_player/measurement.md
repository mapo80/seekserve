# Android player resource measurements

The lab opens a silent synthetic video served over loopback HTTP. It exercises
`SsVideoPlayer` by invoking the real seek bar's release callback. Use separate
runs for memory and latency. Single playback runs skip the resource scan.

Build the current fork with [build.sh](build.sh). Its release APK uses
the local debug signing key. Use a dedicated headless emulator and
the [loopback chart server and cycle runner](../android_visible/README.md#check-ui-smoothness-and-lifetime)
to reproduce the reported measurements. The lower-level example below
assumes a synthetic video longer than 15 seconds at the indicated loopback
address. Use a unique run ID.

```sh
export ANDROID_SERIAL=emulator-5582
test "$(adb -s "$ANDROID_SERIAL" shell getprop ro.kernel.qemu | tr -d '\r')" = 1 || exit 1
adb -s "$ANDROID_SERIAL" shell am start -S -n org.seekserve.playerlab/.MainActivity \
  --es run resource01 --es url http://127.0.0.1:8765/seed.mp4 \
  --ei cycles 30 --es seeks 15000 --ei delay 4000 --ei interval 1000
```

Keep the app in the foreground. Capture only the lab tag, wait for
`event=DONE`, then validate the matching run. A unique run ID avoids mixing
records from different processes.

```sh
adb -s "$ANDROID_SERIAL" logcat -d -s SsPlayerLab:I '*:S' | python3 check-cycles.py resource01 >resource01.csv
```

The example timings take about six minutes. `OPEN_START` precedes mounting
or opening the player. `OPEN_DONE` reports a Flutter frame after dispatch.
`SEEK_DONE` reports command dispatch. Use a separate screen capture to
measure when the target video frame appears.

## Sampling

Each repeated cycle removes the player, waits for the Flutter frame to end,
logs `CYCLE_DISPOSE`, then waits at least seven seconds before `CYCLE_CLOSE`.
The wait accommodates delayed native release. No collection is requested.
The original counters remain in every sample.

| Fields | Interpretation |
| --- | --- |
| `javaBytes`, `nativeBytes` | ART used heap and Android's allocated native heap immediately before scanning. Neither includes all graphics memory. |
| `fds`, `threads` | Process descriptor entries and process tasks. A directory enumeration can contribute a transient descriptor. |
| `artGcBefore`, `artGcAfter` | Cumulative ART GC counts before and after the descriptor scan. A pair of −1 values means unavailable. These counters do not observe Dart GC. |
| `fdScanNs` | Nanoseconds for listing, reading link targets and counting. The scan allocates temporary strings and can affect later samples. |
| `fdSocket`, `fdPipe`, `fdEventfd`, `fdEpoll`, `fdBinder` | Sockets, pipes, event notification, epoll and binder devices. Sockets can also carry local IPC. |
| `fdFence`, `fdDmabuf`, `fdGpu`, `fdEmulator`, `fdVideo` | Recognized sync files, DMA buffers, GPU devices, emulator devices and video or codec devices. Decoder and display can share buffers and fences. |
| `fdAshmem`, `fdMemfd` | Shared memory and anonymous memory files. |
| `fdAnon`, `fdDevice`, `fdFile`, `fdOther` | Remaining anonymous inodes, device entries, absolute file paths and unrecognized link formats. |
| `fdGone`, `fdUnreadable` | Entries gone before the link read, including the enumerator itself, or unreadable for another reason. |

Only the lab's own descriptor table is examined. Each link target is
classified immediately. Only fixed labels and aggregate counts leave the
classifier. The validator rejects negative counts, incomplete scans, mixed
schemas and sums different from `fds`. Historical logs without classification
retain their original columns.

## Interpreting a rise and a drop

In the original 30-cycle run with corrected EGL, the descriptor count fell
from 1,074 to 172 between cycles 11 and 12, and from 1,183 to 262 between
cycles 28 and 29. At those transitions the Java heap dropped by 1,297,904
and 3,034,640 bytes respectively. Thread counts stayed at 25. That run
did not collect descriptor categories or ART collection counts. These
observations alone cannot identify the release mechanism or prove a leak.

For a new run, compare the same class across cycles and flag samples with
`artGcAfter > artGcBefore`. The scan itself may have triggered a collection.
A rise in `artGcBefore` relative to the preceding `artGcAfter` indicates a
collection between scans. Examine the post-collection minimum and peak counts
over multiple runs. Compare the same seed, seek sequence, decoder, display,
Android version and foreground state, changing one factor at a time.
An emulator and a physical device can expose different descriptor names.
A software-decoder control in a separate experiment can help isolate decoder
effects. The class names alone cannot attribute a resource to a player,
a codec, or a particular network peer.

## Host regression checks

```sh
./test/check-fd-tally.sh
python3 -B test/check_cycles_test.py
```

The JVM check compiles the classifier from the activity and tests 21
synthetic entries, including disappearing and unreadable descriptors.
It uses Kotlin and Java on PATH, or Android Studio's bundled tools on macOS.
The Python checks replay 30 simulated cycles and reject malformed samples.
