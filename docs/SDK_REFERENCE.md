# SeekServe SDK reference

SeekServe serves a selected file over HTTP while libtorrent retrieves its pieces. A host app can control the engine through the C ABI, Dart FFI, a JNI bridge or the local REST API. Any player that supports HTTP byte ranges can open the returned URL.

| I want to… | Start here |
|---|---|
| Play a local file without a torrent | [Run the desktop demo](#desktop-demo) |
| Integrate the engine in a Flutter app | [Build the native library](#android) and [use the Dart client](#flutter-plugin) |
| Embed the touch player or supply subtitles | [Flutter UI](#flutter-ui) |
| Write a native or service integration | [C API](#c-api), [REST control API](#rest-control-api) and [configuration](#configuration) |
| Diagnose startup, seeking or network recovery | [Streaming and seeking](#streaming-and-seeking) and [tests](#testing) |
| Check performance claims | [Streaming performance](../README.md#streaming-performance) and [benchmark reports](benchmarks/) |

<details>
<summary><strong>All sections</strong></summary>

- [Architecture](#architecture)
- [Build and run](#build-and-run)
  - [Desktop demo](#desktop-demo)
  - [Android](#android)
  - [Rebuild on another Mac](#rebuild-on-another-mac)
  - [iOS](#ios)
- [Flutter plugin](#flutter-plugin)
  - [Consumer dependencies](#consumer-dependencies)
  - [Dart client](#dart-client)
  - [Prefetch the next file](#prefetch-the-next-file)
  - [Bindings and lifecycle](#bindings-and-lifecycle)
- [Flutter UI](#flutter-ui)
  - [Player and host responsibilities](#player-and-host-responsibilities)
  - [Widget catalog](#widget-catalog)
- [C API](#c-api)
  - [Native operations](#native-operations)
  - [Sharing with a second device](#sharing-with-a-second-device)
- [REST control API](#rest-control-api)
- [Configuration](#configuration)
  - [Settings available in Dart](#settings-available-in-dart)
  - [Additional native settings](#additional-native-settings)
- [Streaming and seeking](#streaming-and-seeking)
  - [HTTP ranges](#http-ranges)
  - [Piece scheduling](#piece-scheduling)
  - [Storage and resume](#storage-and-resume)
- [WebTorrent](#webtorrent)
- [Testing](#testing)
  - [Offline native checks](#offline-native-checks)
  - [Flutter and FFI checks](#flutter-and-ffi-checks)
- [Dependencies](#dependencies)
  - [Slim profile maintenance](#slim-profile-maintenance)
  - [Licensing](#licensing)

</details>

## Architecture

The host selects a file and passes a URL to the player. Commands and events cross the language boundary. Media bytes travel directly between the local HTTP server and the decoder.

```mermaid
flowchart TB
    Host["Flutter host"] --> UI["SsVideoPlayer"]
    Host --> Dart["SeekServeClient"]
    Service["Host Android service"] --> JNI["Host JNI bridge"]
    Dart -->|FFI| C["SeekServe C API"]
    JNI --> C
    C --> Engine["SeekServeEngine"]
    REST["HTTP control API"] --> Engine
    Engine --> Core["libtorrent and scheduler"]
    Engine --> DB["SQLite cache index"]
    Engine -->|Registers a file| HTTP["HTTP range server"]
    Core --> Source["ByteSource"]
    Disk["Files and piece cache"] --> Source
    Source --> HTTP
    UI --> Kit["media_kit and media_kit_video"]
    Kit --> MPV["mpv with FFmpeg"]
    MPV -->|GET Range| HTTP
    HTTP -->|File bytes| MPV
    MPV --> Output["Video surface and audio"]
    classDef host fill:#EDE9FE,stroke:#7C3AED,color:#312E81
    classDef engine fill:#CCFBF1,stroke:#0D9488,color:#134E4A
    classDef player fill:#FEF3C7,stroke:#D97706,color:#78350F
    class Host,Service,Dart,JNI,REST host
    class C,Engine,Core,DB,Source,Disk,HTTP engine
    class UI,Kit,MPV,Output player
```

| Source | Responsibility |
|---|---|
| [seekserve-core](../seekserve-core/) | libtorrent sessions, metadata, piece availability, byte mapping, scheduling, cache, MP4 and Matroska handling |
| [seekserve-serve](../seekserve-serve/) | Engine lifecycle, HTTP streams, control routes and per-device shares |
| [seekserve-capi](../seekserve-capi/) | Opaque engine handle, error translation, UTF-8 JSON, callback registration and string ownership |
| [seekserve-demo](../seekserve-demo/) | Desktop CLI for local files and torrents |
| [flutter_seekserve](../flutter_seekserve/) | Dart FFI client, bindings, events and status models |
| [flutter_seekserve_ui](../flutter_seekserve_ui/) | Themed widgets, player controls and manager |
| [flutter_seekserve_app](../flutter_seekserve_app/) | Standalone app using the manager and `SsVideoPlayer` |
| [flutter_seekserve/example](../flutter_seekserve/example/) | Plugin example using Provider and the shared `SsVideoPlayer` controls |
| [external/media_kit](../external/media_kit/) | Forked core, native video output, Android playback libraries and patches |

On Android, `libseekserve.so` contains the torrent engine and HTTP servers. `libmpv.so` contains mpv and FFmpeg. `libmediakitandroidhelper.so` connects the playback library to Android. The FFmpeg executable used by host tests is a development tool. A host that already runs an engine in a foreground service can supply its stream URL and status to the UI without starting a second engine in Dart.

**Thread ownership.** libtorrent manages its network and disk workers. The alert dispatcher updates metadata, piece readiness and completion state. The Asio I/O context runs accept loops and scheduler ticks. Connection workers can wait for data without blocking the Dart isolate. Synchronous FFI calls run on the calling isolate. Keep work in native callbacks short and schedule any UI work on the appropriate thread. See the [thread model](ARCHITECTURE.md#thread-model).

## Build and run

Run shell commands in Bash from the repository root unless a block changes directory. Start with Git, CMake 3.21 or later, Ninja and a C++17 compiler. [setup.sh](../setup.sh) can install missing CMake, Ninja or Git via Homebrew on macOS. On Linux, install the tools first. Use an absolute `VCPKG_ROOT` or let the host scripts use `$HOME/vcpkg`.

```bash
./setup.sh slim
./scripts/test-offline.sh build/slim
```

The setup script bootstraps vcpkg, initializes `extern/libtorrent` and its `deps/try_signal` submodule, configures CMake and builds the engine, CLI and tests. CMake applies the sorted [libtorrent patches](../patches/libtorrent/) in the submodule. Keep local edits separate. A conflicting patch stops configuration.

> [!IMPORTANT]
> `setup.sh` recreates the selected build directory. Save logs before a clean build. For an incremental build use `cmake --build --preset slim`.

| Command | Profile |
|---|---|
| `./setup.sh debug` | Full Debug build with RTTI, demo and tests. This is the default. |
| `./setup.sh slim` | Debug checks with the reduced feature set and libtorrent logs used by the tests |
| `./setup.sh release` | Optimized host build with tests enabled by the script |
| `./setup.sh asan` | AddressSanitizer in its own Debug build |
| `./setup.sh tsan` | ThreadSanitizer in a separate Debug build |

For a configured toolchain and initialized submodules, the [CMake presets](../CMakePresets.json) also work directly. The standalone `release` preset disables tests by default.

```bash
cmake --preset debug
cmake --build --preset debug
./scripts/test-offline.sh build/debug
```

Under `build/<profile>/`, find the CLI in `seekserve-demo/`, the shared library in `seekserve-capi/` and the three GoogleTest binaries in `tests/`. The test runner applies the local-only filters described under [Testing](#testing).

### Desktop demo

Use the [local AVC/AAC fixture](../fixtures/mp4_avc_aac.mp4) for a self-contained smoke test. This mode starts only the range server. It prints a stream URL and waits for Enter.

```bash
./build/slim/seekserve-demo/seekserve-demo --local-file fixtures/mp4_avc_aac.mp4
```

Open that URL in VLC, or run these checks in a second terminal. Paste the complete URL at the prompt.

```bash
read -r -p "Stream URL " url
curl -fsSI "$url"
curl -fsS -D - -o /dev/null -r 0-1023 "$url"
curl -sS -o /dev/null -w '%{http_code}\n' "${url%%\?*}?token=invalid"
```

Expect `200` for the header request, `206` with a 1,024-byte body for the range and `403` for the wrong token. The local demo uses a fixed demonstration token. For app sessions supply your own token.

The CLI also accepts a magnet URI or a `.torrent` path with optional `--save-path` and `--log-level`. Torrent mode can start public discovery and contact trackers. Use only material and networks you are authorized to access. The [Sintel torrent](../fixtures/Sintel_archive.torrent) contains metadata for a Blender Foundation film distributed under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). The CLI prompts for a file index after listing the files. Choose a video entry and use the exact stream URL printed for it.

### Android

Use macOS or x86_64 Linux. For a fresh Mac, install the Command Line Tools with `xcode-select --install` and complete the installation before running Homebrew. Besides a compiler, the engine build needs CMake, Ninja, Git, curl, zip, unzip, tar, Make, Perl and pkg-config. The player build also uses Python 3, patch, GNU Make and tar with xz support. FFmpeg assembly on x86_64 requires NASM. Make sure Gradle sees the same tools as the terminal.

```bash
brew install cmake ninja pkgconf python make xz nasm
./scripts/build-android.sh
```

[android-toolchain.sh](../scripts/android-toolchain.sh) looks for NDK r28c `28.2.13676358` and vcpkg with the baseline from [vcpkg.json](../vcpkg.json). It considers `ANDROID_NDK_HOME`, the SDK’s NDK locations, `VCPKG_ROOT` and `$HOME/vcpkg`. Missing tools go into `build/toolchain` by default. Dependencies are downloaded on the first build.

| Variable | Default | Effect |
|---|---|---|
| `SEEKSERVE_ANDROID_ABIS` | `arm64-v8a` | Space-separated targets. Add `x86_64` for an x64 emulator. |
| `SEEKSERVE_SLIM` | `ON` | Use the size-optimized profile. Set `OFF` for full libtorrent diagnostics. |
| `SEEKSERVE_ENABLE_WEBTORRENT` | `OFF` | WebRTC requires `SEEKSERVE_SLIM=OFF`. |
| `SEEKSERVE_TOOLCHAIN_DIR` | `build/toolchain` | Location for downloaded toolchains |
| `SEEKSERVE_JOBS` | Host processor count | Parallel compiler jobs |

[build-android.sh](../scripts/build-android.sh) targets API 28 and recreates `build/android-<abi>/` for each ABI. Keep `seekserve-capi/libseekserve.so` with its symbols for crash analysis. Package `stripped/libseekserve.so`. The [ELF check](../scripts/check-android-lib.sh) inspects slim builds for C exports, dependency allowlist, 16 KiB segment alignment, build paths and WebRTC components. The arm64 build also enforces a size limit.

The engine build runs this check automatically for slim builds. To verify a staged copy independently, pass its path to the same script. Sourcing the toolchain defines `NDK_BIN` in Bash. Pass it to the child process explicitly.

```bash
(
  source scripts/android-toolchain.sh
  NDK_BIN="$NDK_BIN" ./scripts/check-android-lib.sh build/android-arm64-v8a/stripped/libseekserve.so
)
```

For a local Flutter build, the wrapper below runs the engine build for you. It builds and stages `libseekserve.so` in `flutter_seekserve/android/src/main/jniLibs/<abi>/`. The sample app targets Android API 28 or later and uses Java 17. Its [manifest](../flutter_seekserve_app/android/app/src/main/AndroidManifest.xml) includes `INTERNET`. The [Android media plugin](../external/media_kit/media_kit_libs_android_video/android/build.gradle) compiles against SDK 36.

```bash
./scripts/build-flutter-natives.sh android
(
  cd flutter_seekserve_app
  flutter pub get
  flutter build apk --release --target-platform android-arm64
)
```

For an x64 emulator, use `SEEKSERVE_ANDROID_ABIS="arm64-v8a x86_64" ./scripts/build-flutter-natives.sh android` and include `android-x64` in the Flutter target list. Match all APK targets to available engine and playback libraries. The media plugin can produce an `armeabi-v7a` helper, but the engine’s [MP4 cursor](../seekserve-core/src/mp4_sample_cursor.cpp) requires 128-bit integer arithmetic. Use 64-bit engine targets.

Gradle runs [media-build.sh](../scripts/media-build.sh) for each requested player ABI before `preBuild`. For arm64 and x86_64 it builds mpv, FFmpeg and supporting libraries from source on a cold build. A matching verified local cache can supply the compiled player on subsequent runs. Every target builds the fork’s C helper. Ship that helper together with its matching Java class. For an independent arm64 rebuild and audit, run the script directly.

```bash
./scripts/media-build.sh
```

The script prints the work directory. Save `audit.txt` and `candidate/unstripped/` for diagnostics. The two arm64 files for packaging are in `candidate/arm64-v8a/`. See the [media build instructions](benchmarks/media-size.md#reproduce) for cache handling, prerequisites, negative controls and symbol checks. The [sample app’s release configuration](../flutter_seekserve_app/android/app/build.gradle.kts) uses debug signing for local builds. Configure your own signing before distributing an app.

### Rebuild on another Mac

1. Check out the same commit, including the recorded submodule revision, fork, build scripts and patches. Use a separate build directory on each Mac. Copy verified downloads if necessary and let the second Mac compile its own objects.
2. Run the portability probe, offline suites and target build. Record the OS, compiler, NDK, vcpkg baseline, ABI and options. Include a path containing spaces.
3. Compare full SHA-256 values first. The script also prints `code sha256` after removing the GNU build ID. If only that value matches, record the difference. Compare the media library hashes and audits separately.
4. Distinguish toolchain selection on simulated hosts and independent builds on one Mac from actual builds on a second Mac. Check the [verification record](benchmarks/media-size.md#reproduce) for the machines tested.

```bash
git rev-parse HEAD
git submodule status extern/libtorrent
./scripts/test-build-portability.sh
./setup.sh slim
./scripts/test-offline.sh build/slim
./scripts/build-android.sh
shasum -a 256 build/android-arm64-v8a/stripped/libseekserve.so
```

The [Android Dockerfile](../docker/android.Dockerfile) also builds the native engine in a Linux x86_64 environment. This is the Docker route for ARM Linux hosts. The output is `build/docker/<abi>/libseekserve.so`.

```bash
docker build --platform linux/amd64 -f docker/android.Dockerfile --output build/docker .
```

### iOS

Use a Mac with full Xcode, the iOS SDK, CMake, Ninja and bootstrapped vcpkg. Initialize the submodules as in [Build and run](#build-and-run). The [iOS script](../scripts/build-ios.sh) targets iOS 15.0 and builds arm64 device and simulator slices in Release mode with `SEEKSERVE_CAPI_STATIC=ON`. It merges the static archives, adds the header and module map, then packages `build/ios-xcframework/seekserve.xcframework`.

| Command | Result |
|---|---|
| `./scripts/build-ios.sh` | Build the XCFramework |
| `./scripts/build-flutter-natives.sh ios` | Build and copy it to `flutter_seekserve/ios/Frameworks/` |
| `./scripts/build-flutter-natives.sh all` | Stage both iOS and Android engines |
| `(cd flutter_seekserve_app && flutter build ios --no-codesign)` | Compile the standalone app after native staging and package resolution |

The [iOS simulator script](../scripts/dev-ios-sim.sh) targets the **plugin example** on a booted arm64 simulator. Its default path rebuilds incrementally, packages the framework, builds Flutter and launches the example. `--full` rebuilds native code from scratch, `--native` only builds and packages native code, `--flutter` skips native work, and `--run` installs and launches an existing build.

Check both slices, exported C symbols and the final linked app. An app that statically links another TLS implementation may encounter duplicate symbols. Verify the app’s actual linkage on iOS.

## Flutter plugin

### Consumer dependencies

Use a Flutter SDK with Dart `^3.10.8`, as declared by the [plugin](../flutter_seekserve/pubspec.yaml) and [UI](../flutter_seekserve_ui/pubspec.yaml). The FFI plugin alone needs no player packages. Keep the repository layout intact when using path dependencies.

For a separate app beside a checkout named `seekserve`, this fragment mirrors the [standalone app](../flutter_seekserve_app/pubspec.yaml). Adjust the paths relative to your own `pubspec.yaml`.

```yaml
dependencies:
  flutter:
    sdk: flutter
  flutter_seekserve:
    path: ../seekserve/flutter_seekserve
  flutter_seekserve_ui:
    path: ../seekserve/flutter_seekserve_ui
  media_kit:
    path: ../seekserve/external/media_kit/media_kit
  media_kit_libs_android_video:
    path: ../seekserve/external/media_kit/media_kit_libs_android_video
  media_kit_libs_ios_video: ^1.1.4
  path_provider: ^2.1.4
```

The UI resolves `media_kit_video` from the same checkout. If your app imports it directly, add the path `../seekserve/external/media_kit/media_kit_video`. Keep the separate iOS playback package.

For a Git consumer, use the [full dependency block](benchmarks/consumers.md#git-integration) and one reachable commit SHA for all repository packages. Check their `resolved-ref` values in `pubspec.lock` and commit that lockfile in the app. A Git dependency requires matching engine artifacts in your host build. For Android, [check the packaged libraries](benchmarks/consumers.md#android-packaging) and supply the engine through the app’s `jniLibs` if the plugin does not provide it. Keep generated binaries out of the Pub cache. The [consumer checklist](benchmarks/consumers.md#local-development) includes a local Git rehearsal.

When the [Android toolchain](../scripts/android-toolchain.sh) downloads the NDK into the engine checkout, the Git package that Gradle uses resides in a separate Pub checkout. Run this from the engine repository root **before** building the engine and keep the variable exported when building the app. If the NDK is already installed in the standard Android SDK location, both builds can discover it there.

```bash
export SEEKSERVE_TOOLCHAIN_DIR="$PWD/build/toolchain"
```

### Dart client

[SeekServeClient](../flutter_seekserve/lib/src/seekserve_client.dart) exposes synchronous methods. It delivers events asynchronously through a broadcast stream. The example below accepts a writable app directory, a URL-safe session token and either a magnet or an absolute path to a local torrent file. `playUntilClosed` must complete when playback has **finished or closed**. Returning on player creation would destroy the engine while the decoder is still reading.

```dart
import 'package:flutter_seekserve/seekserve.dart';

Future<void> playFirstVideo({
  required String folder,
  required String token,
  required String source,
  required Future<void> Function(String url) playUntilClosed,
}) async {
  final client = SeekServeClient(
    config: SeekServeConfig(
      savePath: folder,
      cacheDbPath: '$folder/cache.db',
      authToken: token,
    ),
  );
  try {
    client.startServer();
    final id = client.addTorrent(source);
    if (!client.getStatus(id).hasMetadata) {
      await client.events
          .firstWhere((e) => e is MetadataReceived && e.torrentId == id)
          .timeout(const Duration(seconds: 30));
    }
    final file = client.listFiles(id).firstWhere((f) => f.isVideo);
    client.selectFile(id, file.index);
    await playUntilClosed(client.getStreamUrl(id, file.index));
  } finally {
    client.dispose();
  }
}
```

The timeout is an example host policy. Handle missing metadata, a listing with no video and `SeekServeException` in the app. A matching local torrent file supplies its own metadata. A bare magnet can require a peer. If your app keeps a download queue across screens, own one long-lived client above the player route and dispose it when the session ends.

| Task | Dart API |
|---|---|
| Start and stop | `startServer(port: 0)` returns the **control** port. `stopServer()` stops both servers. |
| Inspect the session | `listTorrents()` returns IDs. `getStatus(id)` returns a `TorrentStatus`. |
| Control a torrent | `addTorrent(source)`, `pauseTorrent(id)`, `resumeTorrent(id)`, `forceReannounce(id)` and `removeTorrent(id, deleteFiles: false)` |
| Choose media | `listFiles(id)`, `selectFile(id, index)` and `getStreamUrl(id, index)` |
| Download a second file | `setWantedFiles(id, readerFile: current, backgroundFile: next)`. Omit a role to clear it. Changing only the background file preserves the stream. |
| Prepare both ends of a second file | `fetchEndsAhead(id, next)` uses `startupFocusBytes` and preserves the current reader. Check `endsAheadFile` and `endsAheadLeft` in the same status sample. |
| Update the proxy | `setProxy(enabled: true, hostname: '127.0.0.1', port: 9050)` |
| Receive events | `MetadataReceived`, `FileCompleted`, `TorrentPaused`, `TorrentResumed`, `TorrentError` and `UnknownEvent` |
| Report status | `progress` is a fraction. Rates are bytes per second. Inspect `hasMetadata`, `numPeers`, `activeDeadlines`, `pieceCacheHits`, `reads` and `waitPiece` when available. |

Use the [status model](../flutter_seekserve/lib/src/models/torrent_status.dart) to distinguish missing optional metrics from zeros. Native operations such as pairing a magnet with a torrent file, starting outside the queue, rechecking, removing trackers, setting upload gear and creating a share are exposed through the [C API](#c-api).

### Prefetch the next file

When the next episode is known, prepare its first and last pieces while the current one plays. Some MP4 files store their index near the end. Set `startupFocusBytes` when creating the engine. A value of `1024 * 1024` requests 1 MiB at each end and also enables priority for the active reader at startup and after distant seeks. Libtorrent fetches whole pieces. The actual transfer depends on alignment, overlap and which pieces are already present.

```dart
import 'package:flutter_seekserve/seekserve.dart';

SeekServeConfig playbackConfig(String folder, String token) => SeekServeConfig(
  savePath: folder,
  cacheDbPath: '$folder/cache.db',
  authToken: token,
  startupFocusBytes: 1024 * 1024,
);

// Call once after metadata is available and the next file is known.
void prepareNext(SeekServeClient client, String id, int next) {
  client.fetchEndsAhead(id, next);
}

// Use the status sample from the app's normal refresh cycle.
bool hasBothEnds(TorrentStatus status, int next) =>
    status.endsAheadFile == next && status.endsAheadLeft == 0;
```

Use `SeekServeClient(config: playbackConfig(folder, token))` in the [Dart client example](#dart-client). Pass a file index from `listFiles(id)` for the **same torrent**. Check `hasBothEnds(client.getStatus(id), next)` as status updates arrive. Continue to accept user input while preparing the file. On a user selection, call `selectFile(id, next)` and pass `getStreamUrl(id, next)` to the player.

| Observation | Interpretation |
|---|---|
| Matching file index and a positive `endsAheadLeft` | The count gives the number of distinct pieces still missing at the two ends. |
| `endsAheadFile == next` and `endsAheadLeft == 0` | Both ends are available. Playback can still require other pieces and decoder startup. |
| Missing fields or a different index | Readiness for this file is unknown. A successful scheduling call alone does not establish readiness. |
| `startupFocusBytes` omitted or zero, or target equals the reader | The native call succeeds without starting a new request. |
| `SeekServeException` with code `-3` or `-2` | Wait for metadata on `-3`. Check the torrent and file index on `-2`. |

The engine tracks one target per torrent. Another target replaces the reported target. Selecting that file as the reader clears its prefetch status. A background download can coexist with preparation. Use `setWantedFiles` to request the entire file. A partial byte count alone cannot identify the pieces available at each end.

The C equivalents are `ss_fetch_ends_ahead` and the `ends_ahead_file` and `ends_ahead_left` fields of `ss_get_status`. The [REST control API](#rest-control-api) has no prefetch route and omits these fields from its status response. Its file selection route changes the active reader.

### Bindings and lifecycle

The [native loader](../flutter_seekserve/lib/src/native_library.dart) resolves symbols from the process on iOS and macOS and loads `libseekserve.so` on Android and Linux. The [binding configuration](../flutter_seekserve/ffigen.yaml) uses the [plugin header](../flutter_seekserve/native_header/seekserve_c.h). Compare it with the [engine header](../seekserve-capi/include/seekserve_c.h) before binding a new native operation. Regenerate the bindings after updating the header and test the Dart caller and native implementation together.

```bash
(cd flutter_seekserve && dart run ffigen --config ffigen.yaml)
```

Cancel host stream subscriptions when their owners go away. `dispose()` is idempotent. It unregisters the native callback, destroys the engine and posts a final marker on the same Dart listener queue. Every payload already enqueued is returned to `ss_free_string`, including malformed messages and messages dropped after disposal. The marker closes the listener after those callbacks run. Let the isolate finish its event queue.

## Flutter UI

The [standalone app](../flutter_seekserve_app/lib/main.dart) initializes Flutter and media_kit before `runApp`, creates an app-owned directory and SQLite path, and provides `SsTorrentManager` through `ManagerScope`. The [player screen](../flutter_seekserve_app/lib/screens/player_screen.dart) keeps a stable player key while entering and leaving fullscreen. The [plugin example](../flutter_seekserve/example/lib/screens/player_screen.dart) supplies status through Provider and uses the same `SsVideoPlayer`. See [Last Light](design/README.md#what-changed-in-flutter) for the controls implemented in Flutter and [the design study](design/README.md#what-remains-experimental) for experimental interactions.

```dart
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve/seekserve.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:media_kit/media_kit.dart';

void startApp(Widget app) {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(SsTheme(
    data: SsThemeData.dark().copyWith(
      primary: const Color(0xFF8B7BFF),
      downloading: const Color(0xFF22D3EE),
    ),
    child: app,
  ));
}

Widget playerScreen(String url, TorrentStatus? status, VoidCallback onBack) {
  return SsVideoPlayer(
    streamUrl: url,
    torrentStatus: status,
    title: status?.name,
    onBack: onBack,
    pauseInBackground: true,
    showStreamUrl: false,
  );
}
```

Pass a root widget that supplies navigation, layout and text direction, such as `WidgetsApp`. `SsThemeData.light()` provides the light palette. Enable the Material icon font in the host when using the built-in icon glyphs. The UI uses Flutter widgets without requiring a `MaterialApp` or `CupertinoApp`.

For managed torrent state, initialize [SsTorrentManager](../flutter_seekserve_ui/lib/src/controllers/ss_torrent_manager.dart) once with `manager.init(folder, config: config)`. A supplied config replaces the default, so include `savePath` in it. The manager subscribes to events and polls status once a second. Listen for changes, bind `manager.statuses` to the list and call `manager.listFiles(id)` when metadata is available. `manager.selectAndStream(id, index)` returns a nullable URL. Check `manager.errorMessage` on failure and call `manager.dispose()` at teardown.

### Player and host responsibilities

| Area | How to integrate |
|---|---|
| Playback | [SsVideoPlayer](../flutter_seekserve_ui/lib/src/player/ss_video_player.dart) owns the player and video controller. It accepts a returned stream URL or `file://` URI. Local files skip the HTTP probe. |
| Navigation | Supply `title`, `onBack`, `isFullscreen` and `onFullscreenToggle`. The host manages system bars and orientation. Keep the player key stable across layout changes. |
| Seeking | Tap the rail for a direct seek. Drag the thumb for a preview. Slide your finger up while keeping it on the screen for finer movement. Release commits one seek. Cancellation or rotation abandons the preview. |
| Resume | Provide `initialPosition`, `onPosition` and `positionInterval`. The last report can arrive during disposal, so persist it without depending on the widget context. |
| Events | Observe `onSeek`, `onPlayPause`, `onCompleted`, `onBufferingChanged` and `onError`. `pauseInBackground` opts into lifecycle pausing. |
| Tracks | Supply `torrentFiles`, `streamUrlBuilder`, `onFileSelectRequested` and `pendingSubtitleFiles`. Use `onAudioTracks`, `onSubtitleTracks`, `initialSubtitle` and `onSubtitleChosen` for saved choices. |
| Text size | `SsVideoPlayer.subtitleScale` accepts an optional host-owned `ValueNotifier<double>`. Use `1.0` for 100%. Share it above routes for one viewer, persist in the app when needed and dispose with that profile. [Worked example](ADOPTION.md#subtitle-rendering) |
| Host subtitles | Supply `extraSubtitles` and `onExtraSubtitleSelected`. [SsSubtitleHost](../flutter_seekserve_ui/lib/src/player/ss_extra_subtitles.dart) supports embedded tracks, external files and text supplied by `showLine`. Clear the last line when changing tracks. [Rendering responsibilities](ADOPTION.md#subtitle-rendering) |
| Waiting | Use `host.hold(SsHold(message: ...))` for a subtitle dependency, then `host.hold(null)` to release it while respecting a user pause. `appWait` accepts an independent `ValueListenable<SsHold?>`. |
| Customization | Use `SsStrings` for localized text, `topBarActions` for host buttons and `showStreamUrl: false` to hide the URL. See [player diagnostics](../flutter_seekserve_ui/lib/src/player/ss_player_diagnostics.dart) for optional instrumentation. |

### Widget catalog

The [UI entry point](../flutter_seekserve_ui/lib/flutter_seekserve_ui.dart) exports the following building blocks.

| Task | Widgets |
|---|---|
| Actions and input | `SsButton`, `SsIconButton`, `SsTextField`, `SsSlider`, `SsDialog` |
| Progress and layout | `SsProgressBar`, `SsBadge`, `SsChip`, `SsCard` |
| Add or remove | `SsAddTorrentBar`, `SsAddTorrentDialog`, `SsDeleteConfirm` |
| Browse | `SsTorrentList`, `SsTorrentTile`, `SsTorrentDetail`, `SsFileTree`, `SsFileTile` |
| Inspect | `SsTransferStats`, `SsStreamModeBadge`, `SsServerStatusPanel` |
| Watch | `SsVideoPlayer`, `SsSeekControls`, `SsTrackSelector`, `SsSpinner`, `SsHoldOverlay`, `SsPlayerStatusBar` |

## C API

The [public C header](../seekserve-capi/include/seekserve_c.h) is the source of truth for signatures, constants and argument widths. [C_API.md](C_API.md) describes the JSON payloads. Treat the engine as an opaque handle. Start the servers, add a source, wait for metadata if necessary, select an index from the file list and pass its URL to the decoder.

The example assumes the caller has created the engine with `ss_engine_create(config_json)`, started the servers and added a torrent using a `char id[65]` buffer. The host chooses an index from `ss_list_files`. Even local metadata can reach the catalog asynchronously. If a call returns `SS_ERR_METADATA_PENDING`, keep the engine alive and retry after the corresponding `metadata_received` event. Register the callback before adding the torrent.

```c
#include <stddef.h>
#include "seekserve_c.h"

ss_error_t play_selected(SeekServeEngine *engine, const char *id,
                         int32_t file_index, void (*play)(const char *)) {
    if (!engine || !id || !play) return SS_ERR_INVALID_ARG;
    char *url = NULL;
    ss_error_t rc = ss_select_file(engine, id, file_index);
    if (rc == SS_OK) rc = ss_get_stream_url(engine, id, file_index, &url);
    if (rc == SS_OK) play(url);
    ss_free_string(url);
    return rc;
}
```

The playback function must copy the URL before returning if it will use it asynchronously. Keep the engine running for the duration of playback. Destroy it with `ss_engine_destroy(engine)` after the last reader closes.

**Ownership.** The caller provides the torrent ID buffer. Reserve 65 bytes for up to 64 hexadecimal digits and the trailing NUL. The caller must release each returned `char**` payload with `ss_free_string`. The [callback implementation](../seekserve-capi/src/seekserve_c.cpp) also allocates each event with `new[]`. After copying the event, return its payload to `ss_free_string` exactly once. Never mix that allocator with `free` or Dart’s `calloc.free`.

**Events.** `ss_set_event_callback` accepts a function and an opaque user pointer. Payloads contain `type` and a nested `data` object. The engine serializes event dispatch with registration. Avoid blocking or re-registering a callback from inside the callback. Unregister with `ss_set_event_callback(engine, NULL, NULL)` before tearing down callback state. Let pending asynchronous deliveries finish before releasing their buffers and listener.

**Errors.** Check `ss_engine_create` for a null handle and each subsequent result against `SS_OK`. Handle `SS_ERR_METADATA_PENDING` by waiting for metadata. Other codes distinguish invalid input, missing resources, timeout, I/O, duplicate server startup and cancellation. The [error table](C_API.md#error-codes) lists their numeric values. Inspect successful status JSON too. `error` identifies an unknown torrent and `torrent_error` describes an error held by libtorrent.

### Native operations

| Operation | Entry points and behavior |
|---|---|
| Lifecycle | `ss_engine_create`, `ss_start_server`, `ss_stop_server` and `ss_engine_destroy`. Stop all callers before destroying the handle. |
| Add | `ss_add_torrent` accepts a magnet or file path. `ss_add_torrent_with_file` attaches matching local metadata to a magnet, retaining the magnet’s identity and trackers. A missing or mismatched file leaves the magnet alone. |
| List and remove | `ss_list_torrents` returns an array of IDs. `ss_remove_torrent` accepts an explicit `delete_files` flag. |
| Pause and restart | `ss_pause_torrent` suspends transfers. `ss_resume_torrent` returns to the queue. `ss_start_torrent` starts outside that queue for playback. |
| Repair | `ss_recheck_torrent` rechecks local pieces. `ss_force_reannounce` contacts trackers again. `ss_remove_trackers` takes a JSON array of URLs and updates the saved torrent. |
| Choose files | `ss_list_files` returns `files`. `ss_select_file` starts a new reader. `ss_set_wanted_files` accepts a reader and one background file, using `-1` for an absent role. |
| Prepare and play | `ss_fetch_ends_ahead` requests the next file’s head and tail when `startup_focus_bytes` is positive. `ss_get_stream_url` returns the selected file URL. |
| Inspect | `ss_get_status` includes engine, queue, piece, cache and reader diagnostics when available. |
| Network | `ss_set_proxy` accepts JSON keys `enabled`, `hostname` and `port`. `ss_set_upload_gear` accepts `SS_UPLOAD_GEAR_NORMAL`, `SS_UPLOAD_GEAR_REDUCED` or `SS_UPLOAD_GEAR_OFF`. |

### Sharing with a second device

Normal streaming and control endpoints listen on loopback. A share creates a separate server for one authorized peer. Supply a concrete local bind address and the destination device’s address. Wildcards are rejected. The result contains `share_id` and a URL with an independent random path and token. Keep that URL private.

- `ss_open_share` exposes the selected torrent file. It returns `404` on the share URL while the file is no longer the active reader.
- `ss_open_file_share` accepts an absolute path to a regular file inside `save_path` after resolving links and parent components.
- `ss_open_share_with_subtitles` and `ss_open_file_share_with_subtitles` accept a subtitle track. Supported MP4 and Matroska inputs are served as Matroska with a default text track. Unsupported inputs retain the original stream.
- `ss_get_share_subtitles` returns `pending`, `ready` or `unsupported` with a reason. `ss_close_share` ends the share and its connections. Stopping the servers also closes shares.

```json
{
  "language": "eng",
  "name": "English",
  "cues": [
    {"start_ms": 500, "end_ms": 2000, "text": "Good morning."}
  ]
}
```

Each cue needs a positive duration and UTF-8 text without NUL. The limits are 20,000 cues, 2,048 text bytes per cue and 4 MiB total. See [share semantics](HTTP_RANGE_SPEC.md#shares) and [input validation](../seekserve-capi/src/seekserve_c.cpp).

## REST control API

Use the port returned by `ss_start_server` or `client.startServer()`. The range server uses a separate port. The [control server](../seekserve-serve/src/control_api_server.cpp) accepts JSON and supports CORS preflight with `OPTIONS`. When the engine has an auth token, pass `Authorization: Bearer <token>` or a `token` query parameter. A bearer header takes precedence.

| Method | Path | Purpose or result |
|---|---|---|
| POST | `/api/torrents` | Add `{"uri":"..."}` with an optional string `save_path`. Returns `201` and `torrent_id`. |
| GET | `/api/torrents` | `torrents` array with metadata state, progress, rate and peers |
| GET | `/api/torrents/{id}/files` | `files` array and nullable `selected_file` |
| POST | `/api/torrents/{id}/files/{index}/select` | Select a file and receive `file_index` |
| GET | `/api/torrents/{id}/stream-url` | `stream_url` and `file_index` after selection |
| GET | `/api/torrents/{id}/status` | Transfer state, rates, peers and selection. Use the C API for detailed scheduler diagnostics. |
| POST | `/api/torrents/{id}/pause` | Pause transfers |
| POST | `/api/torrents/{id}/resume` | Resume through the download queue |
| DELETE | `/api/torrents/{id}` | Remove the torrent while keeping downloaded files |
| GET | `/api/cache` | Cached files, sizes, progress, offline readiness and access timestamps |
| POST | `/api/server/stop` | Reply with `shutting_down` and request shutdown |

The following commands inspect one engine session. Use values supplied by the host. Keep tokens out of shared terminal transcripts and logs.

```bash
read -r -p "Control port " port
read -r -s -p "Session token " token
printf '\n'
base="http://127.0.0.1:$port/api"
auth="Authorization: Bearer $token"
curl -fsS -H "$auth" "$base/torrents"
read -r -p "Torrent ID " id
curl -fsS -H "$auth" "$base/torrents/$id/files"
curl -fsS -H "$auth" "$base/torrents/$id/status"
read -r -p "File index " index
curl -fsS -X POST -H "$auth" "$base/torrents/$id/files/$index/select"
curl -fsS -H "$auth" "$base/torrents/$id/stream-url"
```

The engine wires control operations to the same selection, persistence and event handling as its native methods. The standalone CLI constructs a demonstration control server in torrent mode. Use the engine for application integration.

## Configuration

Pass a JSON object to `ss_engine_create`. The [Dart model](../flutter_seekserve/lib/src/models/seekserve_config.dart) serializes only the non-null subset it exposes. The [C parser](../seekserve-capi/src/seekserve_c.cpp) ignores unknown fields and logs parsing errors. Validate values and types before construction. A malformed field can prevent subsequent settings from being applied.

This example isolates a **local test** using a private download directory, a fresh database and a SOCKS5 proxy on a closed loopback port. Replace the paths and demonstration token for your run. It deliberately prevents peer downloads.

```json
{
  "save_path": "/tmp/seekserve-test/files",
  "cache_db_path": "/tmp/seekserve-test/cache.db",
  "auth_token": "local-test",
  "stream_port": 0,
  "proxy_enabled": true,
  "proxy_hostname": "127.0.0.1",
  "proxy_port": 1,
  "enable_webtorrent": false,
  "log_level": "warn"
}
```

### Settings available in Dart

| JSON key | Dart argument | Default and behavior |
|---|---|---|
| `save_path` | `savePath` | `./downloads`. Use an app-writable directory on mobile. |
| `cache_db_path` | `cacheDbPath` | `seekserve_cache.db`. The engine can restore torrents from this file. |
| `max_storage_bytes` | `maxStorageBytes` | `0` leaves the cache index unlimited. Quota eviction removes index entries. |
| `auth_token` | `authToken` | Empty by default. Supply a per-session URL-safe token to require authorization. |
| `stream_port` | `streamPort` | `0` selects an available port for HTTP ranges. |
| `control_port` | `controlPort` | The parser accepts this key. The current [engine startup path](../seekserve-serve/src/engine.cpp) binds the control port passed to `startServer(port: ...)` or `ss_start_server`. Pass `0` for automatic selection. |
| `log_level` | `logLevel` | `info`. Other levels are `debug`, `warn` and `error`. |
| `proxy_enabled` | `proxyEnabled` | `false`. Enabling SOCKS5 routes peers and trackers through the proxy and disables DHT and uTP. |
| `proxy_hostname`, `proxy_port` | `proxyHostname`, `proxyPort` | `127.0.0.1` and `9050` |
| `extra_trackers` | `extraTrackers` | Empty list. Each item is a tracker URL. |
| `enable_webtorrent` | `enableWebtorrent` | Effective only with WebRTC compiled in. Explicitly select a value in that build. See [WebTorrent](#webtorrent). |
| `startup_focus_bytes` | `startupFocusBytes` | `0` disables startup focus and file-end prefetch. A positive byte count sets the initial priority window and the size of each requested end. |

### Additional native settings

These are accepted by the C JSON parser. Use the exact units shown. The [C++ defaults](../seekserve-core/include/seekserve/config.hpp) also contain internal settings that the public JSON parser does not expose.

| Key | Default | Meaning |
|---|---|---|
| `ca_cert_file` | Empty | PEM certificate bundle for HTTPS trackers and web seeds. Supply a readable bundle on Android. |
| `max_concurrent_torrents` | `0` | Keep libtorrent’s active download limit. The limit applies to queued torrents. |
| `resume_data`, `resume_save_interval` | `false`, `0` s | Persist resume state without peer addresses. Zero interval saves only on lifecycle events. |
| `close_redundant_connections` | `true` | Set false to retain seeds when all currently wanted pieces are present. |
| `min_reconnect_time`, `tracker_answer_timeout` | `60` s, `30` s | Peer reconnect delay and tracker response timeout |
| `peer_share_interval` | `0` s | Interval for additional per-peer accounting. Zero disables periodic sampling. |
| `share_when_finished` | `true` | When false, restrict finished torrent uploads to one byte per second and avoid connections solely for upload. |
| `tap_reopen_grace_ticks`, `reduced_upload_slots` | `2`, `2` | Ticks before a newly reopened upload can be restricted again, and peer slots in reduced gear |
| `read_timeout` | `30` s | Limit for receiving a complete HTTP request. Zero removes the limit. |
| `connection_timeout` | `0` s | Write timeout for the newest reader. Zero lets a paused client stay connected. |
| `stale_reader_timeout` | `0` s | Time allowed after a newer reader takes over. Zero disables expiry. |
| `startup_focus_timeout` | `30` s | Maximum duration of startup focus for a reader. |
| `wait_focus_after` | `0` s | After this delay without a new block, retry the piece a reader needs. Zero disables retries of this kind. |
| `piece_cache_bytes` | `16 MiB` | Cache for pieces read through libtorrent. The cache always retains at least the latest piece. |
| `listener_need_pieces`, `listener_need_deadline_ms` | `0`, `0` ms | Number and deadline of missing passenger pieces to request. Zero pieces disables the request. |
| `listener_lead_ms` | `30000` ms | How long a passenger can lead before the player’s first read |
| `urgent_horizon_ms`, `urgent_floor_bytes` | `0` ms, `2621440` bytes | Optional throughput-based deadline cap and its minimum byte window. Zero milliseconds disables the cap. |
| `log_to_system` | `false` | Android warnings and errors to logcat. Once enabled it remains active for the process lifetime. |

> [!NOTE]
> The HTTP endpoints bind to `127.0.0.1` by default. The peer session has its own network settings and can contact public peers and trackers. Configure the proxy before engine creation when isolation is required. Use a fresh cache database for local tests. See [network settings](../seekserve-core/src/session_manager.cpp) and [server boundaries](SECURITY.md).

## Streaming and seeking

```mermaid
sequenceDiagram
    participant App as Host app
    participant Engine as Engine
    participant HTTP as Range server
    participant Peer as libtorrent
    participant Player as mpv
    App->>Engine: Add source and choose file
    Engine->>HTTP: Register ByteSource
    Engine-->>App: Stream URL
    App->>Player: Open URL
    Player->>HTTP: GET with byte range
    HTTP->>Engine: Report reader position
    Engine->>Peer: Update piece deadlines
    alt Requested bytes already present
        HTTP->>HTTP: Read from disk or piece cache
    else Missing piece
        Peer-->>Engine: Piece complete
        Engine-->>HTTP: Wake waiting reader
    end
    HTTP-->>Player: 206 and selected file bytes
    Player->>HTTP: GET at new position after seek
    HTTP->>Engine: Give the newest reader priority
```

### HTTP ranges

Use the URL from `getStreamUrl` or `ss_get_stream_url` unchanged. Its path is `/stream/{torrentId}/{fileIndex}`. Range offsets are relative to the selected file. The end of an HTTP range is inclusive. A content length or range header describes this file, even when it shares a torrent piece with another file.

| Request or condition | Response |
|---|---|
| `HEAD` without range | `200` with content type, size and `Accept-Ranges: bytes` |
| `GET` without range | `200` and the full file |
| `Range: bytes=100-199`, `bytes=100-` or `bytes=-100` | `206` with `Content-Range` for a valid single range |
| Wrong or missing configured token | `403` |
| Unknown path or unavailable selection | `404` |
| Unsupported method | `405` |
| Malformed, inverted, out-of-bounds start or multipart range | `416` |
| Passenger’s first requested byte is missing | `503` with no body. Retry later. |

[HttpRangeServer](../seekserve-serve/src/http_range_server.cpp) handles one request per socket. It streams chunks up to 64 KiB, stopping at piece boundaries. For a normal player, missing pieces can leave the response open while the client stays connected. Completion notifications wake the reader. A new request for the same stream owns the playhead. If the default four connection slots are full, the server can reclaim the oldest superseded reader.

Append `&role=listener` to a tokenized URL for a passenger such as a subtitle reader. A passenger receives the available contiguous prefix and requests the remainder later. It does not move the playback position. Append `&need=1` only while playback depends on that passenger. With `listener_need_pieces` enabled, this can request missing pieces outside the player’s budget. See the [HTTP contract](HTTP_RANGE_SPEC.md) for response headers, MIME types and share behavior.

### Piece scheduling

[ByteSource](../seekserve-core/src/byte_source.cpp) maps the requested file offset and length to a bounded piece span. It can read consecutive pieces already resident at selection time together. For pieces arriving during playback, libtorrent may have the bytes before the file has been flushed. The reader can retrieve these through the [piece reader](../seekserve-core/src/piece_reader.cpp) and its [cache](../seekserve-core/src/piece_cache.cpp).

The [scheduler](../seekserve-core/src/streaming_scheduler.cpp) starts with a hot window of five pieces and a lookahead of twenty, subject to a budget of thirty deadlines. A jump greater than the hot window clears old deadlines and temporarily adds ten hot pieces for three seconds within the same budget. These values control scheduling. They do not predict frame latency.

| Mode | Default transition |
|---|---|
| `StreamingFirst` | Start here. Three consecutive ticks with an incomplete playhead piece switch to `DownloadAssist`. |
| `DownloadAssist` | Double lookahead within the budget. Six stalled ticks in this mode and a rate below 500,000 bytes/s trigger `DownloadFirst`. A contiguous 2 MiB with no current stall restores `StreamingFirst`. |
| `DownloadFirst` | Return to `DownloadAssist` when 2 MiB are contiguous. Mode changes reset the stall counter. |

Startup focus can prime initial deadlines at file selection and prioritize the tail of MP4, MOV and M4V files where an index may reside. The first player request sets the actual position. Use `ss_fetch_ends_ahead` for a known next file and monitor `ends_ahead_file` and `ends_ahead_left`. This consumes bandwidth before the user switches. Keep preparation time and transferred bytes in your report.

See the [scheduler policy](SCHEDULER_POLICY.md), [startup and recovery tests](benchmarks/recovery.md) and [streaming measurements](../README.md#streaming-performance).

### Storage and resume

The [offline cache](../seekserve-core/src/offline_cache.cpp) uses SQLite to track torrent sources, selected files, completion and access times. Quota enforcement evicts least-recently-used entries from the index. The underlying files remain on disk. A removed entry loses `offline_ready`. To delete downloaded data explicitly use the native or Dart removal call with the deletion flag.

With `resume_data` enabled, saved resume records include metadata and piece state without peer addresses. Restored torrents with resume records start paused. Otherwise the engine can restore a saved URI and start fetching again. Give each independent test a fresh database and save directory. See [storage policy](STORAGE_POLICY.md).

## WebTorrent

The standard presets and mobile scripts build without WebTorrent. It requires a full profile, [libdatachannel](../extern/libtorrent/) and OpenSSL. Its nested dependencies provide ICE, SCTP and logging. The host setup script initializes the required submodules when WebTorrent is enabled.

> [!WARNING]
> WebRTC traffic bypasses the SOCKS5 path. Keep WebTorrent compiled out when every peer connection must use that proxy.

```bash
SEEKSERVE_ENABLE_WEBTORRENT=ON ./setup.sh debug
SEEKSERVE_SLIM=OFF SEEKSERVE_ENABLE_WEBTORRENT=ON ./scripts/build-android.sh
```

For manual CMake configuration, use `-DSEEKSERVE_ENABLE_WEBTORRENT=ON` in a clean non-slim build after initializing the dependencies. For iOS, initialize the WebTorrent submodules first and pass the same environment variable to `build-ios.sh`. To return to a standard build use `OFF` and rebuild.

When compiled in, `enable_webtorrent` controls setup of the STUN endpoint `stun.l.google.com:19302`. The [session defaults](../seekserve-core/include/seekserve/config.hpp) initialize the flag to true. Use `extra_trackers` for approved WebSocket tracker URLs. The corresponding Dart arguments are `enableWebtorrent` and `extraTrackers`. Use the build setting when WebRTC must be excluded.

## Testing

### Offline native checks

Use a freshly built host profile. [test-offline.sh](../scripts/test-offline.sh) runs the unit binary, a filtered C API binary and selected local integration suites in a temporary working directory. Unfiltered CTest or the full C API suite can start DHT. Keep the same filters when running a profiler or sanitizer.

```bash
./scripts/test-offline.sh build/slim
python3 tests/test_demo_local.py build/slim/seekserve-demo/seekserve-demo -v
./scripts/benchmark-frames.sh
./scripts/benchmark-frames.sh --outage
```

The [CLI smoke test](../tests/test_demo_local.py) generates a local file, parses the returned URL, checks a range that crosses a piece boundary, verifies suffix reads and error responses, and stops with an incomplete HTTP request still connected. The [frame tests](../scripts/benchmark-frames.sh) require FFmpeg with `libx264`, `lavfi` and `framehash`. They generate synthetic video and compare decoded output against local references. `--outage` adds controlled interruptions. See the [recovery procedure](benchmarks/recovery.md#reproduction).

```bash
./setup.sh asan
./scripts/test-offline.sh build/asan
./setup.sh tsan
./scripts/test-offline.sh build/tsan
./scripts/check-native-leaks.sh build/slim
```

Use separate sanitizer builds. The last command requires macOS and an ordinary, uninstrumented build. The [C++ guide](OTTIMIZZAZIONI-CPP.md) covers ABI checks, linker flags, memory accounting and reproducibility.

### Flutter and FFI checks

```bash
set -e
for package in flutter_seekserve flutter_seekserve/example flutter_seekserve_ui flutter_seekserve_app; do
  (
    cd "$package"
    flutter pub get
    flutter analyze --no-pub
    flutter test --no-pub -r expanded
  )
done
```

On macOS and Linux, [native_events_test.dart](../flutter_seekserve/test/native_events_test.dart) builds a small C++17 fixture and launches the Dart probe in a separate process. The test checks buffer ownership, event parsing, callback registration errors, delayed deliveries and listener shutdown. A leaked listener prevents a normal process exit.

For a separate test against the real host library, resolve the plugin dependencies first. The [loopback probe](../flutter_seekserve/test/native/loopback.dart) creates a private torrent, an isolated database and a closed loopback SOCKS5 configuration. It checks the selected HTTP bytes, control and stream ports, metadata, pause and resume events, full-length v2 IDs and disposal with events still queued.

```bash
(
  cd flutter_seekserve
  libdir="$(cd ../build/slim/seekserve-capi && pwd)"
  case "$(uname -s)" in
    Darwin) lib="$libdir/libseekserve.dylib" ;;
    Linux)  lib="$libdir/libseekserve.so"
            export LD_LIBRARY_PATH="$libdir${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
    *) exit 1 ;;
  esac
  dart test/native/loopback.dart "$lib"
  dart test/native/prefetch.dart "$lib"
)
```

The [prefetch probe](../flutter_seekserve/test/native/prefetch.dart) uses private, piece-aligned files with different subsets of verified data. It tests disabled focus, partially available and complete files, repeated requests, changing the target, invalid file indices, missing metadata and disposal. It checks the original stream URL, response bytes and request count while prefetch is active.

On a Mac with Xcode, run `(cd flutter_seekserve && python3 test/native/ios_symbols.py)`. The [iOS link test](../flutter_seekserve/test/native/ios_symbols.py) builds a static archive with the [Objective-C trampoline](../flutter_seekserve/ios/Classes/seekserve_ffi_trampoline.m) and stub functions derived from the binding header. It links an unsigned arm64 image using `-ObjC` and `-dead_strip`, then compares the exported symbols with the names used by Dart. This checks symbol retention independently of XCFramework packaging and runtime playback.

<details>
<summary><strong>Regression record · December 26, 2026 · macOS arm64</strong></summary>

| Named check | Reproduced failure | Verified result |
|---|---|---|
| `FFI events release every native buffer and drain before listener shutdown` | Only the malformed synchronous response was freed. All 42 callback buffers remained allocated. Callback registration failure also left an engine alive. | All 43 allocations were freed in both JIT and AOT, including 32 native sends queued before disposal. The failed-registration case left zero engines. |
| `loopback.dart` with the slim host library | `addTorrent` returned 63 digits for a 64-digit v2 ID. | Ten AOT runs preserved all 64 digits. Each returned the requested bytes 3–9 and discarded 64 queued events on shutdown. |
| `prefetch.dart` with the slim host library | Two files with 32 KiB of 128 KiB verified had identical background progress. Only one had both ends. The Dart API could neither request the ends nor distinguish the two cases. | JIT and AOT reported zero missing pieces for the two outer pieces and two missing for the two central pieces. The original reader retained its three HTTP range requests. |
| `prefetch.dart` with out-of-range file indices | The 64-bit index `4294967297` wrapped to file 1 in the 32-bit C ABI, changing the reader or returning the wrong URL. | Dart rejects overflowing indices with `SS_ERR_NOT_FOUND` before passing them to native code. Selection, both wanted roles, URL lookup and prefetch preserve the active reader and target. |
| `ios_symbols.py` with iPhoneOS SDK 26.2 | The previous trampoline retained 12 of the 19 symbols in the updated binding set. | The linked arm64 test image exported all 19 symbols after dead stripping. |
| `DemoLocalFile.test_range_across_pieces_and_shutdown_with_pending_reader` | The CLI threw `std::bad_weak_ptr` during startup, before printing its URL. | Ten independent local-file processes served the expected bytes and stopped cleanly. The CLI now keeps the server under shared ownership and drains connection workers. |

The allocation counts come from the instrumented [C++ fixture](../flutter_seekserve/test/native/event_fixture.cpp). The real-engine run verifies behavior independently. These checks cover the macOS FFI path. They leave the static iOS framework, Android JNI teardown and public torrent mode unverified. For media output lifetimes, see the [player report](benchmarks/player.md#local-video-fork-and-resource-lifetime).

</details>

## Dependencies

| Component | Source and purpose |
|---|---|
| libtorrent | [Git submodule](../.gitmodules) and [ordered patches](../patches/libtorrent/) for file priorities, deadlines, request queues, prefetch, reconnect and shutdown |
| Boost | [vcpkg manifest](../vcpkg.json) for Asio, Beast, System and supporting libraries. Boost.JSON is included for WebTorrent. |
| BoringSSL | [Pinned overlay](../vcpkg-ports/boringssl/) for TLS and hashes in standard builds. Update the version and source checksum together. |
| OpenSSL and libdatachannel | Optional WebTorrent profile |
| SQLite | Standard SQLite or the [reduced SQLite port](../vcpkg-ports/seekserve-sqlite/) for slim builds |
| nlohmann/json and GoogleTest | Native JSON serialization and host tests |
| Dart FFI and ffigen | [Plugin manifest](../flutter_seekserve/pubspec.yaml) for native calls and generated bindings |
| media_kit and video output | [Core](../external/media_kit/media_kit/), [video](../external/media_kit/media_kit_video/) and [Android media build](../external/media_kit/media_kit_libs_android_video/) from the same commit |
| mpv and FFmpeg | [Player build](../scripts/media-build.sh), [codec selection](../scripts/media-codecs.sh) and [artifact audit](../scripts/media-audit.py) |
| path_provider | [App manifest](../flutter_seekserve_app/pubspec.yaml) for platform documents directories |

### Slim profile maintenance

[slim.cmake](../cmake/slim.cmake) uses `-Oz` in MinSizeRel, per-function and data sections, hidden visibility, disabled RTTI and LTO outside Debug. Android uses section garbage collection, safe identical-code folding, function merging, instruction outlining and packed relocations. The [export map](../seekserve-capi/exports.map) limits public symbols to the C interface.

The slim profile keeps v1, v2 and hybrid torrents, piece deadlines, SOCKS5, HTTPS trackers, web seeds, peer exchange, encrypted peers, DHT and uTP support. Runtime proxy settings can disable some transports. The profile omits WebRTC, I2P, HTTP proxies, port mapping, local peer discovery, certificate-based torrent peers, mutable torrents, super-seeding, share mode, predictive pieces, the pread backend and unused alerts. Test builds retain libtorrent logging needed by the suite.

When adding an alert handler, update the alert allowlist in [patch 0004](../patches/libtorrent/0004-leave-out-what-seekserve-does-not-use.patch). Before adding a query, check the [SQLite build options](../vcpkg-ports/seekserve-sqlite/portfile.cmake). Test the slim and diagnostic profiles and inspect the shipped binary. For the patch rationale and measured impact, see [streaming performance](../README.md#streaming-performance), [network recovery](benchmarks/recovery.md) and [player packaging](benchmarks/media-size.md).

### Licensing

SeekServe is proprietary software. Third-party components retain their own licenses. Review the [media distribution notes](benchmarks/media-size.md#compatibility-and-distribution) and the licenses shipped with each forked package before distribution.
