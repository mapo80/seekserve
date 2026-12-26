# flutter_seekserve

**Dart FFI bindings for the SeekServe engine.** One `SeekServeClient` owns a native engine, the local HTTP server and a stream of typed events. The [player UI](../flutter_seekserve_ui/) and [media libraries](../external/media_kit/) are separate packages. An app with an existing Android service can keep its JNI integration and use the Dart models without starting a second engine.

[SDK reference](../docs/SDK_REFERENCE.md#flutter-plugin) · [C API](../docs/C_API.md) · [Flutter app integration](../docs/benchmarks/consumers.md#git-integration) · [Performance tests](../README.md#streaming-performance)

| Interface | Responsibility |
|---|---|
| `SeekServeClient` | Manage torrents, select a file, prepare the next file, get a stream URL, observe status and control the proxy |
| `TorrentStatus`, `FileInfo`, `StreamReads`, `WaitPiece` | Parse engine responses with optional fields for data the engine did not supply |
| `SeekServeConfig` | Configure the save path, ports, token and other supported engine settings |
| `SeekServeException` | Report the native error code and message |

## Open a file

Register for metadata before calling `addTorrent`. Choose the file from `listFiles`. Keep the engine alive until playback finishes. The [complete example](../docs/SDK_REFERENCE.md#flutter-plugin) includes the metadata wait and disposal.

```dart
import 'package:flutter_seekserve/seekserve.dart';

final client = SeekServeClient(config: SeekServeConfig(savePath: folder));
client.startServer();
final subscription = client.events.listen(onEngineEvent);
final id = client.addTorrent(source);

// Run after metadata is available and the user has selected an index.
client.selectFile(id, index);
final url = client.getStreamUrl(id, index);

// After the player has released the stream.
await subscription.cancel();
client.dispose();
```

Calls into the native library run on the calling isolate. Engine startup and shutdown can take longer than a frame. Avoid them in widget builds and gesture handlers. The client preserves all 64 hexadecimal digits of v2 IDs. Shutdown stops new callbacks, frees queued native messages and closes the Dart listener after the queue drains.

The [native integration](../docs/SDK_REFERENCE.md#c-api) also supports pairing a magnet with local metadata, rechecking files, TV shares and upload scheduling.

## Prepare the next episode

If the next file is known, set `startupFocusBytes` on the existing client's configuration at creation time. For example, `SeekServeConfig(savePath: folder, startupFocusBytes: 1024 * 1024)` requests 1 MiB per end. A positive value also prioritizes startup and distant seeks on the active stream. The default is zero, which disables both behaviors.

```dart
import 'package:flutter_seekserve/seekserve.dart';

// After metadata arrives, while another file in the same torrent plays.
void prepareNext(SeekServeClient client, String id, int nextIndex) {
  client.fetchEndsAhead(id, nextIndex);
}

// Check in the app's regular status update.
bool bothEndsReady(SeekServeClient client, String id, int nextIndex) {
  final status = client.getStatus(id);
  return status.endsAheadFile == nextIndex && status.endsAheadLeft == 0;
}
```

The current reader stays open. Missing status fields mean readiness is unknown. A zero count for the matching file means the pieces covering both ends are present. The middle may still need downloading. To download the entire file in the background, use `setWantedFiles(id, readerFile: current, backgroundFile: nextIndex)`. See [prefetch behavior and limits](../docs/SDK_REFERENCE.md#prefetch-the-next-file).

## Build the engine

From the repository root, run `./scripts/build-flutter-natives.sh android` for Android or `./scripts/build-flutter-natives.sh ios` for iOS. The Android output belongs under `android/src/main/jniLibs/` and the XCFramework under `ios/Frameworks/`. Native outputs are generated locally. See the [toolchain and build instructions](../README.md#build-on-another-mac).

`native_header/seekserve_c.h` is the binding input for this subset. To change it, review the exported signatures against the engine header and regenerate the bindings with `dart run ffigen --config ffigen.yaml`. Verify all consuming apps against the same revision.

## Test

```bash
flutter pub get
flutter test
```

The suite includes model checks and a [native event test](test/native_events_test.dart) that compiles a C++17 fixture and runs it in a separate Dart VM. It checks worker-thread callbacks, invalid JSON, initialization failure, queued buffers and shutdown. Tests use local data. Run the [real engine loopback fixture](test/native/loopback.dart) as well after building the host shared library.

```bash
# From this package, on macOS with the slim host build.
dart run test/native/loopback.dart "$PWD/../build/slim/seekserve-capi/libseekserve.dylib"
dart run test/native/prefetch.dart "$PWD/../build/slim/seekserve-capi/libseekserve.dylib"
```

The first fixture verifies metadata, byte ranges, events and a v2 identifier. The [prefetch fixture](test/native/prefetch.dart) compares files at identical download progress with different pieces present. It checks status, native errors and continued HTTP reads on the original URL. Both fixtures use private synthetic data and a closed loopback proxy. The [Android lab](../tests/android_visible/README.md) measures playback through a separate release APK.

On a Mac with Xcode, run `python3 test/native/ios_symbols.py`. This [link test](test/native/ios_symbols.py) builds an unsigned arm64 iOS image with stub functions and verifies every generated FFI symbol survives dead stripping. It requires neither an XCFramework nor a simulator.
