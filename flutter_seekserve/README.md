# flutter_seekserve

Dart bindings to the SeekServe engine: an FFI plugin over its C API (`seekserve_c.h`), with the models of what the engine says as JSON. The engine itself is described in the [README of the repository](../README.md) and in [docs/C_API.md](../docs/C_API.md).

## What it gives

| | |
|---|---|
| `SeekServeClient` | One engine: start and stop the servers, add, pause, resume and remove torrents, list and select files, the stream URL, the status, the proxy, and the events as a `Stream<SeekServeEvent>` |
| `TorrentStatus`, `FileInfo`, `StreamReads`, `WaitPiece` | The engine's JSON, read field by field: a key an older library does not send is null |
| `SeekServeConfig` | The keys of `ss_engine_create` used by a Flutter app; the engine reads more of them |
| `SeekServeException` | An error code of the C API, with its message |

```dart
import 'package:flutter_seekserve/seekserve.dart';

final client = SeekServeClient(config: SeekServeConfig(savePath: folder));
client.startServer();
final id = client.addTorrent(magnet);
client.events.listen((event) { /* MetadataReceived, FileCompleted, ... */ });
// once the metadata are there
client.selectFile(id, 0);
final url = client.getStreamUrl(id, 0);
// at the end
client.dispose();
```

Every call goes into native code on the isolate that makes it: they are short, except the creation and the end of the engine.

The client does not cover the whole C API: the start outside the download queue, the recheck, the trackers taken away, the ends of the next file fetched ahead, the shares for a TV and the upload gear have no method here. The Android app that uses SeekServe runs the engine in a service of its own, through JNI, and takes from this package its models.

## Native library

The libraries are not in the repository. From its root:

```bash
./scripts/build-flutter-natives.sh
```

It puts `libseekserve.so` in `android/src/main/jniLibs/` and the XCFramework in `ios/Frameworks/`. The bindings come from `native_header/seekserve_c.h`, a copy of the engine's header made by hand: today it is older, and lacks the functions named above. To bind a new one, copy the header there and generate them again:

```bash
dart run ffigen --config ffigen.yaml
```

## Tests

```bash
flutter test
```

Only the models: nothing native is loaded, nothing goes on the network.
