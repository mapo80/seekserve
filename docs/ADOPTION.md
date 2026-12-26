# Adopting SeekServe 0.6.0

**Start with the engine owner.** A Flutter application can own SeekServe through FFI. An Android app can instead keep a native service that already owns it. Both can show the same Flutter controls. A third option is to keep an existing player and consume the local HTTP URL.

[Build a sample](#1-build-the-reference-app) · [Migrate an app](#2-update-your-app) · [Android service](#3-keep-an-android-service) · [Player](#4-display-the-player) · [Startup](#5-make-playback-fast) · [Verify](#6-verify-the-shipped-build) · [iOS](#7-build-for-ios) · [Troubleshooting](#8-troubleshoot-and-roll-back)

> [!IMPORTANT]
> Use the official Flutter SDK. No custom Dart SDK or Flutter engine is required. The changes live in C++, the Dart packages and the native playback libraries in this repository. Fetch [v0.6.0](https://github.com/mapo80/seekserve/tree/v0.6.0) from `mapo80/seekserve`. A package version alone cannot select this fork.

| Your app today | Keep | Replace or add |
|---|---|---|
| 🟠 **Android service via JNI** | Your service, native bridge, queue, storage directory and session ownership | Replace the engine for each ABI. Forward its selected stream URL and status to the view. Add the player packages if you want the new UI. |
| 🟣 **Flutter controls the engine** | Official Flutter SDK, app navigation and app-owned storage | Update `flutter_seekserve`, build its native engine, and keep one `SeekServeClient` or `SsTorrentManager` above the player route. |
| 🟢 **You already use `SsVideoPlayer`** | The widget, its callbacks, current position, track choices and theme | Resolve the UI and all media packages together. Remove the old overlay and duplicate fullscreen controls. Rebuild the app. |
| 🔵 **You supply your own player** | The decoder, UI and transport controls | Replace the engine and request a fresh URL after selecting a file. The optional media fork is unnecessary for this path. |

```mermaid
flowchart TD
  A{"Who owns the session?"} -->|Android service| B["JNI bridge in your app"]
  A -->|Flutter| C["SeekServeClient or SsTorrentManager"]
  B --> D["One engine<br/>libseekserve.so"]
  C --> D
  D --> E["Select file and obtain the stream URL"]
  E --> F{"Which playback UI?"}
  F -->|SeekServe| G["SsVideoPlayer<br/>local media_kit packages"]
  F -->|Existing| H["Your HTTP Range player"]
  G --> I["Read video directly from the loopback server"]
  H --> I
  style D fill:#c6e7ff,stroke:#3674a8,color:#0a2842
  style G fill:#ffd69d,stroke:#c96621,color:#442008
  style H fill:#b4edda,stroke:#1d816c,color:#042820
```

## 1. Build the reference app

Use **Bash** and a clean checkout. The reference app uses the same local package layout as the plugin example. Start in the parent directory where you want the source and build outputs to live.

```bash
git clone --branch v0.6.0 --recurse-submodules https://github.com/mapo80/seekserve.git
cd seekserve
test "$(git rev-parse HEAD)" = "$(git rev-list -n 1 v0.6.0)"
```

| Build input | Reference environment |
|---|---|
| Flutter and Dart | Flutter 3.50.4 with Dart 3.14.4 for the Android build. Package tests also run on Flutter 3.38.9. The package constraint is Dart `^3.10.8`. |
| Android | SDK 36, Build Tools 36.0.0, NDK r28c `28.2.13676358`, minimum API 28 |
| Android build system | Gradle 9.5.0, AGP 9.3.1, JBR 21.0.8, Java target 17. See the [app settings](../flutter_seekserve_app/android/settings.gradle.kts) and [Gradle wrapper](../flutter_seekserve_app/android/gradle/wrapper/gradle-wrapper.properties). |
| Native tools | Xcode command line tools, CMake, Ninja, Bash, Python 3.11+, pkg-config, GNU Make, xz and NASM. The repository pins vcpkg, libtorrent and the media sources. |

```bash
export SEEKSERVE="$(git rev-parse --show-toplevel)"
cd "$SEEKSERVE"
git rev-parse HEAD
git submodule update --init --recursive
brew install cmake ninja pkgconf python make xz nasm

# Keep generated output on the same volume as the checkout.
export TMPDIR="$SEEKSERVE/build/tmp"
export GRADLE_USER_HOME="$SEEKSERVE/build/gradle"
export PUB_CACHE="$SEEKSERVE/build/pub-cache"
export SEEKSERVE_TOOLCHAIN_DIR="$SEEKSERVE/build/toolchain"
mkdir -p "$TMPDIR" "$GRADLE_USER_HOME" "$PUB_CACHE"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
flutter doctor -v
flutter --version

# Build just the ABI that this app will request.
export SEEKSERVE_ANDROID_ABIS=arm64-v8a
./scripts/build-flutter-natives.sh android
cd "$SEEKSERVE/flutter_seekserve_app"
flutter pub get
flutter build apk --release --target-platform android-arm64
```

Keep the tool variables in scope for the rest of the session. Set `ANDROID_HOME` to your installed Android SDK and select an installed Java 21 JDK if your environment needs it. On a constrained Mac, set `SEEKSERVE_JOBS=2` to reduce parallel native compilation. A first build downloads and verifies sources. The Gradle media build can take much longer than a cached rebuild. For another setup, see [building on a second Mac](SDK_REFERENCE.md#rebuild-on-another-mac).

The local engine wrapper stages `libseekserve.so` inside the Flutter plugin. Gradle builds `libmpv.so`, which contains FFmpeg, plus `libmediakitandroidhelper.so`. **The 3.31 MB arm64 engine excludes both media libraries.** Android Studio, Flutter and other dependencies contribute additional bytes. The sample uses a local debug signing key even in release mode. Use your own release signing configuration when shipping an app.

## 2. Update your app

### Local path dependencies

Assume `my_app/` and `seekserve/` are siblings. Merge these keys into your existing `pubspec.yaml`. Remove hosted versions and overrides for the same package names. Keep any unrelated application dependencies. This example includes the player on Android and iOS.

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

flutter:
  uses-material-design: true
```

- **FFI only** needs `flutter_seekserve` and its native artifact. It has no player dependency.
- **Video output** resolves `media_kit_video` through `flutter_seekserve_ui`. If the app imports it directly, add its sibling path `../seekserve/external/media_kit/media_kit_video`. Omit the iOS library for Android-only applications.
- **Hosted or custom media_kit users** should check direct calls to APIs removed from this native fork, including web playback, screenshots, in-memory media and the package's original controls. Use the [fork inventory](../external/media_kit/README.md) to review the removed paths. Do not mix the hosted Android Java plugin with this fork's JNI helper.
- **App configuration** needs Android Internet permission, hardware acceleration and API 28 or newer. Compare the [manifest](../flutter_seekserve_app/android/app/src/main/AndroidManifest.xml) and [ABI filters](../flutter_seekserve_app/android/app/build.gradle.kts). Ensure the app's network policy allows its own loopback stream. There is no need to change the policy for unrelated hosts to test a loopback URL.

### A Git revision in CI

Use the [complete Git block and pinning command](benchmarks/consumers.md#git-integration). For a manual install, replace all four `FULL_COMMIT_SHA` placeholders with the full 40-character commit printed by `git -C "$SEEKSERVE" rev-list -n 1 v0.6.0`. Keep the tag for cloning. Pub rejected the tag name as a dependency ref because it resolved the relative media dependency to a commit ID and treated the two refs as different sources. The tag object's own hash also differs from the commit ID.

Run `flutter pub get`, verify the same `resolved-ref` for all five packages and commit the **app's** lockfile. Review any existing dependency on hosted `media_kit` in another plugin. An override can hide a source conflict without making the two playback APIs compatible.

**Git does not carry the generated engine.** Build it from a separate checkout at that same commit. For an Android app consuming the plugin from Git, stage the engine once in the app if the service or plugin does not already provide it. Export the same toolchain directory in both steps so that Gradle can find a downloaded NDK even when Pub installs the media packages under another path.

```bash
# SEEKSERVE points at the matching source checkout. APP is your application.
export SEEKSERVE_TOOLCHAIN_DIR="$SEEKSERVE/build/toolchain"
(cd "$SEEKSERVE" && SEEKSERVE_ANDROID_ABIS=arm64-v8a ./scripts/build-android.sh)
mkdir -p "$APP/android/app/src/main/jniLibs/arm64-v8a"
cp "$SEEKSERVE/build/android-arm64-v8a/stripped/libseekserve.so" \
   "$APP/android/app/src/main/jniLibs/arm64-v8a/"
cd "$APP"
flutter pub get
flutter build apk --release --target-platform android-arm64
```

Never stage the engine twice in the same ABI. A local path consumer that ran `build-flutter-natives.sh android` already has it in the plugin. For a service that supplies the library, keep that single packaging path. Avoid manual edits to Pub's cached packages.

| Android ABI | Flutter target | Staged engine directory under `jniLibs/` |
|---|---|---|
| 64-bit ARM | `android-arm64` | `arm64-v8a/` |
| 64-bit x86 | `android-x64` | `x86_64/` |

The **engine requires a 64-bit target**. The media build can also produce a 32-bit ARM player for other uses. That player alone cannot run the full SDK on a 32-bit device.

For several ABIs, pass a **space-separated** list to `SEEKSERVE_ANDROID_ABIS` and the matching **comma-separated** list to Flutter's `--target-platform`. Every advertised ABI needs its own engine, decoder, helper, app code and Flutter runtime. See the [packaging regression](benchmarks/consumers.md#android-packaging) for an example where a transitive JNI dependency accidentally advertised two additional ABIs.

## 3. Keep an Android service

### Existing Android service and Flutter app

The [historical Obsidian Eclipse notes](../RESUME.md) describe a service that already owns the engine, a Flutter application and a local `plugins/torrent_streaming` package. Use the checklist below when your current tree follows that layout. The app itself lives in a separate repository.

1. In the app and any local plugin that imports SeekServe, update the Git URL **and** revision together. Resolve every package from this checkout, including the three media packages when using the player. A ref that exists only on one fork cannot be fetched from another.
2. Keep the existing foreground service, JNI bridge and session. Build the matching `libseekserve.so` for each ABI the app ships. For an arm64-only service, use the [arm64 staging steps](#a-git-revision-in-ci). If the app already tracks `.seekserve_build_commit`, update it to the full SDK commit that produced the staged file.
3. Keep one `SsVideoPlayer` if the app already uses it. Otherwise mount it at the existing playback route to adopt the new controls. Remove duplicate transport overlays. Preserve the route's back action, fullscreen transitions, localized strings, progress persistence and audio/subtitle selections. The engine by itself cannot change an app-owned screen.
4. Apply the startup settings to the **service** that creates the session. If the service exposes next-episode preparation, request it using the native operation in [section 5](#5-make-playback-fast). The Dart example is for applications that own the engine through FFI.
5. Run the existing app tests and [check the signed APK](#6-verify-the-shipped-build). Confirm that starting a second episode preserves the download session, leaving the route stops video output and reopening resumes at the stored position.

This is the migration path for an app that already uses a JNI bridge. The bridge and the foreground service are app responsibilities. SeekServe exposes [C functions](../seekserve-capi/include/seekserve_c.h). It does not supply an Android service class.

1. Build `libseekserve.so` for every ABI the app advertises. Replace the old copy through the existing packaging path. Compile the bridge against the [matching C header](../seekserve-capi/include/seekserve_c.h).
2. Keep the existing engine instance alive across screens and episodes. Initialize it on a worker with writable storage, the app's cache database path, its network policy and a fresh session token. Preserve the existing storage layout when upgrading.
3. Call `ss_start_server` once. Its output is the **control** port. The stream can use a separate port. Call `ss_add_torrent` for a local torrent file or magnet. When both are available, `ss_add_torrent_with_file` can supply matching metadata without a metadata round trip.
4. Wait for metadata, then call `ss_list_files`. Use the actual file index. Pass the selected stream URL to Dart as an opaque value. Preserve its query string. Use the returned URL after each new selection or server restart.
5. Forward status and playback actions to the screen. Keep video bytes on the native HTTP path. A JNI service already owning this download does not need another `SeekServeClient` on the Dart side.

Here is the C portion of a JNI selection handler. The caller must copy the returned string into its own language and then call `ss_free_string` on success.

```c
#include <stddef.h>
#include "seekserve_c.h"

ss_error_t select_for_playback(SeekServeEngine *engine,
                               const char *torrent_id,
                               int32_t file_index,
                               char **out_url) {
    if (!out_url) return SS_ERR_INVALID_ARG;
    *out_url = NULL;
    ss_error_t err = ss_select_file(engine, torrent_id, file_index);
    if (err != SS_OK) return err;
    return ss_get_stream_url(engine, torrent_id, file_index, out_url);
}
```

| Boundary | Required handling |
|---|---|
| Engine and errors | Check creation for null and every C return code against `SS_OK`. Wait for metadata after `SS_ERR_METADATA_PENDING`. Surface invalid indexes and I/O failures. |
| IDs and strings | Reserve 65 bytes for the longest hex ID and its terminator. Copy C response strings and release them once with `ss_free_string`. |
| Events | Register one callback before adding work. It may run on a worker thread. Copy the event into owned memory before dispatching it elsewhere. Release the original native payload. |
| File switch | `ss_select_file` selects a single fresh reader. If an independent background download must remain active, use `ss_set_wanted_files` with both indexes. Changing only the background file preserves the active reader. |
| Shutdown | Close playback, cancel application subscriptions, unregister the callback and destroy the engine once. Wait for queued events owned by the bridge. Do this outside UI rendering. |

See the [C API reference](SDK_REFERENCE.md#c-api), [HTTP contract](HTTP_RANGE_SPEC.md) and [REST API](SDK_REFERENCE.md#rest-control-api) for the other entry points. The packaged demo and plugin example use Dart FFI. They do not prove which revision a separate production app has installed.

## 4. Display the player

Initialize media_kit once before `runApp`. Use the player inside a widget tree that supplies navigation and directionality. The example uses teal to demonstrate that the accent is host-controlled. Omit the theme wrapper to inherit the parent theme.

```dart
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';
import 'package:media_kit/media_kit.dart';

void startApplication(Widget application) {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(application);
}

Widget playback(BuildContext context, String url, String title) {
  return SsTheme(
    data: SsTheme.of(context).copyWith(primary: const Color(0xFF54E5D6)),
    child: SsVideoPlayer(
      streamUrl: url,
      title: title,
      showStreamUrl: false,
      pauseInBackground: true,
      onBack: () => Navigator.of(context).maybePop(),
    ),
  );
}
```

| Default accent | Host-supplied accent |
|---|---|
| ![Default amber Flutter player](player/landscape.png) | ![Teal Flutter player](player/custom.png) |

- **Flutter-owned engine**. Follow the [complete Dart session example](SDK_REFERENCE.md#dart-client) or use [the manager in the sample app](../flutter_seekserve_app/lib/main.dart). Keep the client alive until the playback route closes. An app with a persistent queue should keep it above that route.
- **Service-owned engine**. Pass the URL received from the service directly to `playback`. Pass optional `torrentStatus` updates to `SsVideoPlayer` for download progress. Use the existing service for all download commands.
- **Controls**. One player supplies transport, jumps, fine seeking, tracks, volume, retry and buffering UI. Preserve its widget identity when toggling fullscreen. Bind `isFullscreen` and `onFullscreenToggle` to your route. Avoid calling the engine on every drag tick. See the [actual player screen](../flutter_seekserve_app/lib/screens/player_screen.dart).
- **Resume and tracks**. Pass `initialPosition`, persist progress using `onPosition`, and handle `onCompleted`. The [player responsibilities table](SDK_REFERENCE.md#player-and-host-responsibilities) covers external subtitles, holds and track callbacks.
- **Failure handling**. Use `onError` and `onBufferingChanged`. Redact stream URLs from diagnostics. `showStreamUrl: false` hides the address in the player. It does not redact logs produced by your application or service.

### Subtitle rendering

**Subtitle size is built into `SsVideoPlayer`.** Open **Subtitles → Text size** or **Audio and subtitles → Text size**. The preview stays visible between cues. Drag the rail or use the two buttons to choose 75–200% in 5% steps. **Reset** returns to 100%. The system text scaler is applied once. The same choice follows a change of language or a switch to an app translation.

| Selection | Source and timing | Who draws it |
|---|---|---|
| Embedded text or an external subtitle URI | mpv emits the active cue through `player.stream.subtitle`. | The [SeekServe overlay](../flutter_seekserve_ui/lib/src/player/ss_player_overlay.dart) draws Flutter text near the bottom of the picture. An empty cue creates no text widget. |
| An app-provided choice, such as a translation | Supply `extraSubtitles`, handle `onExtraSubtitleSelected` and set `selectedExtraSubtitleId`. Use [SsSubtitleHost](../flutter_seekserve_ui/lib/src/player/ss_extra_subtitles.dart) for source and timing. | Pass a line to `host.showLine(text)` and clear it with `host.showLine(null)`. The [same Flutter text widget](../flutter_seekserve_ui/lib/src/player/ss_subtitle_text.dart) draws that line. The selected ID suppresses the standard cue during gaps. |
| Return to a standard track | Stop listening to the old source, clear its line, clear the custom ID and select the desired track. | The overlay resumes the standard cue. A custom widget painted separately by the host is responsible for its own scaling. |

**Match the app language.** The size editor follows the Flutter locale resolved by the host. It supports Italian and falls back to English. Include the desired locale in the app's `supportedLocales` and configure its localization delegates. Set the host labels separately through `SsVideoPlayer(strings: const SsStrings(subtitles: 'Sottotitoli', subtitlesOff: 'No'), …)`. A translated track name alone does not set the language of the editor. The [Italian widget test](../flutter_seekserve_ui/test/player_view_test.dart) exercises both settings.

The default setting belongs to the mounted player. To keep it across routes, hold one notifier in the profile or app state **above** the player route. Pass a factor such as `1.25` for 125%. Creating it inside `build` would lose the viewer's choice. The host owns the notifier and disposes it when that profile closes.

```dart
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';

class ViewerPreferences {
  ViewerPreferences(double savedFactor)
      : subtitles = ValueNotifier<double>(savedFactor);

  final ValueNotifier<double> subtitles;

  Widget player(String url) => SsVideoPlayer(
        streamUrl: url,
        showStreamUrl: false,
        subtitleScale: subtitles,
      );

  void dispose() => subtitles.dispose();
}
```

For restart persistence, initialize this object from the active profile's saved factor or `1.0`. Observe `subtitles` in the app, coalesce rapid changes and flush the last value when leaving. Use one instance per viewer. The [reference app](../flutter_seekserve_app/lib/) saves the setting on this device. The [plugin example](../flutter_seekserve/example/lib/) shares it in memory. An app using its own preference store only needs to pass the notifier. No new database table, platform channel, SDK permission or storage dependency is required.

SeekServe serves bytes. The local Flutter layer operates independently of remote receiver remuxing. The [standalone video widget](../external/media_kit/media_kit_video/lib/src/subtitle/subtitle_view.dart) still has its own subtitle view. [SsVideoPlayer](../flutter_seekserve_ui/lib/src/player/ss_player_view.dart) disables that view to avoid a second copy of the same line.

The [default player configuration](../external/media_kit/media_kit/lib/src/player/platform_player.dart) sets `libass` to `false`. The Android media binary includes libass, but the normal widget uses text cues. Do not rely on reproduction of complex ASS positioning, karaoke effects or bitmap subtitle tracks in this path. Test each format and language in the app. A subtitle already burned into the video belongs to the image.

The [Flutter texture test](../external/media_kit/media_kit_video/test/texture_test.dart) checks multiline text, empty cues, controller replacement and subscription removal. [Host tests](../flutter_seekserve_ui/test/extra_subtitles_test.dart) cover selection and timing. These use controlled events and do not certify every decoder or subtitle format.

## 5. Make playback fast

**Measure the workload you actually ship.** Selection, first byte, decoder callback and composed pixels are different events. For a service controlling the engine through the native API, the benchmark used the following fragment. Merge it with the app's existing settings. Keep the app's own tracker, proxy, storage and authentication choices.

```json
{
  "startup_focus_bytes": 1048576,
  "urgent_horizon_ms": 3000,
  "urgent_floor_bytes": 524288,
  "close_redundant_connections": false
}
```

| Situation | What the host should do | Trade-off |
|---|---|---|
| Cold magnet | Supply matching local metadata when available. Start the engine before the user opens a playback route. | A remote-only magnet still depends on discovery and metadata availability. |
| Known next episode | While the current file plays, call `ss_fetch_ends_ahead(engine, id, next_index)` for another file in the same torrent. Require matching `ends_ahead_file` and `ends_ahead_left == 0` in status before counting it as prepared. | A nonzero startup focus is required. The setting fetches both edges, consumes bandwidth and may fetch an episode the user skips. |
| Jump within a video | Seek the existing player and let it issue a new HTTP range. Commit a timeline drag once on release. | A missing piece still needs a peer, transfer and verification. |
| Unstable link | Keep the engine and active reader alive. Test complete interruption, recovery and jumps during interruption. | The lab outage keeps the connection. Peer disappearance may require discovery and reconnection. |
| Screen close | Release the player. Leave the download engine running only if the app still owns an active session. | Retaining connections across file changes uses additional sockets. |

The default startup focus is zero. The [configuration table](SDK_REFERENCE.md#configuration) distinguishes JSON keys accepted by the native engine from the Dart constructor's supported arguments. The prefetch figures describe an operation completed **before** the tap. Report the preparation time and the tap time separately. For a file already on disk, measure local seeking independently from remote seeking.

### Prepare an episode from Dart

Set `startupFocusBytes: 1048576` in the `SeekServeConfig` used to create the **existing** client. Once metadata is available, choose the next index from `listFiles(torrentId)` for that same torrent. Call `prepareEpisode` once when the choice is known. Evaluate `isPrepared` during your usual status refresh.

```dart
import 'package:flutter_seekserve/seekserve.dart';

void prepareEpisode(SeekServeClient client, String torrentId, int nextFileIndex) {
  client.fetchEndsAhead(torrentId, nextFileIndex);
}

bool isPrepared(SeekServeClient client, String torrentId, int nextFileIndex) {
  final status = client.getStatus(torrentId);
  return status.endsAheadFile == nextFileIndex && status.endsAheadLeft == 0;
}
```

Keep the current reader selected until the user switches. A successful request alone cannot establish readiness. Two files at the same download percentage can have different pieces available. On a tap, call `selectFile` and `getStreamUrl` immediately, even if preparation is incomplete. Missing fields mean there is no confirmed result for that target. See the [complete configuration and readiness checks](SDK_REFERENCE.md#prefetch-the-next-file).

## 6. Verify the shipped build

Use the app directory as the first argument. The checker reads the resolved Flutter package graph, plugin registration and release APK. It expects the **full engine and player** in one APK. Each supplied engine identifies its ABI through the ELF header. Supply an additional engine argument for each additional ABI in a universal build.

```bash
cd "$APP"
apk=build/app/outputs/flutter-apk/app-release.apk
python3 "$SEEKSERVE/scripts/check-flutter-consumer.py" . "$apk" \
  "$SEEKSERVE/build/android-arm64-v8a/stripped/libseekserve.so"
tools="$ANDROID_HOME/build-tools/36.0.0"
"$tools/apksigner" verify "$apk"
"$tools/zipalign" -c -P 16 4 "$apk"
"$tools/aapt" dump badging "$apk" | grep -E 'sdkVersion|native-code'
```

The [checker](../scripts/check-flutter-consumer.py) rejects missing, stale or mixed paths, an omitted helper, an unrequested ABI and an engine that differs from the supplied file. It prints each required library's byte length and SHA-256. It does not validate app signing or prove the origin of a supplied binary. Keep the revision and the binary digests in your build log.

For a service-only APK, run [the native checker](../scripts/check-android-lib.sh) on the stripped engine and inspect the app's own packaging. This example verifies that the application actually shipped that engine.

```bash
(
  cd "$SEEKSERVE" || exit 1
  source scripts/android-toolchain.sh
  NDK_BIN="$NDK_BIN" ./scripts/check-android-lib.sh build/android-arm64-v8a/stripped/libseekserve.so
)
unzip -p "$APP/$apk" lib/arm64-v8a/libseekserve.so | \
  cmp - "$SEEKSERVE/build/android-arm64-v8a/stripped/libseekserve.so"
```

### Before rollout

- [ ] Resolve Flutter from a clean checkout and build in a directory with spaces. Record `git rev-parse HEAD`, `flutter --version`, toolchain versions and ABI list.
- [ ] Verify a selected file through the app's own loopback client. Confirm that `HEAD` identifies the file and a bounded range returns `206` with the requested bytes. Test cancellation, an invalid range and a second file selection.
- [ ] Play fast-start MP4, tail-index MP4 and MKV with a cold cache. Measure prepared playback separately. Verify a nonzero resume position and several forward and backward jumps against known frames.
- [ ] Simulate a complete interruption and recovery. Confirm that a cached range stays available. Separate time without connectivity from recovery time.
- [ ] Check the accent on controls, the progress indicator, an open menu and the retry state. Try pause, resume, rotation, route exit, volume, subtitles and changing audio tracks.
- [ ] Measure continuous drag and fine seeking on a release build. Save frame timings and actual presentation intervals. A 24 fps video does not cap the control layer at 24 fps.
- [ ] Repeat open, seek and dispose. Look for descriptors, listeners, sessions or threads that keep accumulating after the cooldown. Also test shutdown while the torrent is being removed.
- [ ] Archive the release-specific source, notices and native relinking materials from the [media distribution checklist](benchmarks/media-size.md#compatibility-and-distribution). Keep a known-good previous app and engine pair for rollback.

The [offline regression suite](SDK_REFERENCE.md#offline-native-checks), [network experiments](benchmarks/recovery.md) and [headless Android lab](../tests/android_visible/README.md) include repeatable commands. Use representative target devices for release qualification. The development results in this repository were collected under the conditions recorded in each report.

## 7. Build for iOS

The media fork keeps the native Apple video output. The iOS decoder package remains `media_kit_libs_ios_video` from pub.dev. Install Xcode, CocoaPods and vcpkg with the iOS triplets. For a local checkout, run the following commands on macOS.

```bash
cd "$SEEKSERVE"
./scripts/build-flutter-natives.sh ios
cd "$APP"
flutter pub get
flutter build ios --release --no-codesign
```

The engine build creates an arm64 device and arm64 simulator XCFramework with an iOS 15.0 deployment target. For a Git consumer, generated XCFrameworks are absent from the source commit. Use a staged local checkout as the plugin source for the Apple build, or arrange the matching framework in the app's own native build. Check the [podspec](../flutter_seekserve/ios/flutter_seekserve.podspec), link the engine once, and verify C symbol visibility in the final linked application. Use your Apple signing setup for distribution. Read the [iOS limitations](SDK_REFERENCE.md#ios). The Android frame timings and binary sizes do not transfer to iOS.

## 8. Troubleshoot and roll back

| Symptom | First check | Correction |
|---|---|---|
| Pub rejects the version graph | Hosted and Git/path copies of the same package | Pin one checkout for the five packages. Review `pubspec.lock` and regenerate plugin registration with `flutter pub get`. |
| `libseekserve.so` is missing or an export cannot load | ABI, checkout and packaged engine hash | Stage the matching stripped binary in exactly one location and rebuild the APK. |
| Decoder initialization fails or playback stays black | Actual packaged `libmpv.so`, helper and Java implementation | Rebuild the matched trio. Confirm visible pixels with the frame lab. A callback alone is insufficient. |
| A stream returns `404` immediately | File selection and port | Wait for successful selection and call `ss_get_stream_url`. Never construct the URL from the control port. |
| Playback stops when the route appears | Client lifetime | Keep the engine alive until the media reader closes. Keep the route's player identity stable. |
| A prepared title still waits | File index, startup focus, missing edge pieces | Match the current prefetch target and its remaining piece count. Overall download percentage cannot establish edge availability. |
| A cold magnet waits on the network | Metadata, known peers, transport and proxy | Verify discovery separately. Test the identical file with matching local metadata and a reachable peer. |
| An Android release advertises an extra ABI | Every `lib/<abi>/*.so` directory in the final APK | Align Flutter targets, staged engines and native transitive dependencies. Run the package checker again. |
| Icons are missing or an old overlay remains | Host font settings and custom controls | Enable Material icon glyphs. Remove the previous overlay when adopting `SsVideoPlayer`. |

For a rollback, restore the app's previous dependency lock, engine, media libraries and UI together. Keep the app's user data and storage paths intact. Exercise the same cold, resume and shutdown checks before returning the app to users.
