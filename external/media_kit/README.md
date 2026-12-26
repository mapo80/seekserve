# SeekServe · native media fork

The Flutter player ships a source fork of [media-kit/media-kit](https://github.com/media-kit/media-kit). These packages travel together in the SeekServe repository. Use one Git revision for both the Flutter packages and this directory. The [consumer guide](../../docs/benchmarks/consumers.md#git-integration) includes a complete dependency block.

| Package | Source release | Role in the player |
|---|---|---|
| [media_kit](media_kit/) | [1.2.6](https://pub.dev/packages/media_kit/versions/1.2.6) | Dart FFI, mpv events, media and playback state |
| [media_kit_video](media_kit_video/) | [2.0.1](https://pub.dev/packages/media_kit_video/versions/2.0.1) | Texture, platform surface, output lifecycle, subtitles |
| [media_kit_libs_android_video](media_kit_libs_android_video/) | [1.3.8](https://pub.dev/packages/media_kit_libs_android_video/versions/1.3.8) | Gradle integration, native libraries and Android JNI services |

The version fields identify the starting releases. The **SeekServe commit** identifies the changes. The fork intentionally has a smaller interface than the published packages.

## Where playback happens

```mermaid
flowchart LR
  View["SsVideoPlayer<br/>transport, tracks, gestures"]:::ui --> Core["Player<br/>one lock per player"]:::dart
  Core -->|FFI| Mpv["libmpv.so<br/>includes FFmpeg"]:::media
  Mpv -->|HTTP Range| SDK["libseekserve.so<br/>local server + torrent engine"]:::engine
  Mpv -->|video| Surface["Android surface"]:::media
  Surface --> Video["VideoController<br/>Flutter texture"]:::dart
  Video --> View
  Core --> Bridge["JNI bridge<br/>VM and content descriptors"]:::media
  classDef ui fill:#ffbd86,stroke:#b35016,color:#281100
  classDef dart fill:#b0ddff,stroke:#2274a0,color:#082035
  classDef media fill:#bceee1,stroke:#168375,color:#052b22
  classDef engine fill:#e1cdff,stroke:#774cbc,color:#26094e
```

Android packages the engine and decoder as distinct shared libraries. The [size audit](../../docs/benchmarks/media-size.md) measures the files before packaging. The engine can also be used by a different HTTP player. The Dart app never needs to copy the video through a stream of byte buffers.

## What stays in the fork

- **One URL** uses a single mpv load. This avoids creating a temporary playlist and stopping a fresh player. Multiple items still use an ordered playlist. Repeated URLs keep the correct headers and start offsets.
- **Events** decode the property name once. Commands are serialized within each player. Closing one player can no longer hold up every independent playback session.
- **Ownership** stays with the player, media instance or Android output that acquired each resource. URL metadata and audio bitrate values no longer accumulate in process-wide maps. Copies of content media share descriptor ownership. Temporary playlist files are removed after the reply, and subtitle files are cleaned up on release.
- **Shutdown** stops callbacks and waits for native termination before releasing Android resources. Rejected native calls and failed initialization return errors and release allocations. Missing Java VM registration fails promptly.
- **Display** uses the platform texture and a single application-owned controls layer in [flutter_seekserve_ui](../../flutter_seekserve_ui/lib/src/player/). The video package still supports native output, app lifecycle, subtitle display and keeping the display awake. Its separate controls, fullscreen navigation and web implementation have been removed.
- **Dependencies** for browser playback, JavaScript assets, screenshot conversion, in-memory media, UUID-based temporary paths and general-purpose storage locks have been removed. The fork keeps the mobile and desktop native code paths. The Android branch has the most extensive runtime coverage.

## Build and test

Run from the repository root with Flutter, a C compiler and the [pinned Android build tools](../../docs/benchmarks/media-size.md#reproduce). Use a temporary directory on the build volume if internal storage is limited.

```bash
mkdir -p build/media-tests/tmp
export TMPDIR="$PWD/build/media-tests/tmp/"
(
  cd external/media_kit/media_kit
  dart pub get
  dart analyze lib test tool
  dart test -r expanded
)
(
  cd external/media_kit/media_kit_video
  flutter pub get
  flutter analyze --no-pub
  flutter test --no-pub
)
./scripts/media-build.sh arm64-v8a
./tests/android_player/build.sh
```

[Lifecycle tests](media_kit/test/lifecycle_test.dart) compile an instrumented C implementation of the mpv functions exercised by the tests. They check ownership, errors, message ordering, duplicate URLs and shutdown. [Texture tests](media_kit_video/test/texture_test.dart) cover the surface and playback lifecycle. Use the [Android lab](../../tests/android_visible/README.md) to measure real rendering, native playback and descriptor counts.

### Preserve a visible subtitle

mpv can pick an embedded track while the Dart selection still says `auto`. Selecting it again does not guarantee another `sub-text` event. Clearing the active line in that case hid a long cue for its entire remaining duration. When an embedded track is requested with nonempty text, the fork checks the current native `sid` before clearing the line. An empty cue needs no extra property read. Selecting Off or another track still removes stale text. The [Dart tests](media_kit/test/lifecycle_test.dart) count native reads and releases. The [Android subtitle check](../../tests/android_visible/README.md#check-the-displayed-subtitle-size) reselects an automatically chosen track and measures the composed text after changing its size.

### Dart overhead

On the development Mac, a local AOT microbenchmark compared the initial native fork with its per-player event and media changes. Each variant ran five processes with six batches per process. The first batch in each process was discarded. These measurements cover the C test double, Dart conversion and stream delivery. The host was also doing build work. **There is no video decode or network traffic in this test.**

| Work per batch | Initial fork median | Updated median |
|---|---:|---:|
| Deliver 50,000 ordered position events | 300,738 µs | 52,129 µs |
| Construct 20,000 distinct loopback media entries | 139,037 µs | 15,499 µs |

```bash
out="$PWD/build/media-tests"
mkdir -p "$out"
cd external/media_kit/media_kit
cc -shared -fPIC test/mpv_double.c -o "$out/mpv-double.so"
dart compile exe tool/events.dart -o "$out/events"
for run in 1 2 3 4 5; do
  "$out/events" "$out/mpv-double.so" > "$out/events-$run.txt"
done
```

## Rebuilding and updating

The Android Gradle task invokes [media-build.sh](../../scripts/media-build.sh). The script pins its toolchain and verifies the source downloads. The [EGL patch](patches/0001-android-egl.patch) omits a zero context-flags attribute when creating a GLES context. The Android 15 emulator rejected that attribute with `EGL_BAD_ATTRIBUTE` even when the playback callback fired. A frame-coded capture detects this failure.

Keep the Java plugin and JNI library together. Their private method signatures match this revision. Preserve a cold build's source archives, configuration, object and static library inputs, logs and original notices when preparing a release. See [the distribution checklist](../../docs/benchmarks/media-size.md#compatibility-and-distribution) for component details and [the measured device results](../../docs/benchmarks/android-visible.md) for what was exercised.

### Provenance

These are the SHA-256 digests of the **original pub archives** recorded in the package cache before the source edits. The checked-in files contain the changes described above.

| Archive | SHA-256 | Notice |
|---|---|---|
| media_kit-1.2.6 | `ae9e79597500c7ad6083a3c7b7b7544ddabfceacce7ae5c9709b0ec16a5d6643` | [MIT](media_kit/LICENSE) |
| media_kit_video-2.0.1 | `afaa509e7b7e0bf247557a3a740cde903a52c34ace9810f94500e127bd7b043d` | [MIT](media_kit_video/LICENSE) |
| media_kit_libs_android_video-1.3.8 | `3f6274e5ab2de512c286a25c327288601ee445ed8ac319e0ef0b66148bd8f76c` | [MIT](media_kit_libs_android_video/LICENSE) |

The vendored Dart FFI helpers retain the [Dart BSD license](media_kit/lib/ffi/LICENSE) and [contributor notice](media_kit/lib/ffi/AUTHORS). The native decoder and its linked dependencies have separate licenses. Their versions, sources, build switches and checks are covered by the [native library audit](../../docs/benchmarks/media-size.md).
