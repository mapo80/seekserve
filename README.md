<p align="center">
  <img src="docs/images/seekserve.svg" alt="SeekServe · Native streaming engine and Flutter player" width="100%">
</p>

<p align="center">
  <a href="docs/ADOPTION.md"><strong>Adopt the SDK</strong></a> ·
  <a href="#quick-start"><strong>Quick start</strong></a> ·
  <a href="#the-flutter-player"><strong>Player</strong></a> ·
  <a href="#streaming-performance"><strong>Measurements</strong></a> ·
  <a href="#architecture"><strong>Architecture</strong></a> ·
  <a href="#build-on-another-mac"><strong>Build</strong></a> ·
  <a href="docs/SDK_REFERENCE.md"><strong>SDK reference</strong></a>
</p>

**Play a selected file while its pieces are still arriving.** SeekServe is a C++17 engine that turns a torrent file into a local, seekable HTTP stream. The player can jump to a different scene without downloading the whole film. Your app controls the queue, the network policy and the lifetime of the engine.

🟠 **[v0.6.0](https://github.com/mapo80/seekserve/tree/v0.6.0)** · [Changes since 0.5.7](CHANGELOG.md) · [Move your app to 0.6.0](docs/ADOPTION.md) · [Verify the APK](docs/ADOPTION.md#6-verify-the-shipped-build)

| 🟠 Start | 🟢 Seek | 🔵 Recover | 🟣 Package |
|:---:|:---:|:---:|:---:|
| **512–663 ms** | **51 ms** | **141 ms** | **3.31 MB** |
| First decoded frame, cold | Accurate FFmpeg seek on disk | Missing HTTP range after recovery | Stripped arm64 engine |

The first three figures are **host medians** on synthetic media over loopback. Startup spans three container layouts. Recovery starts when full bandwidth returns. The Android player and its codecs ship separately. [Read the test conditions](#streaming-performance) before comparing these figures with a phone.

## The Flutter player

[Interaction and visual guidelines](docs/design/guidelines.md) · [Subtitle research](docs/design/subtitles.md) · [How to integrate the controls](docs/ADOPTION.md#4-display-the-player)

![SeekServe playing Beyond the Tide in landscape. A high-contrast play button sits between two ten-second jumps above an amber timeline.](docs/player/landscape.png)

<table>
<tr>
  <td width="33%"><img src="docs/player/portrait.png" alt="Portrait player with thumb-reachable playback controls"></td>
  <td width="33%"><img src="docs/player/fine-seek.png" alt="Fine seeking eight seconds ahead, with the destination above the finger"></td>
  <td width="33%"><img src="docs/player/tracks.png" alt="Audio and subtitle sheet with selected and unavailable options"></td>
</tr>
<tr>
  <td><strong>One hand</strong><br>Large, separated controls stay within reach.</td>
  <td><strong>Fine seeking</strong><br>Lift above the rail for smaller steps. Release to seek once.</td>
  <td><strong>Track selection</strong><br>Choose a language without losing the current scene.</td>
</tr>
</table>

These are **Flutter renders of the production controls** using [a fixed test image](docs/design/scene.md) and controlled player state. The portrait fixture crops the still. Live playback fits the video inside the available space. The image is absent from the player package. The [buffering view](docs/player/buffering.png), [design study](docs/design/README.md) and [render test](flutter_seekserve_ui/test/player_scene_test.dart) document the other states, the user feedback behind them and how to reproduce the captures.

### Interaction

- **Tap the picture** to reveal or hide controls, including while paused. The central 64 dp button and 48 dp touch targets leave space for the picture.
- **Jump ten seconds** with either side button or double-tap. Drag the timeline to preview locally. Lifting a finger at least 44 dp above the rail switches to fine steps when that improves resolution.
- **Pick up the playhead without a jump.** A test on a 108-minute film starts five logical pixels away from the thumb. The old interaction moved nearly 146 seconds. The new one stays anchored until the finger moves.
- **Change audio, volume or subtitles** in the sheet. Unavailable options stay visible and disabled. A host can supply external tracks, waits, actions, translations and fullscreen behavior.

### Read at your own size

Open **Subtitles → Text size** and watch the sample line change as you drag. Use **A−** or **A+** for 5% steps, from **75% to 200%**, or choose **Reset** for 100%. The sample stays visible between lines of dialogue. The adjustment keeps the current language and playback position.

<table>
<tr>
  <td width="31%"><img src="docs/player/subtitle-size.png" alt="Portrait subtitle editor with an in-context preview, size rail and reset button"></td>
  <td width="69%"><img src="docs/player/subtitle-landscape.png" alt="Same caption sizing tools in the landscape Flutter player"><br><img src="docs/player/subtitle-playback.png" alt="Timed text through the production Flutter overlay with controls hidden"></td>
</tr>
</table>

The reference app remembers the choice on this device. To share the setting across screens in another app, pass a profile-owned `ValueNotifier<double>` as `subtitleScale`. A value of `1.25` means 125%. [Integrate a saved preference](docs/ADOPTION.md#subtitle-rendering) · [See the tests](docs/benchmarks/subtitle-size.md) · [Check persistence across launches](docs/benchmarks/subtitle-preferences.md)

**Verified on Android.** An embedded SubRip line measured **184 × 39 px** at 100%, **240 × 51 px** at 130% and **184 × 39 px** after reset. The first and last PNGs match byte for byte. [See the composed frames and the two bugs this exposed](docs/benchmarks/android-visible.md#subtitle-size-on-the-android-display).

### Make it yours

The player can inherit the surrounding theme or use its own accent. Wrap just the player to leave the rest of the app unchanged.

```dart
import 'package:flutter/widgets.dart';
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';

Widget movie(BuildContext context, String streamUrl) {
  return SsTheme(
    data: SsTheme.of(context).copyWith(primary: const Color(0xFF54E5D6)),
    child: SsVideoPlayer(
      streamUrl: streamUrl,
      title: 'Beyond the Tide',
      showStreamUrl: false,
      onBack: () => Navigator.of(context).maybePop(),
    ),
  );
}
```

<details>
<summary><strong>See the same Flutter player in turquoise</strong></summary>

![Custom turquoise SeekServe accent on the same film](docs/player/custom.png)

The theme test checks the actual pixels on the rail, thumb, precision marker, sheet, loading and host-wait indicators. Changing the theme while the sheet is open updates its accent. [Widget measurements](docs/benchmarks/player.md#last-light-controls-and-theme-checks)

</details>

## Quick start

Use the **same revision** for the Flutter packages and the native build. For an app with its own Android service, start with the [existing service checklist](docs/ADOPTION.md#existing-android-service-and-flutter-app).

```bash
git clone --branch v0.6.0 --recurse-submodules https://github.com/mapo80/seekserve.git
cd seekserve
git rev-parse HEAD
```

> [!TIP]
> **Upgrading from 0.5.7?** Keep the official Flutter SDK. Update the engine for each ABI and resolve the local player packages together. A service using JNI can keep ownership of the session. Choose the [Flutter path](docs/ADOPTION.md#2-update-your-app), the [service path](docs/ADOPTION.md#3-keep-an-android-service) or [a player you already own](docs/ADOPTION.md). A native rebuild is required for the streaming improvements.

<table>
<tr><th>For a Flutter app</th><th>For a native host or an existing player</th></tr>
<tr><td>Use <a href="flutter_seekserve/">flutter_seekserve</a> for the engine and <a href="flutter_seekserve_ui/">flutter_seekserve_ui</a> for the controls. Both examples use the same <code>SsVideoPlayer</code>.</td>
<td>Use the <a href="docs/C_API.md">C ABI</a> or <a href="docs/SDK_REFERENCE.md#rest-control-api">REST API</a> for control. Give the returned HTTP URL to any player that supports byte ranges.</td></tr>
</table>

### Try it with a local file

On a Mac with the Command Line Tools installed, start in the repository root. The [setup guide](docs/SDK_REFERENCE.md#build-and-run) lists the toolchain and alternate profiles. The setup command recreates the selected build directory.

```bash
brew install cmake ninja pkgconf python
./setup.sh slim
build/slim/seekserve-demo/seekserve-demo --local-file fixtures/mp4_avc_aac.mp4
```

Open the URL printed by the demo in a player. Keep its token private. This path exercises the Range server without joining a torrent network. The [local demo test](tests/test_demo_local.py) checks full and partial reads, suffix ranges, invalid requests, authentication and shutdown.

### Add playback to Flutter

1. Build the [native engine](#build-on-another-mac) or connect to a service that already owns it.
2. Resolve the SeekServe packages and the [local media fork](external/media_kit/) from the **same checkout or commit**. For a Git consumer, use the [dependency block and automatic pinning command](docs/benchmarks/consumers.md#git-integration). Replace each `FULL_COMMIT_SHA` with the result of `git rev-list -n 1 v0.6.0` in the release checkout. Pub rejected the tag name in `ref` when it resolved a relative dependency to the underlying commit. Keep the same full commit ID for every package.
3. After `WidgetsFlutterBinding.ensureInitialized()`, call `MediaKit.ensureInitialized()` once in `main`. Keep a single engine alive while navigating between episodes.
4. Add the torrent, await metadata, select a video file, then pass the URL from `client.getStreamUrl(id, file.index)` to the widget above. Keep the engine alive while the widget uses the URL.

[Complete Dart example](docs/SDK_REFERENCE.md#dart-client) · [Standalone app](flutter_seekserve_app/) · [Plugin example](flutter_seekserve/example/) · [Host responsibilities](docs/SDK_REFERENCE.md#player-and-host-responsibilities)

## Architecture

### What is inside the Flutter plugin?

```mermaid
flowchart TB
  App["Flutter app"]:::ui
  UI["flutter_seekserve_ui<br/>SsVideoPlayer · touch · tracks"]:::ui
  Dart["flutter_seekserve<br/>Dart models + FFI"]:::control
  Svc["Optional Android service<br/>JNI bridge owned by app"]:::control
  Engine["libseekserve.so<br/>C ABI · C++17 engine"]:::engine
  Store["Piece cache + SQLite<br/>resume data"]:::store
  Peer["libtorrent<br/>peers through host network policy"]:::store
  Http["Loopback HTTP<br/>HEAD · Range · 206"]:::engine
  MK["external/media_kit<br/>Player + VideoController"]:::media
  MPV["libmpv.so<br/>mpv + FFmpeg + subtitle libraries"]:::media
  Output["Android surface<br/>Flutter texture + overlay"]:::ui
  Captions["SeekServe Flutter overlay<br/>Sized text above the picture"]:::ui
  App --> UI
  App -->|FFI host| Dart
  App -.->|service host| Svc
  Dart --> Engine
  Svc --> Engine
  Engine <--> Store
  Engine <--> Peer
  Engine --> Http
  UI --> MK --> MPV
  Http -->|requested bytes| MPV
  MPV -->|video| Output
  MPV -->|timed cues| Captions --> Output
  App -.->|translated lines and text scale| Captions
  UI -->|controls| Output
  classDef ui fill:#ffdcc1,stroke:#bf6326,color:#422000
  classDef control fill:#e7dcff,stroke:#8351cf,color:#2c1654
  classDef engine fill:#d8eaff,stroke:#4084c4,color:#0d3157
  classDef media fill:#bef3e8,stroke:#14836c,color:#003c32
  classDef store fill:#e8eef3,stroke:#738898,color:#1a303d
```

**One host owns the engine.** The examples call it through Dart FFI. The [historical Obsidian Eclipse integration notes](RESUME.md) describe a foreground Android service using JNI, with Dart models and SeekServe UI components in the app. That app is maintained separately. Its currently shipped screen and pinned SHA have not been independently checked here.

The engine exposes a control port and a stream port. Obtain the actual stream address through `ss_get_stream_url`. `ss_start_server` reports the control port. The video bytes move over loopback directly to the decoder. Dart handles events and controls.

**Who draws subtitles?** mpv selects and synchronizes the track. The SeekServe [Flutter overlay](flutter_seekserve_ui/lib/src/player/ss_player_overlay.dart) renders timed text above the video texture. It uses [one text style](flutter_seekserve_ui/lib/src/player/ss_subtitle_text.dart) for embedded text, external files, the size preview and translated lines sent through `SsSubtitleHost.showLine`. See [caption ownership and format limits](docs/ADOPTION.md#subtitle-rendering).

### From tap to the first visible frame

```mermaid
sequenceDiagram
    autonumber
    actor Viewer
    participant App as Flutter host
    participant SDK as SeekServe
    participant Peer as Cache or peer
    participant Player as mpv + FFmpeg
    participant Screen as Android compositor
    opt Next file is known
        App->>SDK: Fetch first and last pieces ahead
        SDK->>Peer: Request file edges
        Peer-->>SDK: Verified pieces
    end
    Viewer->>App: Play
    App->>SDK: Select file and obtain stream URL
    par Android loopback startup
        App->>SDK: HEAD
        SDK-->>App: Accepted response
    and Prepare output
        App->>Player: Attach controller and texture
    end
    App->>Player: Open media
    Player->>SDK: Request byte range
    alt Cache hit
        SDK-->>Player: Return bytes immediately
    else Missing piece
        SDK->>Peer: Prioritize requested blocks
        Peer-->>SDK: Complete piece
        SDK-->>Player: Return verified bytes
    end
    Player->>Screen: Submit decoded picture
    Screen-->>Viewer: Present composed frame
```

The native decoder can announce a frame while its output is still detached. The [Android harness](tests/android_visible/) reads a counter encoded in the **composed image**. It keeps decoder events, screen samples and presentation timestamps separate.

## Streaming performance

> [!NOTE]
> The reference is **0.5.7 at `41bb711`** with its original five libtorrent patches. The host playback results cover patches 0006–0012. Android reports identify the exact tested builds. Later patches address shutdown and multi-file correctness. Host timings use the same calibrated loopback proxy on both builds, local metadata, one known seed and an already constructed engine. The tests exclude discovery, Tor, service launch and physical display latency.

### Cold start and prepared playback

Time to the first **decoded** image on an Apple M2 Pro, macOS 26.3, slim Debug, FFmpeg CLI, H.264 at 960 × 540 and 24 fps. Each median covers three trials, an empty download folder, 512 KiB pieces and a 1 MiB/s downlink. The clock includes torrent addition, file selection, HTTP and decoder startup.

| Container | Reference | Current | Less wait | Prepared tap | Preparation before tap |
|---|---:|---:|---:|---:|---:|
| MP4 · front index | 5,545 ms | **523 ms** | 90.6% | **36 ms** | 2,163 ms |
| MKV | 5,547 ms | **512 ms** | 90.8% | **65 ms** | 2,189 ms |
| MP4 · tail index | 3,880 ms | **663 ms** | 82.9% | **47 ms** | 2,173 ms |

The prepared column starts at file selection after both edges have arrived. This moves the wait ahead of the tap. Opening during an unfinished 2 MiB prefetch still took **1,581–1,621 ms**. All **3,888 sequential frames** and **45 exact positions** in the candidate matched an independent decode. [Format results and checks](docs/benchmarks/recovery.md#decoding-a-full-six-seconds-prefetch-and-disk-seeks)

### Seeks and network drops

| Clock and workload | Reference | Current |
|---|---:|---:|
| First 256 KiB range, 2 MiB/s | 4,536 ms | **141 ms** |
| Distant 256 KiB range, 512 KiB/s | 5,627 ms | **513 ms** |
| MP4 head → tail → head, 1 MiB/s | 6,597 ms | **515 ms** |
| Disk seek to a verified FFmpeg frame, 36 trials, p50 / p95 | 54 / 119 ms | **51 / 68 ms** |
| Cached 256 KiB read during a complete stop, p50 / p95 | 3.87 / 5.99 ms | **3.01 / 5.28 ms** |
| Pending HTTP range after full bandwidth returns, 15 pairs, p50 / p95 | 744 / 1,224 ms | **141 / 178 ms** |

```mermaid
flowchart LR
  A["Read misses cache"]:::blue --> B["Hold a packet<br/>1,200 ms at 0"]:::stop
  B --> C["Throttle<br/>600 ms at 32 KiB/s"]:::slow
  C --> D["Restore<br/>2 MiB/s"]:::blue
  D --> E["Same HTTP request<br/>141 ms median"]:::go
  classDef blue fill:#daedff,stroke:#398bca,color:#122e51
  classDef stop fill:#ffdae1,stroke:#cb4162,color:#54112b
  classDef slow fill:#ffebbe,stroke:#cb8027,color:#493411
  classDef go fill:#b8f2de,stroke:#127763,color:#003a2c
```

The initial streaming build had a recovery regression. On the recalibrated test its median was 641 ms. Limiting the amount of speculative work in front of an urgent request brought recovery to **141 ms**, faster than the release in all 15 pairs. Median network bytes during that wait fell from 1,576,960 to 314,368. The imposed **1,800 ms** outage is additional to the recovery figure.

A separate FFmpeg test restores the link to **1 MiB/s**. From recovery to a correctly decoded seek target, the initial streaming build took **1,127 ms** and the current build **542 ms**. All 90 frame hashes matched. Opening a file after a drop changed little, from 500 to 493 ms. A second comparison against 0.5.7 produced incorrect frames or invalid outage timing in ten reference trials. The [full report](docs/benchmarks/recovery.md) keeps those failures visible.

<details>
<summary><strong>How to interpret these numbers</strong></summary>

- The tests use a private loopback seed. A cold magnet can spend seconds locating metadata and peers.
- A complete 512 KiB piece takes at least 500 ms to transfer at 1 MiB/s. A larger piece or a slower peer can dominate the wait.
- This outage keeps the connection alive. Losing all peers also requires reconnection or discovery.
- The previous packet shaper accumulated scheduler delay. With the same SDK, fixing the shaper alone changed throughput from 1,397 to 2,035 KiB/s. The comparison above reruns both implementations with the corrected shaper.
- Heavy host load matters. An additional loaded run raised disk seek p95 to 217 ms. With only 15 pairs, the nearest-rank p95 is the slowest sample.
- The [earlier measurements](docs/benchmarks/streaming-2026-12-26.md) preserve the original regression and the test conditions used to find it.

</details>

### Android screen and UI timing

The [Android measurement guide](tests/android_visible/README.md) runs a private seeder and the real release player on a headless arm64 emulator. A synthetic chart carries two complementary counters. The test rejects a blank screen, a loading spinner and frames from the wrong scene. The result is a sampling bound on the composed output. An optical display and a physical phone can behave differently.

| Android release test | Observed outcome | Conditions |
|---|---|---|
| Cold tap → composed frame | **5,681 → 1,527 ms**, 73.1% less waiting | [Final SDK and subtitle UI](docs/benchmarks/android-visible.md#final-engine-and-subtitle-editor), 1 MiB/s ceiling. Three wins in three pairs. |
| Prepared tap → composed frame | **236 → 152 ms**, 35.5% less waiting | [Three pairs](docs/benchmarks/data/android/prepared-0016.json) after 2,916 ms of candidate preparation. All images matched presentation timestamps. |
| Larger sample before the shutdown fix | **4,842 → 1,732 ms** cold, **448 → 297 ms** prepared | [Six cold and five prepared pairs](docs/benchmarks/android-visible.md#recheck-with-disk-write-protection). An earlier stress run regressed from 144 to 199 ms prepared. |
| One prepared front-index MP4 | **130 ms** after 2,859 ms of preparation | [Single observation](docs/benchmarks/android-visible.md#opening-seeking-and-preparation) with prefetch complete before the tap. |
| Four seeks within a complete file | **99, 62, 77 and 58 ms** | One run with exact frames 753, 207, 843 and 423 and matching SurfaceFlinger presentations. |
| Warm seeks, paired replay | **63.9 → 79.3 ms** | [Four complete sessions per engine](docs/benchmarks/android-visible.md#warm-seek-comparisons), 16 exact seeks each. These trials showed a regression. |
| Warm seeks, 0016 and subtitle editor | **75.5 → 106.6 ms**, then **70.9 → 74.2 ms** | [Two trials with 25 jumps per engine each](docs/benchmarks/android-visible.md#release-player-with-reversed-target-order). Separate SDK counters stayed flat during 15 buffered jumps. |
| Flutter drag and fine seeking | **60.017 and 59.992 Hz** in one complete pass | 180 presentations per gesture. [Three of 18 release trials](docs/benchmarks/android-visible.md#release-with-the-subtitle-editor) passed every phase. Some trials missed refreshes even at lower host load. |

These are [composed Android frames](docs/benchmarks/android-visible.md). The native FFmpeg table measures the first decoded image. The video itself runs at 24 fps. Cold Android playback still took seconds under load.

The frame test fails on missed refreshes during a drag or a build or raster phase over budget. At 60 Hz each stage has **16.67 ms**. An idle track menu does not need to draw continuously. The test reports UI, raster and total latency independently.

## Inside the optimizations

### Native engine

| Change | Why it matters | Check |
|---|---|---|
| Refill requests in deadline order | The next free slot goes to an urgent block before speculative reads. The picker still respects peer availability. | [0006](patches/libtorrent/0006-refill-in-deadline-order.patch) · `PassengerLeads.FirstRangeGetsItsPieceBeforeTheLookahead` |
| Connect a known peer after metadata checks | The first Range can start without another one-second scheduling tick. | [0007](patches/libtorrent/0007-connect-known-peers-after-checking.patch) · `PassengerLeads.KnownPeerStartsBeforeTheNextSecond` |
| Keep the available prefix of a partial slot | Switching files during prefetch preserves bytes already received. | [0008](patches/libtorrent/0008-export-partial-slot-prefix.patch) · [part-file tests](tests/unit/test_libtorrent_part_file.cpp) |
| Save flushed pieces at shutdown | The final resume map includes the last disk callback. The initial check lost a piece in four of 30 restarts. All 45 retries passed after the fix. | [0009](patches/libtorrent/0009-save-flushed-pieces-on-shutdown.patch) · [shutdown trials](docs/benchmarks/streaming-2026-12-26.md#regression-checks-and-limits) |
| Bound the request backlog while streaming | An urgent jump waits behind fewer speculative bytes after a network drop. | [0010](patches/libtorrent/0010-bound-streaming-request-backlog.patch) · `PassengerLeads.CachedSeeksDuringOutageAndPendingRangeRecovers` |
| Keep seeders through selection and connect on first demand | An empty selection while changing files no longer costs a usable seeder. | [0011](patches/libtorrent/0011-keep-seeders-during-file-selection.patch) · [0012](patches/libtorrent/0012-connect-on-first-file-demand.patch) |
| Reserve a tail read for indexed video | With startup focus enabled, an MP4, M4V or MOV can request its final piece early, within the current deadline budget. | `Mp4Index.DecoderCanReadTheTailAfterTheFirstPiece` · [scheduler policy](docs/SCHEDULER_POLICY.md) |
| Stop late tracker timers after removal | A queued resume could retain a removed torrent for a minute. In five paired reproductions, median session destruction fell from 59,446 to 4.3 ms. This result is specific to the removal race. | [0013](patches/libtorrent/0013-ignore-late-announces-after-removal.patch) · [removal test](tests/unit/test_libtorrent_removal.cpp) |
| Respect episode priorities | A contiguous request stops when piece priority changes. The next episode cannot consume the active file's priority at a shared boundary. | [0014](patches/libtorrent/0014-preserve-priority-between-contiguous-runs.patch) · [piece picker tests](tests/unit/test_libtorrent_piece_picker.cpp) |
| Read verified data safely during a file change | A piece can pass its hash check while the write is pending. Read that piece through libtorrent until it is on disk and withhold the offline notification. Six incorrect HTTP 206 responses fell to zero in nine controlled trials. | [0015](patches/libtorrent/0015-notify-completion-after-pending-writes.patch) · [delayed writes](tests/integration/test_multi_file_torrent.cpp) |
| Save the last file choice on shutdown | A disk callback could queue a newer priority change after the first flush. A requested shutdown snapshot now waits for those priority updates. The previous choice was saved in 10 of 10 trials before the fix and zero of 10 after. | [0016](patches/libtorrent/0016-snapshot-the-final-file-priorities.patch) · [recovery evidence](docs/benchmarks/recovery.md) |
| Wake blocked reads and abandon cancelled work | A notification during a handler stays pending. Data arrival wakes readers directly. Disconnect checks back off from 25 to 500 ms. | [dispatcher](seekserve-core/src/alert_dispatcher.cpp) · [HTTP wait tests](tests/integration/test_http_range_server_wait.cpp) |
| Correct socket lifetime and byte bounds | The single-request server advertises `Connection: close`. Cross-piece and invalid reads are checked at the source. | [Range contract](docs/HTTP_RANGE_SPEC.md) · [byte-source tests](tests/unit/test_byte_source.cpp) |

The [C++ performance guide](docs/OTTIMIZZAZIONI-CPP.md) explains allocation, contention, I/O, compiler options, CPU dispatch, benchmarking and the experiments rejected after measurement. It includes the release, Debug, ASan and TSan checks.

### What changed in Flutter

- **Launch** · Android prepares a local player while the HEAD request is in flight. Obsolete probes and timers are cancelled. A format retry on loopback starts at 250 ms, then backs off to four seconds. The media opens only after the accepted response.
- **Next episode** · The Dart client can now [prepare both ends of a second file](docs/ADOPTION.md#prepare-an-episode-from-dart) in the same torrent while the current reader keeps playing. The app can check the target index and outstanding pieces directly.
- **Seek** · A drag previews locally. Only release requests a seek. During buffering, eight overlapping jumps become two serialized opens and one track restoration. The [controlled HTTP run](docs/benchmarks/streaming-2026-12-26.md#regression-checks-and-limits) took 54.1 ms instead of 214.5 ms for that burst.
- **Render** · The picture owns its dimension listeners. A resolution change leaves the controls mounted. Replacing a controller detaches the old streams. Empty subtitle cues create no text widget. SeekServe owns the fullscreen route and the only transport UI.
- **Manage resources** · The Dart callback frees each native allocation, even for malformed events or events already queued at shutdown. The worker-thread fixture went from **1/43 to 43/43 buffers freed**. A v2 torrent ID also keeps all 64 characters. See the [FFI checks](docs/SDK_REFERENCE.md#flutter-and-ffi-checks).
- **Keep the host responsive** · A closed or empty example session stops polling. The examples share `SsVideoPlayer`, wait for the user's file choice and no longer create their own decoder and transport.

[Player tests](docs/benchmarks/player.md) · [FFI event tests](flutter_seekserve/test/native_events_test.dart) · [Texture lifetime tests](external/media_kit/media_kit_video/test/texture_test.dart)

### Playback fork

The [native media_kit fork](external/media_kit/README.md) is in this repository. It includes the Dart player, video output, Android JNI bridge and reproducible recipes for the native libraries.

- A single source uses `loadfile` directly. Playlists retain entry-specific headers and start positions. Locks and data caches belong to the owning player.
- Temporary playlists and subtitle files have explicit lifetimes. Native properties, callbacks, content descriptors and mpv handles have defined release paths. Native termination runs away from the UI isolate.
- Native Android initialization installs and checks the Java VM before use. The [EGL fix](external/media_kit/patches/0001-android-egl.patch) avoids sending a zero context-flags attribute to an emulator that rejected it.
- Web backends, duplicate playback controls, the secondary fullscreen navigator, the image encoder and unnecessary storage and ID dependencies have been removed from the native fork. The [consumer checks](docs/benchmarks/consumers.md) cover local paths and Git pins.
- Screen wake requests now belong to the existing native video plugin. The release lab resolved **39 → 18 runtime packages** including the app. Its APK shrank by 27,981 bytes across this round of Dart, decoder and plugin changes. [Runtime graph and ownership tests](docs/benchmarks/player.md)
- The [event benchmark](external/media_kit/media_kit/tool/events.dart) exercises Dart work on a controlled backend. It measures conversion and allocation overhead separately from real video performance.

### The slim Android library

**Does the 3 MB engine include FFmpeg?** No. `libseekserve.so` downloads and serves bytes. `libmpv.so` contains the FFmpeg libraries used to parse containers and decode video. The Android helper connects the native player with the Java runtime. These are separate APK entries.

| Stripped arm64 file | Reference bytes | Current bytes | Saved |
|---|---:|---:|---:|
| `libseekserve.so` | 3,362,120 | **3,310,272** | 51,848 |
| `libmpv.so` · includes FFmpeg | 12,369,680 | **9,779,696** | 2,589,984 |
| `libmediakitandroidhelper.so` | 386,696 | **9,656** | 377,040 |
| **Media libraries only** | **12,756,376** | **9,789,352** | **23.26%** |
| **Engine and both media libraries** | **16,118,496** | **13,099,624** | **3,018,872 bytes** |

These are uncompressed library sizes. Flutter, Dart AOT, assets, signatures and APK alignment add to the final download and install sizes.

```mermaid
flowchart LR
  A["Pinned native sources"]:::source --> F["FFmpeg · codecs<br/>SIMD + ThinLTO"]:::media
  A --> T["FreeType · HarfBuzz<br/>FriBidi · libass"]:::media
  A --> N["XML · TLS"]:::media
  F --> M["libmpv.so<br/>9.78 MB"]:::native
  T --> M
  N --> M
  J["C + JNI bridge"]:::source --> H["Android helper<br/>9.66 kB"]:::native
  E["C++17 + libtorrent"]:::source --> S["libseekserve.so<br/>3.31 MB"]:::engine
  M --> P["arm64 APK"]:::apk
  H --> P
  S --> P
  classDef source fill:#ece5ff,stroke:#8553bf,color:#30144c
  classDef media fill:#bdf1e7,stroke:#158771,color:#073e39
  classDef native fill:#ffe4ca,stroke:#c9742c,color:#4d2a0a
  classDef engine fill:#d8eaff,stroke:#4084c4,color:#0d3157
  classDef apk fill:#11262d,stroke:#224452,color:#f4fffe
```

The native rebuild preserves all **300 FFmpeg registrations** checked by the audit, required mpv symbols and the selected dependency symbols. The compiler retains optimized assembly, removes unreferenced sections and limits dynamic exports. A matching registration table is a coverage check. It cannot certify every possible media file. [Native size and build audit](docs/benchmarks/media-size.md)

### Memory and cleanup

| Boundary | What the test verifies |
|---|---|
| C++ engine | `leaks --atExit` on engine creation, Range cancellation and network recovery. A controlled allocation checks that the detector can fail. |
| Dart FFI | Every worker-thread callback gives back its buffer. Shutdown stops new callbacks and drains those already queued. |
| mpv and video | [Lifecycle tests](external/media_kit/media_kit/test/lifecycle_test.dart) exercise failed initialization, temporary files, stale metadata and teardown. Screen wake requests are reference counted across players. |
| Linux renderer | [27 lifecycle checks](external/media_kit/media_kit_video/test/linux/README.md) with GLib and a simulated renderer. After 100 cycles, retained callback contexts fell from 200 to zero and retained Flutter values fell from 2,000 to zero. |
| Android graphics | Thirty open → seek → dispose cycles in a single process, with a seven-second release window and no forced GC. The control peaked at **1,024 open descriptors**. The build with explicit synchronization-fence closure stayed at **151 throughout**. On the updated player with official Flutter 3.50.4 the peak was **170**. |

For the last row, the matched experiment changed only the Android embedding's handling of `SyncFence` and the associated ART profile. Use a Flutter SDK with the [upstream fix](https://github.com/flutter/flutter/pull/188313). [Android memory measurements](docs/benchmarks/android-visible.md#resource-lifetime) distinguish that experiment from the complete application. None of these bounded tests proves the absence of all leaks.

## Configure for fast playback

Keep the service alive. Supply matching metadata with `ss_add_torrent_with_file` when available. Start the player as soon as the reader is selected. If the next episode is known, the service can use `ss_fetch_ends_ahead` while the current one plays. Check `ends_ahead_file` and `ends_ahead_left` before labelling the next file ready. In Flutter set `startupFocusBytes: 1048576` when creating the client, call `client.fetchEndsAhead(id, next)` once and [verify both status fields](docs/SDK_REFERENCE.md#prefetch-the-next-file).

The native benchmark used this configuration fragment in addition to its local proxy. Keep the host's own network policy.

```json
{
  "startup_focus_bytes": 1048576,
  "urgent_horizon_ms": 3000,
  "urgent_floor_bytes": 524288,
  "close_redundant_connections": false
}
```

The default startup focus is zero. Enabling it consumes extra bandwidth. Keeping connections open helps during episode changes but can hold more sockets. The native API exposes more settings than the Dart client. [All settings and defaults](docs/SDK_REFERENCE.md#configuration)

## Build on another Mac

Start from one commit, including `external/media_kit`. The checkout needs the pinned libtorrent submodule and its nested dependencies. The media fork is tracked as source. No developer's absolute workspace path or prebuilt APK is needed.

```bash
git submodule update --init --recursive
brew install cmake ninja pkgconf python make xz nasm

# Keep temporary files and Gradle outputs on the same volume as the checkout.
export TMPDIR="$PWD/build/tmp"
export GRADLE_USER_HOME="$PWD/build/gradle"
export PUB_CACHE="$PWD/build/pub-cache"
mkdir -p "$TMPDIR" "$GRADLE_USER_HOME" "$PUB_CACHE"

# Stage the native engine, then compile the player through Gradle.
export SEEKSERVE_ANDROID_ABIS=arm64-v8a
./scripts/build-flutter-natives.sh android
(
  cd flutter_seekserve_app
  flutter pub get
  flutter build apk --release --target-platform android-arm64
)
```

- **Engine** · [The Android toolchain](scripts/android-toolchain.sh) locates the pinned NDK r28c and vcpkg baseline. The slim build targets Android API 28. `scripts/build-android.sh` builds only the engine and keeps a separate symbol file for diagnostics.
- **Player** · [Gradle](external/media_kit/media_kit_libs_android_video/android/build.gradle) requests only the selected ABIs. [The build script](scripts/media-build.sh) verifies downloads and locally cached output. `scripts/media-build.sh arm64-v8a` runs the media build independently.
- **Reproduction** · Compare the output hashes, dependency pins and ABI before accepting a new binary. Independent directories on one Mac produced byte-identical arm64 libraries. A second physical Mac is still an independent verification step.

[Mac setup](docs/SDK_REFERENCE.md#rebuild-on-another-mac) · [Android](docs/SDK_REFERENCE.md#android) · [iOS](docs/SDK_REFERENCE.md#ios) · [Git dependencies](docs/benchmarks/consumers.md) · [ABI and size checks](scripts/check-android-lib.sh)

## Run the checks

Use the filtered suite for local development. Unfiltered test discovery includes paths that can join public peer networks. Playback measurements use original synthetic clips and private peers.

```bash
./setup.sh slim
./scripts/test-offline.sh build/slim
python3 tests/test_demo_local.py build/slim/seekserve-demo/seekserve-demo -v
./scripts/test-build-portability.sh

# Requires FFmpeg with libx264, framehash and ffprobe.
./scripts/benchmark-frames.sh
./scripts/benchmark-frames.sh --outage

# macOS release and cleanup checks
./scripts/check-native-leaks.sh build/slim
(cd flutter_seekserve && flutter test)
(cd flutter_seekserve_ui && flutter test)
(cd flutter_seekserve/example && flutter test)
(cd flutter_seekserve_app && flutter test)
(cd external/media_kit/media_kit && dart test)
(cd external/media_kit/media_kit_video && flutter test)
python3 -B tests/test_flutter_consumer.py -v
python3 -B tests/test_release_guide.py -v
(cd tests/android_visible && python3 -B -m unittest -v)
```

<details>
<summary><strong>Regenerate the Flutter screenshots</strong></summary>

```bash
cd flutter_seekserve_ui
flutter pub get
flutter test --no-pub -j 1 --dart-define=PLAYER_DOCS="$(cd ../docs && pwd)" test/player_scene_test.dart
```

The standalone [interactive design prototype](docs/design/index.html) has [browser checks](docs/design/checks.md) of its own. Only screenshots produced by the Flutter renderer appear in the player gallery.

</details>

## Technical library

| Area | References |
|---|---|
| 🟠 **Playback and UX** | [Flutter measurements](docs/benchmarks/player.md) · [Android timing](docs/benchmarks/android-visible.md) · [Design research and user feedback](docs/design/README.md) |
| 🔵 **Engine** | [Architecture](docs/ARCHITECTURE.md) · [Scheduling](docs/SCHEDULER_POLICY.md) · [Range behavior](docs/HTTP_RANGE_SPEC.md) · [Storage](docs/STORAGE_POLICY.md) |
| 🟢 **Integration** | [Adoption guide](docs/ADOPTION.md) · [Complete SDK reference](docs/SDK_REFERENCE.md) · [C ABI](docs/C_API.md) · [REST](docs/SDK_REFERENCE.md#rest-control-api) · [Network policy](docs/SECURITY.md) |
| 🟣 **Optimization** | [C++ guide](docs/OTTIMIZZAZIONI-CPP.md) · [Fault injection](docs/benchmarks/recovery.md) · [Android media libraries](docs/benchmarks/media-size.md) · [Source fork](external/media_kit/README.md) |
| ⚪ **Maintenance** | [Build profiles](docs/SDK_REFERENCE.md#build-and-run) · [WebTorrent](docs/SDK_REFERENCE.md#webtorrent) · [Dependency list](docs/SDK_REFERENCE.md#dependencies) · [Change history](CHANGELOG.md) |

## License

SeekServe is proprietary software. All rights reserved. The forked packages retain their upstream license notices. Consult the [media source inventory](external/media_kit/README.md) before distributing a player build. The [Sintel](https://durian.blender.org/) test torrent references work by the Blender Foundation under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).
