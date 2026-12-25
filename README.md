# SeekServe

**Edge-first torrent streaming SDK with HTTP Range support, intelligent piece scheduling, offline caching, resume data, optional WebTorrent, and a full Flutter toolkit.**

> **Version 0.5.7** (2026-12-25, see [CHANGELOG.md](CHANGELOG.md): the Android library at 3.36 MB from 15.85, libtorrent of 25 December, the servers start again after a stop; from slow peers a passenger reads a film in order and a jump waits less, a torrent is finished only when it is, and the trackers are asked again when told to); work happens on `dev`, handoff notes in [RESUME.md](RESUME.md).
> Its consumer is the Android app Obsidian Eclipse: the engine runs in the app's foreground service through `libseekserve.so` and JNI, `flutter_seekserve` supplies the Dart types and `flutter_seekserve_ui` the player. The app pins a commit of this repository by SHA. In the mobile builds WebTorrent is off by default (WebRTC ignores the SOCKS proxy that carries every peer connection through Tor), and libtorrent is built with the patches in `patches/libtorrent/`. The Android library holds only what the engine uses: 3.36 MB on arm64, down from 15.9 (see [The Slim Android Library](#the-slim-android-library)).

SeekServe is a C++17 library that downloads torrent content and serves it locally via an HTTP Range-compliant server on loopback. Video players like VLC can connect to it and play, seek, and scrub through torrent video as if it were a regular HTTP stream. An intelligent piece scheduler ensures the right pieces are downloaded first for instant playback and fast seek.

The SDK ships with three Flutter packages:
- **`flutter_seekserve`** — FFI plugin: Dart bindings to the C++ engine
- **`flutter_seekserve_ui`** — UI widget library: theme system, atoms, composites, player, torrent manager (no Material dependency)
- **`flutter_seekserve_app`** — Example app: demonstrates how to integrate the SDK into a complete application

### Screenshots

<table>
  <tr>
    <td align="center"><b>Torrent List</b></td>
    <td align="center"><b>Torrent Detail</b></td>
    <td align="center"><b>Video Player</b></td>
  </tr>
  <tr>
    <td><img src="docs/images/list.jpeg" width="250" alt="Home screen with torrent list, status badges, and add button"/></td>
    <td><img src="docs/images/item.jpeg" width="250" alt="Torrent detail with metadata, progress, and file tree with play button"/></td>
    <td><img src="docs/images/video.jpeg" width="250" alt="Video player with seek controls, buffering overlay, and live torrent status bar"/></td>
  </tr>
  <tr>
    <td>Home screen: active torrents with progress, download/upload rates, peer count, and state badge (SEED). The purple FAB adds new torrents via magnet URI or .torrent path.</td>
    <td>Torrent detail: full metadata panel (infohash, total size, file count), progress bar, transfer stats. File tree with tap-to-play button for instant streaming.</td>
    <td>Built-in video player (media_kit/mpv) streaming directly from torrent peers. Seek bar, skip ±10s, play/pause controls. Live status bar shows DL/UL rates, peer count, and STREAM mode.</td>
  </tr>
</table>

---

## Table of Contents

- [Features](#features)
- [Architecture Overview](#architecture-overview)
- [Flutter Package Architecture](#flutter-package-architecture)
- [High-Level Data Flow](#high-level-data-flow)
- [End-to-End User Flow](#end-to-end-user-flow)
- [Module Dependency Graph](#module-dependency-graph)
- [Thread Model](#thread-model)
- [Streaming Pipeline](#streaming-pipeline)
- [Piece Scheduling Strategy](#piece-scheduling-strategy)
- [Project Structure](#project-structure)
- [Build & Run](#build--run)
- [Build Commands Reference](#build-commands-reference)
- [Flutter Plugin](#flutter-plugin)
- [Flutter UI Package](#flutter-ui-package)
- [Flutter App (Example)](#flutter-app-example)
- [Usage](#usage)
- [Testing the System](#testing-the-system)
- [C API (FFI)](#c-api-ffi)
- [REST Control API](#rest-control-api)
- [Configuration](#configuration)
- [Testing](#testing)
- [Cross-Compilation](#cross-compilation)
- [The Slim Android Library](#the-slim-android-library)
- [WebTorrent](#webtorrent)
- [Documentation Index](#documentation-index)
- [Dependencies](#dependencies)
- [License](#license)

---

## Features

### C++ SDK
- **HTTP Range streaming** (RFC 7233) — 200 OK, 206 Partial Content, 416 Range Not Satisfiable
- **Intelligent piece scheduler** — hot window, lookahead, seek boost, adaptive mode switching
- **Multi-file torrent support** — enumerate files, select one for streaming, correct per-file byte mapping; two wanted files per torrent (`ss_set_wanted_files`: the reader's first, one more behind it)
- **Torrent control** — pause, resume into the download queue or start outside it for streaming, force reannounce, recheck the pieces on disk, take trackers away from a torrent, list torrents
- **Resume data** — each torrent's resume data kept in the cache database without peer addresses, and torrents restored from it at start (paused, with their metadata)
- **Proxy** — a SOCKS5 proxy for every peer and tracker connection (`proxy_*` config keys, `ss_set_proxy`); a CA file for HTTPS trackers (`ca_cert_file`)
- **libtorrent patch** — `patches/libtorrent/0001-part-file-export-a-slot-without-this-file.patch`, applied by CMake: exporting a part-file slot that holds only another file's part no longer fails with "file too short"
- **libtorrent patch** — `patches/libtorrent/0002-a-deadline-that-asks-a-second-peer.patch`: a flag of `set_piece_deadline` for a piece whose last blocks a slow peer holds; without it nothing changes
- **libtorrent patch** — `patches/libtorrent/0003-ask-busy-peers-for-urgent-blocks.patch`: a peer with 3 seconds of requests out is still asked for the blocks a reader waits for, as before libtorrent 2.1.2
- **libtorrent patch** — `patches/libtorrent/0004-leave-out-what-seekserve-does-not-use.patch`: switches for the parts the engine never uses, all on unless `SEEKSERVE_SLIM` turns them off
- **libtorrent patch** — `patches/libtorrent/0005-file-priorities-reach-the-pieces-at-once.patch`: the priorities of the files reach their pieces at once and not when the disk has answered, which undid the pieces asked in between (the next episode's start and end)
- **Slim Android library** — 3.36 MB on arm64, built by one command from any machine, with every version fixed
- **Offline cache** — SQLite-backed, LRU eviction, quota enforcement, offline-ready detection
- **C API** — opaque handle, JSON data exchange, callback events — ready for Flutter FFI / Dart `ffigen`
- **REST control API** — add/remove torrents, list files, select streams, monitor status via JSON
- **Hardened servers** — connection limits, socket timeouts, body size limits, token auth, CORS
- **Loopback-only binding** — secure by default, no network exposure
- **Sanitizer support** — ASan and TSan build presets out of the box
- **Tests** — unit, integration and C API suites (counts and the offline filters in [RESUME.md](RESUME.md))

### Flutter Plugin
- **FFI bindings** — auto-generated via `ffigen` from `seekserve_c.h`
- **Native builds** — pre-built XCFramework (iOS) and `.so` (Android arm64-v8a)
- **Dart API** — `SeekServeClient` with async methods, `Stream<SeekServeEvent>` for real-time events
- **Event system** — `NativeCallable.listener` bridges C callbacks to Dart isolate
- **Example app** — torrent input, file selection, `media_kit` video player, live status display
- **Dart unit tests** for the models (32)

### Flutter UI Package
- **No Material/Cupertino dependency** — only `flutter/widgets.dart`, `painting.dart`, `gestures.dart`
- **Theme system** — `SsThemeData` + `SsTheme` (InheritedWidget), dark/light presets, torrent-semantic colours, `copyWith()` customization
- **9 atom widgets** — `SsButton`, `SsIconButton`, `SsTextField`, `SsProgressBar`, `SsBadge`, `SsChip`, `SsSlider`, `SsCard`, `SsDialog`
- **11 composite widgets** — `SsTorrentTile`, `SsFileTile`, `SsFileTree`, `SsTransferStats`, `SsStreamModeBadge`, `SsAddTorrentBar`, `SsAddTorrentDialog`, `SsTorrentList`, `SsTorrentDetail`, `SsDeleteConfirm`, `SsServerStatusPanel`
- **4 player widgets** — `SsSeekControls`, `SsLoadingCircle`, `SsPlayerStatusBar`, `SsVideoPlayer`; the player starts from a given position, reports where it is, buffering and errors, and takes the host app's words and buttons
- **1 controller** — `SsTorrentManager` (ChangeNotifier wrapping `SeekServeClient`)
- **Subtitle host** — `SsSubtitleHost`: the app gives subtitles of its own, and holds the film while they are not ready (`SsHoldOverlay`)
- **Dart unit tests** for theme, atoms, utils and the player (160)

### Flutter App (Example)
- **Example application** — demonstrates SDK integration with `WidgetsApp` (no MaterialApp), 3 screens, full torrent management
- **Home screen** — add torrent bar, torrent list with swipe-to-delete, status badges, error banner
- **Torrent detail screen** — full metadata panel, file tree with folder navigation, tap-to-stream
- **Player screen** — `SsVideoPlayer` with seek controls, buffering overlay, torrent status bar
- **ManagerScope** — InheritedWidget providing `SsTorrentManager` to the entire widget tree

### WebTorrent
- **WebRTC peer connections** via libdatachannel (libtorrent)
- **STUN server** configured automatically (`stun.l.google.com:19302`)
- **WebTorrent trackers** supported via `extra_trackers` config (e.g. `wss://tracker.webtorrent.dev`)
- **Compile-time toggle** — `SEEKSERVE_ENABLE_WEBTORRENT=ON/OFF`, graceful fallback to standard BitTorrent

---

## Architecture Overview

```
+------------------------------------------------------------------+
|                        SeekServeEngine                            |
|                       (facade / entry point)                      |
+------------------------------------------------------------------+
|                                                                    |
|  +---------------------------+    +----------------------------+  |
|  |  TorrentSessionManager    |    |     MetadataCatalog        |  |
|  |  - lt::session lifecycle  |    |  - torrent -> file list    |  |
|  |  - add/remove torrents    |    |  - file selection          |  |
|  |  - handle registry        |    |  - priority management     |  |
|  |                           |    +----------------------------+  |
|  |  +---------------------+  |                                    |
|  |  |  AlertDispatcher    |  |    +----------------------------+  |
|  |  |  - dedicated thread |  |    |  PieceAvailabilityIndex    |  |
|  |  |  - pop_alerts loop  |  |    |  - vector<atomic<bool>>    |  |
|  |  |  - typed handlers   |  |    |  - lock-free, monotonic    |  |
|  |  +---------------------+  |    |  - contiguous byte calc    |  |
|  +---------------------------+    +----------------------------+  |
|                                                                    |
|  +---------------------------+    +----------------------------+  |
|  |   ByteRangeMapper        |    |  StreamingScheduler        |  |
|  |  - bytes -> piece spans  |    |  - set_piece_deadline()    |  |
|  |  - file_storage::map()   |    |  - hot/lookahead/seek      |  |
|  |  - per-file offset aware |    |  - 3 adaptive modes        |  |
|  +---------------------------+    +----------------------------+  |
|                                                                    |
|  +---------------------------+    +----------------------------+  |
|  |     ByteSource            |    |  OfflineCacheManager       |  |
|  |  - read(offset, len)     |    |  - SQLite WAL index        |  |
|  |  - cv wait for pieces    |    |  - LRU eviction            |  |
|  |  - direct disk read      |    |  - quota enforcement       |  |
|  |  - cancel() for seek     |    |  - offline-ready tracking  |  |
|  +---------------------------+    +----------------------------+  |
|                                                                    |
|  +---------------------------+    +----------------------------+  |
|  |   HttpRangeServer         |    |  ControlApiServer          |  |
|  |  - GET /stream/{id}/{fi} |    |  - REST JSON endpoints     |  |
|  |  - 206 Partial Content   |    |  - POST/GET/DELETE routes  |  |
|  |  - 64KB streaming chunks |    |  - CORS preflight          |  |
|  |  - token auth            |    |  - Bearer + query auth     |  |
|  |  - connection limits     |    |  - body size limits        |  |
|  +---------------------------+    +----------------------------+  |
|                                                                    |
+------------------------------------------------------------------+
          |                                          |
          v                                          v
   +-------------+                           +--------------+
   | VLC / Player |                          | curl / UI    |
   | HTTP Range   |                          | REST JSON    |
   +-------------+                           +--------------+
          ^
          |
   +------+-----------+
   | Flutter Packages  |
   |                   |
   | flutter_seekserve |    flutter_seekserve_ui    flutter_seekserve_app
   | (dart:ffi)        |<----(widgets, theme)  <----(screens, routing)
   | SeekServeClient   |    SsTorrentManager        HomeScreen
   | native bindings   |    SsVideoPlayer           TorrentDetailScreen
   +-------------------+    SsSeekControls          AppPlayerScreen
                            SsTorrentList
                            SsFileTree
                            SsTheme (dark/light)
```

---

## Flutter Package Architecture

Three Flutter packages form a layered architecture. Each layer depends only on the layer below, never sideways or upward.

### Package Dependency Graph

```
+-----------------------------------------------------------------------+
|                     flutter_seekserve_app                              |
|                     (example app)                                      |
|                                                                       |
|   main.dart          router.dart         screens/                     |
|   SeekServeApp       AppRouter           HomeScreen                   |
|   ManagerScope       /  |  \             TorrentDetailScreen          |
|   (InheritedWidget)  /detail /player     AppPlayerScreen              |
+----------+--------------------+-----------------------------------+---+
           |                    |
           | depends on         | depends on
           v                    v
+----------+--------------------+-----------------------------------+---+
|                     flutter_seekserve_ui                              |
|                     (UI widget library)                               |
|                                                                       |
|   THEME                     ATOMS                                     |
|   +-------------------+    +---------+---------+---------+            |
|   | SsThemeData       |    | SsButton| SsSlider|SsDialog |            |
|   |  .dark() .light() |    | SsIcon  |SsProgBar|SsCard   |            |
|   |  .copyWith()      |    | SsField |SsBadge  |SsChip   |            |
|   | SsTheme (Inherit) |    +---------+---------+---------+            |
|   +-------------------+                                               |
|                                                                       |
|   COMPOSITES                            PLAYER                        |
|   +-------------------+  +----------+  +---------------------------+  |
|   | SsTorrentTile     |  |SsTransfer|  | SsVideoPlayer             |  |
|   | SsTorrentList     |  |  Stats   |  |  +-- SsSeekControls       |  |
|   | SsTorrentDetail   |  +----------+  |  +-- SsLoadingCircle      |  |
|   | SsAddTorrentBar   |  |SsStream  |  |  +-- SsPlayerStatusBar   |  |
|   | SsAddTorrentDialog|  |ModeBadge |  +---------------------------+  |
|   | SsFileTile        |  +----------+                                 |
|   | SsFileTree        |  |SsServer  |                                 |
|   | SsDeleteConfirm   |  |StatusPnl |                                 |
|   +-------------------+  +----------+                                 |
|                                                                       |
|   CONTROLLER                           UTILS                          |
|   +-------------------+               +---------------------------+   |
|   | SsTorrentManager  |               | formatBytes/Rate/Duration |   |
|   |  (ChangeNotifier) |               | fileCategoryFromExtension |   |
|   |  entries, statuses|               +---------------------------+   |
|   |  addTorrent()     |                                               |
|   |  removeTorrent()  |                                               |
|   |  selectAndStream()|                                               |
|   |  poll + events    |                                               |
|   +--------+----------+                                               |
+------------|----------------------------------------------------------+
             |
             | depends on
             v
+-----------------------------------------------------------------------+
|                     flutter_seekserve                                  |
|                     (FFI plugin)                                       |
|                                                                       |
|   +-------------------+    +------------------------------------------+
|   | SeekServeClient   |    | Models                                   |
|   |  addTorrent()     |    |  TorrentStatus  (progress, rates, peers) |
|   |  removeTorrent()  |    |  FileInfo        (path, size, isVideo)   |
|   |  listFiles()      |    |  SeekServeConfig (savePath, auth, etc.)  |
|   |  selectFile()     |    |  SeekServeEvent  (sealed class)          |
|   |  getStreamUrl()   |    |    MetadataReceived                      |
|   |  getStatus()      |    |    FileCompleted                         |
|   |  startServer()    |    |    TorrentError                          |
|   |  events (Stream)  |    |    UnknownEvent                          |
|   +--------+----------+    +------------------------------------------+
             |
             | dart:ffi (NativeCallable.listener)
             v
+-----------------------------------------------------------------------+
|                     seekserve-capi (C API)                             |
|                     libseekserve.dylib / .so / .a                     |
+-----------------------------------------------------------------------+
             |
             | links
             v
+-----------------------------------------------------------------------+
|              C++ SDK  (seekserve-serve + seekserve-core)              |
|              libtorrent + Boost.Beast + SQLite + WebTorrent           |
+-----------------------------------------------------------------------+
```

### Data Flow Through the Flutter Layers

```
  User pastes magnet URI
       |
       v
  [flutter_seekserve_app]
  HomeScreen
    +-- SsAddTorrentBar (ui)  ---- onAdd(uri) ---->  ManagerScope.manager
       |                                                    |
       |                                                    v
       |                                           [flutter_seekserve_ui]
       |                                           SsTorrentManager
       |                                             .addTorrent(uri)
       |                                                    |
       |                                                    v
       |                                           [flutter_seekserve]
       |                                           SeekServeClient
       |                                             .addTorrent(uri)
       |                                                    |
       |                                                    | dart:ffi
       |                                                    v
       |                                           [seekserve-capi]
       |                                           ss_add_torrent()
       |                                                    |
       |                                                    v
       |                                           [C++ Engine]
       |                                           libtorrent -> peers -> download
       |
       |   <---- notifyListeners() ----+
       |                               |
       v                               |
  SsTorrentList (ui)                   |
    +-- SsTorrentTile (ui)             |  1-second poll timer
         progress, rates, peers        |  SsTorrentManager._pollStatus()
                                       |       |
  User taps torrent                    |       v
       |                               |  SeekServeClient.getStatus()
       v                               |       |
  TorrentDetailScreen                  |       | dart:ffi
    +-- SsTorrentDetail (ui)           |       v
    +-- SsFileTree (ui)                |  ss_get_status() -> JSON
         |                             |
         | User taps video file        |
         v                             |
  SsTorrentManager                     |
    .selectAndStream(id, fileIdx)      |
       |                               |
       v                               |
  SeekServeClient                      |
    .selectFile() + .getStreamUrl()    |
       |                               |
       | returns http://127.0.0.1:PORT/stream/...
       v
  AppPlayerScreen
    +-- SsVideoPlayer (ui)
         |
         +-- HTTP HEAD probe
         +-- media_kit Player.open(url)
         +-- SsSeekControls
         |    +-- SsSlider (atom)
         |    +-- SsIconButton (atom) x3
         +-- SsLoadingCircle
         +-- SsPlayerStatusBar
              +-- SsProgressBar (atom)
              +-- SsTransferStats (composite)
              +-- SsStreamModeBadge (composite)
```

### Widget Hierarchy (Atomic Design)

```
ATOMS (basic building blocks, no business logic)
  SsButton ─────────── GestureDetector + Container + Text
  SsIconButton ──────── GestureDetector + Opacity + Icon
  SsTextField ───────── Container + EditableText
  SsProgressBar ─────── ClipRRect + CustomPaint (_ProgressPainter)
  SsBadge ───────────── Container + Text (pill shape)
  SsChip ────────────── Row + Icon + Text
  SsSlider ──────────── GestureDetector + CustomPaint (_SliderPainter)
  SsCard ────────────── GestureDetector + Container (rounded, themed)
  SsDialog ──────────── PageRouteBuilder + Center + Container

COMPOSITES (combine atoms + business data)
  SsTorrentTile ──────── SsBadge + SsProgressBar + Text (rates, peers)
  SsTorrentList ──────── ListView + Dismissible + SsTorrentTile
  SsTorrentDetail ────── SsBadge + SsProgressBar + SsTransferStats + _DetailRow
  SsFileTile ─────────── Row + Icon + Text (file name, size, type icon)
  SsFileTree ─────────── ListView + _FolderRow + SsFileTile (recursive tree)
  SsTransferStats ────── Wrap + SsChip (DL rate, UL rate, peers)
  SsStreamModeBadge ──── SsBadge (STREAM / ASSIST / DOWNLOAD)
  SsAddTorrentBar ────── SsIconButton (paste, add) + EditableText
  SsAddTorrentDialog ─── PageRouteBuilder overlay, URI input + paste + submit
  SsDeleteConfirm ────── SsDialog (Cancel / Keep files / Delete all)
  SsServerStatusPanel ── Server health, ports, auth, rates, endpoint list

PLAYER (media_kit + streaming widgets)
  SsVideoPlayer ─────── Column + Stack
    SsSeekControls ──── Row + SsSlider + SsIconButton (skip±10s, play/pause)
    SsLoadingCircle ──── SsSpinner, unless the app says the wait itself
    SsPlayerStatusBar ── SsProgressBar + SsTransferStats + SsStreamModeBadge

CONTROLLER (business logic, ChangeNotifier)
  SsTorrentManager ──── wraps SeekServeClient
    entries ──────────── Map<String, SsTorrentEntry>
    addTorrent() ─────── client.addTorrent() + track entry
    removeTorrent() ──── client.removeTorrent() + remove entry
    selectAndStream() ── client.selectFile() + getStreamUrl()
    _pollStatus() ────── Timer.periodic(1s) -> getStatus() for each entry
    _onEvent() ───────── Stream<SeekServeEvent> -> metadata/file/error
```

### Theme System

```
SsThemeData
  |
  +-- Base colours:     primary, onPrimary, surface, onSurface,
  |                     background, onBackground, error, onError
  |
  +-- Torrent colours:  downloading (blue), seeding (green), paused (grey),
  |                     checking (yellow), buffering (orange), completed (dk green)
  |
  +-- Text styles:      headingStyle (18, w600), bodyStyle (14),
  |                     captionStyle (11, grey), monoStyle (12, monospace)
  |
  +-- Dimensions:       borderRadius (8), cardPadding (12), iconSize (24)
  |
  +-- Presets:
  |     SsThemeData.dark()   -- bg:#121212, surface:#1E1E1E, primary:#7C4DFF
  |     SsThemeData.light()  -- bg:#F5F5F5, surface:#FFFFFF, primary:#6200EA
  |
  +-- Customization:
        theme.copyWith(primary: Color(0xFFFF5722), borderRadius: 16.0)

SsTheme (InheritedWidget)
  |
  +-- SsTheme(data: SsThemeData.dark(), child: ...)
  +-- SsTheme.of(context) -> SsThemeData  (fallback: dark)
```

---

## High-Level Data Flow

```
  .torrent file                        Video Player (VLC / media_kit)
  or magnet URI                              |
       |                                     | GET /stream/{id}/{fi}
       v                                     | Range: bytes=X-Y
+------+-------+                             |
| add_torrent() |                            v
+------+-------+              +-----------------------------+
       |                      |       HttpRangeServer       |
       v                      |  parse range, find source   |
+------+---------+            +---------+-------------------+
| lt::session    |                      |
| (BitTorrent    |                      | notify scheduler
|  + WebTorrent) |                      v
|  downloads     |            +---------+-------------------+
|  pieces        |            |    StreamingScheduler       |
+------+---------+            |  set_piece_deadline() on    |
       |                      |  hot window + lookahead     |
       | piece_finished       +---------+-------------------+
       | alert                          |
       v                                v
+------+---------+            +---------+-------------------+
| AlertDispatcher|            |       ByteSource            |
|  marks piece   |  signals   |  read(offset, len)          |
|  complete in   +----------->|  waits for pieces if needed |
|  availability  |    cv      |  reads from disk            |
|  index         |            +---------+-------------------+
+----------------+                      |
                                        | 64KB chunks
                                        v
                              +---------+-------------------+
                              |   TCP socket (loopback)     |
                              |   -> Player renders video   |
                              +-----------------------------+
```

---

## End-to-End User Flow

What happens when a user pastes a magnet link and hits play:

### 1. Add torrent

The user provides a magnet URI (or `.torrent` file path). The app calls `addTorrent()` which passes through Dart FFI -> C API -> `SeekServeEngine::add_torrent()`. libtorrent creates a torrent handle and starts peer discovery via **DHT**, **UDP/HTTP trackers**, and **Local Peer Discovery** (LAN multicast). At this point only the infohash is known -- no file names or sizes yet.

### 2. Metadata arrives

Once a peer is found, libtorrent downloads the torrent metadata (the `.torrent` info dictionary). The `AlertDispatcher` catches `metadata_received_alert` and:
- `MetadataCatalog` stores the file list (names, sizes, piece layout)
- A `MetadataReceived` event fires through the FFI callback to Dart
- The provider calls `listFiles()` to cache the file list

Typical time: 5-30 seconds depending on tracker/DHT speed.

### 3. File selection

The UI displays all files with icons, sizes, and a play button for video files. The user taps a video file (e.g. `sintel-2048-stereo_512kb.mp4`).

### 4. Stream setup

`selectFile(torrentId, fileIndex)` triggers the C++ engine to:
- Create a **ByteSource** — maps byte offsets to torrent pieces for this specific file
- Create a **StreamingScheduler** — sets piece deadlines so libtorrent downloads pieces in playback order
- Register the ByteSource in the **HttpRangeServer** under the route `/stream/{infohash}/{fileIndex}`

`getStreamUrl()` returns the local URL: `http://127.0.0.1:{port}/{infohash}/{fileIndex}?token={auth}`

### 5. Player opens stream

The video player (media_kit/mpv on mobile, VLC on desktop) opens the URL as a standard HTTP video stream. It sends an initial `Range: bytes=0-` request.

### 6. HTTP Range serving loop

For each Range request:

```
Player: GET /stream/{id}/{fi}  Range: bytes=1000000-
   |
   v
HttpRangeServer: parse range, look up ByteSource
   |
   v
StreamingScheduler: set_piece_deadline() on pieces near the read position
   |                (hot window = immediate, lookahead = 2s+)
   v
ByteSource::read(offset, 65536):
   |
   +-- piece available on disk?  --> read and return 64KB chunk
   +-- piece not yet downloaded? --> wait (condition_variable, up to 30s)
   |                                  AlertDispatcher signals on piece_finished
   v
Server: 206 Partial Content, streams 64KB chunks until range complete
```

The player decodes and renders the video as chunks arrive. Playback typically starts within 2-5 seconds of buffering.

### 7. Seek

When the user scrubs to a new position, the player sends a new Range request at the new byte offset. The StreamingScheduler activates **seek boost** — downloading extra pieces around the new position with aggressive deadlines — so playback resumes quickly (1-2 seconds).

### 8. Continuous download

While the video plays, libtorrent keeps downloading in the background. The scheduler adapts its strategy based on conditions:

| Mode | Condition | Behavior |
|------|-----------|----------|
| `STREAMING_FIRST` | Default | Prioritize pieces near playhead |
| `DOWNLOAD_ASSIST` | Frequent stalls (>3) | Widen download window |
| `DOWNLOAD_FIRST` | Very slow connection (<500 KB/s) | Maximize overall download rate |

The status bar updates every second showing progress, download rate, peer count, and current scheduling mode.

---

## Module Dependency Graph

```
              flutter_seekserve_app (example Dart app)
                    |
                    | depends on
                    v
              flutter_seekserve_ui (widget library)
              /     |
  media_kit  /      | depends on
  (video)   /       v
              flutter_seekserve (FFI plugin)
                    |
                    | dart:ffi + NativeCallable.listener
                    v
              seekserve-capi  (shared/static lib, C API)
                    |
                    | links
                    v
              seekserve-serve (static lib)
              /          \
             /            \
            v              v
    seekserve-core    Boost.Beast
    (static lib)      Boost.Asio
         |
         v
    libtorrent (submodule, a commit of RC_2_1)
    /          \
   v            v
 Boost       libdatachannel (WebTorrent)
 BoringSSL   /       |       \
           libjuice usrsctp  plog
```

Build targets:

```
seekserve-core     -->  libseekserve-core.a
seekserve-serve    -->  libseekserve-serve.a    (depends on core)
seekserve-capi     -->  libseekserve.dylib/.so  (depends on serve)
                   -->  libseekserve.a           (iOS static, with SEEKSERVE_CAPI_STATIC=ON)
seekserve-demo     -->  seekserve-demo           (depends on serve)
seekserve-*-tests  -->  test executables          (depends on serve + capi)
```

---

## Thread Model

```
+-------------------------------------------------------------------+
|                         THREAD DOMAINS                             |
+-------------------------------------------------------------------+
|                                                                     |
|  [1] libtorrent internal          (network I/O, disk I/O)          |
|      - never touched directly                                       |
|      - managed by lt::session                                       |
|      - includes WebRTC data channels when WebTorrent is ON         |
|                                                                     |
|  [2] AlertDispatcher              (dedicated thread)                |
|      - pop_alerts() loop, 100ms poll                                |
|      - dispatches typed handlers                                    |
|      - handlers must NOT block                                      |
|      +                                                              |
|      |  fires:                                                      |
|      |    add_torrent_alert    -> MetadataCatalog                   |
|      |    metadata_received    -> MetadataCatalog + Cache           |
|      |    piece_finished       -> Availability + ByteSource + Sched |
|      |    file_completed       -> OfflineCache                      |
|                                                                     |
|  [3] Boost.Asio io_context        (1 thread)                       |
|      - HTTP accept loops (async)                                    |
|      - tick timer (1s periodic)                                     |
|      - thread-per-connection for streams (detached std::thread)     |
|                                                                     |
|  [4] Caller thread                (user's thread / Dart isolate)   |
|      - creates SeekServeEngine                                      |
|      - calls add_torrent, select_file, start_server, etc.          |
|                                                                     |
+-------------------------------------------------------------------+

Synchronization:

  PieceAvailabilityIndex   vector<atomic<bool>>    lock-free (monotonic)
  MetadataCatalog          std::mutex              alert writes, user reads
  StreamingScheduler       std::mutex              alert + HTTP threads
  ByteSource::read()       condition_variable      HTTP waits, alert signals
  OfflineCacheManager      std::mutex              SQLite WAL underneath
  Engine states/events     std::mutex (x2)         separate for states_, event_cb_
```

---

## Streaming Pipeline

When a player sends an HTTP Range request, the following pipeline executes:

```
  Player Request: GET /stream/abc123/8?token=XXX  Range: bytes=1000000-1999999
         |
         v
  [1] HttpRangeServer::handle_connection()
         |
         +-- parse_target() -> torrent_id=abc123, file_index=8
         +-- constant_time_compare(token, expected)
         +-- parse_range_header("bytes=1000000-1999999", file_size)
         |
         v
  [2] RangeCallback -> StreamingScheduler::on_range_request()
         |
         +-- ByteRangeMapper::map({1000000, 1999999}) -> PieceSpan{p42..p46}
         +-- set_piece_deadline(p42, 100ms)  // hot window
         +-- set_piece_deadline(p43, 150ms)
         +-- set_piece_deadline(p44, 200ms)
         +-- set_piece_deadline(p45..p65, 2000ms+)  // lookahead
         |
         v
  [3] ByteSource::read(offset=1000000, len=65536)  // 64KB chunk
         |
         +-- ByteRangeMapper::map({1000000, 1065535}) -> PieceSpan
         +-- PieceAvailabilityIndex::is_span_complete() ?
         |     |
         |     +-- YES -> read from disk, return data
         |     +-- NO  -> condition_variable::wait(30s timeout)
         |                  (alert thread signals on piece_finished)
         |
         v
  [4] net::write(socket, data)  // raw Asio write, 64KB
         |
         +-- repeat [3]-[4] until range fully served
         |
         v
  [5] Connection complete (RAII ConnGuard decrements active_connections_)
```

---

## Piece Scheduling Strategy

```
  File on disk (linear byte order):
  [===============================================================]
   ^                                                              ^
   byte 0                                                    file_size

  Piece layout mapped from byte range:
  [p0][p1][p2][p3][p4][p5][p6][p7][p8][p9][p10][p11]...[pN]

  When playhead is at piece p4:

  Deadline zones:
  [  bg  ][  bg  ][ bg  ][ bg ][HOT ][HOT ][HOT ][LOOK][LOOK][LOOK][LOOK][ bg ]
   p0      p1      p2     p3    p4    p5    p6    p7    p8    p9    p10    p11
                                 ^
                             playhead
                           deadline: 100ms ------>  2000ms+ -------->
                           |<- hot_window ->|<----- lookahead ----->|

  On SEEK (playhead jumps from p4 to p30):

  [  bg  ]...[bg][BOOST][BOOST][HOT ][HOT ][HOT ][LOOK][LOOK]...[LOOK][ bg ]
                  p28    p29    p30   p31   p32   p33   p34       p50
                  |<-- seek_boost -->|<- hot_window ->|<-- lookahead -->|
                  extra pieces for 3 seconds

  Mode switching (evaluated every 1s tick):

    STREAMING_FIRST  --[stalls > 3]-->  DOWNLOAD_ASSIST
    DOWNLOAD_ASSIST  --[rate < 500KB/s]-->  DOWNLOAD_FIRST
    DOWNLOAD_FIRST   --[buffer >= 2MB && rate OK]-->  STREAMING_FIRST
```

---

## Project Structure

```
seekserve/
|
|-- CMakeLists.txt              Root build: project options, subdirs, libtorrent
|-- CMakePresets.json           Build presets: debug, slim, release, asan, tsan
|-- vcpkg.json                  Dependency manifest; CMakeLists.txt picks its features
|-- setup.sh                    One-command bootstrap: vcpkg + submodules + build
|-- .gitmodules                 libtorrent submodule (a commit of RC_2_1)
|
|-- cmake/
|   +-- slim.cmake              SEEKSERVE_SLIM: what the Android library leaves out, and why
|
|-- patches/libtorrent/         Applied to the submodule by CMake
|
|-- vcpkg-ports/                Dependencies vcpkg does not have as we want them
|   |-- boringssl/              TLS, built for size: every build without WebTorrent
|   +-- seekserve-sqlite/       SQLite with only what the cache asks: the slim library
|
|-- docker/
|   +-- android.Dockerfile      The Android library from a bare machine
|
|-- extern/
|   +-- libtorrent/             Git submodule (arvidn/libtorrent, a commit of RC_2_1)
|       +-- deps/
|           +-- libdatachannel/ WebRTC Data Channels (WebTorrent)
|           +-- libjuice/       ICE / NAT traversal
|           +-- usrsctp/        SCTP protocol
|           +-- plog/           Logging (header-only)
|
|-- seekserve-core/             STATIC LIB: torrent engine + scheduling
|   |-- include/seekserve/
|   |   |-- types.hpp               TorrentId, FileIndex, PieceSpan, ByteRange, FileInfo
|   |   |-- error.hpp               errc enum, Result<T>, error category
|   |   |-- config.hpp              SessionConfig, SchedulerConfig, ServerConfig, CacheConfig
|   |   |-- session_manager.hpp     lt::session lifecycle, add/remove, handle registry
|   |   |-- alert_dispatcher.hpp    Dedicated thread, pop_alerts(), typed handler registry
|   |   |-- metadata_catalog.hpp    Torrent -> file list, file selection, priority
|   |   |-- byte_range_mapper.hpp   HTTP byte ranges -> PieceSpan via file_storage::map_file()
|   |   |-- piece_availability.hpp  Lock-free atomic bitfield, contiguous byte calc
|   |   |-- byte_source.hpp         read(offset, len) with cv wait, disk read, cancel
|   |   |-- streaming_scheduler.hpp Hot window, lookahead, seek boost, mode switching
|   |   +-- offline_cache.hpp       SQLite index, LRU eviction, quota, offline-ready
|   +-- src/*.cpp
|
|-- seekserve-serve/            STATIC LIB: HTTP servers + engine facade
|   |-- include/seekserve/
|   |   |-- engine.hpp              SeekServeEngine facade (single entry point)
|   |   |-- http_range_server.hpp   Beast HTTP, /stream/{id}/{fi}, Range/206
|   |   |-- control_api_server.hpp  Beast HTTP, REST JSON API, CORS
|   |   +-- range_parser.hpp        RFC 7233 Range header parser
|   +-- src/*.cpp
|
|-- seekserve-capi/             SHARED/STATIC LIB: C API for FFI
|   |-- include/seekserve_c.h       Opaque handle, extern "C", error codes, callbacks
|   +-- src/seekserve_c.cpp         Bridge: JSON config, map_error, alloc_string
|
|-- seekserve-demo/             EXECUTABLE: CLI demo
|   +-- src/main.cpp                Add torrent, list files, select, stream URL
|
|-- tests/                      unit, integration and C API tests
|   |-- unit/                       ByteRangeMapper, PieceAvailability, Scheduler, etc.
|   +-- integration/                HTTP server, session lifecycle, stress tests
|
|-- flutter_seekserve/          FLUTTER PLUGIN: Dart API + native bindings
|   |-- pubspec.yaml                ffiPlugin: true, dependencies
|   |-- ffigen.yaml                 Config for dart run ffigen
|   |-- native_header/
|   |   +-- seekserve_c.h           Copy of C API header (ffigen input)
|   |-- lib/
|   |   |-- seekserve.dart          Public barrel export
|   |   +-- src/
|   |       |-- bindings_generated.dart  Auto-generated FFI bindings (DO NOT EDIT)
|   |       |-- native_library.dart      Platform DynamicLibrary loader
|   |       |-- seekserve_client.dart    High-level Dart API
|   |       |-- seekserve_exception.dart Error code mapping
|   |       +-- models/
|   |           |-- file_info.dart       FileInfo with isVideo, extension
|   |           |-- torrent_status.dart  TorrentStatus with all metrics
|   |           |-- seekserve_config.dart Config -> JSON serialization
|   |           +-- seekserve_event.dart  Sealed class: MetadataReceived, FileCompleted, etc.
|   |-- ios/
|   |   |-- flutter_seekserve.podspec    Vendored XCFramework, static_framework
|   |   +-- Frameworks/                  Pre-built seekserve.xcframework (gitignored)
|   |-- android/
|   |   |-- build.gradle                 minSdk=28, abiFilters, jniLibs
|   |   +-- src/main/jniLibs/            Pre-built .so files (gitignored)
|   |       |-- arm64-v8a/libseekserve.so
|   |       |-- armeabi-v7a/libseekserve.so
|   |       +-- x86_64/libseekserve.so
|   |-- test/
|   |   +-- models_test.dart             15 unit tests for Dart models
|   +-- example/                     EXAMPLE APP
|       |-- lib/
|       |   |-- main.dart                MediaKit init, Provider setup
|       |   |-- providers/
|       |   |   +-- seekserve_provider.dart  State management, polling, events
|       |   |-- screens/
|       |   |   |-- home_screen.dart     Torrent URL input, active torrent list
|       |   |   |-- file_selection_screen.dart  File list, tap to stream
|       |   |   +-- player_screen.dart   media_kit video player + status overlay
|       |   +-- widgets/
|       |       |-- torrent_card.dart    Progress bar, rates, peer count
|       |       +-- status_bar.dart      Download/upload rates, mode badge
|       |-- ios/                         Xcode project, Info.plist (ATS localhost)
|       +-- android/                     Gradle, network_security_config.xml
|
|-- flutter_seekserve_ui/           FLUTTER PACKAGE: UI widget library
|   |-- pubspec.yaml                No Material dependency, depends on flutter_seekserve
|   |-- lib/
|   |   |-- flutter_seekserve_ui.dart  Public barrel export (all widgets)
|   |   +-- src/
|   |       |-- theme/
|   |       |   |-- ss_theme_data.dart     SsThemeData: colours, text styles, dimensions
|   |       |   +-- ss_theme.dart          SsTheme: InheritedWidget + dark/light presets
|   |       |-- atoms/
|   |       |   |-- ss_button.dart         Primary/secondary/danger button
|   |       |   |-- ss_icon_button.dart    Icon button with press feedback
|   |       |   |-- ss_text_field.dart     Themed text input
|   |       |   |-- ss_progress_bar.dart   Linear progress (CustomPaint)
|   |       |   |-- ss_badge.dart          Pill-shaped status badge
|   |       |   |-- ss_chip.dart           Icon + label info chip
|   |       |   |-- ss_slider.dart         Drag slider (CustomPaint)
|   |       |   |-- ss_card.dart           Themed container card
|   |       |   +-- ss_dialog.dart         Overlay confirmation dialog
|   |       |-- composites/
|   |       |   |-- ss_torrent_tile.dart     Torrent row: name, progress, rates, badge
|   |       |   |-- ss_torrent_list.dart     Scrollable list + swipe-to-delete
|   |       |   |-- ss_torrent_detail.dart   Full metadata panel
|   |       |   |-- ss_file_tile.dart        File row with type icon
|   |       |   |-- ss_file_tree.dart        Expandable folder tree
|   |       |   |-- ss_transfer_stats.dart   DL/UL rates + peer chips
|   |       |   |-- ss_stream_mode_badge.dart    Stream mode indicator
|   |       |   |-- ss_add_torrent_bar.dart      URI input + paste + add
|   |       |   |-- ss_add_torrent_dialog.dart   Full-screen overlay for magnet/path input
|   |       |   |-- ss_server_status_panel.dart  Server health + diagnostics panel
|   |       |   +-- ss_delete_confirm.dart       3-option remove dialog
|   |       |-- player/
|   |       |   |-- ss_seek_controls.dart      Slider + skip±10s + play/pause
|   |       |   |-- ss_buffering_overlay.dart  Animated spinner overlay
|   |       |   |-- ss_player_status_bar.dart  Progress + stats + mode badge
|   |       |   +-- ss_video_player.dart       Complete player (probe + media_kit)
|   |       |-- controllers/
|   |       |   +-- ss_torrent_manager.dart    ChangeNotifier: poll, events, CRUD
|   |       +-- utils/
|   |           +-- format.dart                formatBytes, formatRate, formatDuration
|   +-- test/
|       |-- theme_test.dart                    Dark/light, copyWith, InheritedWidget
|       |-- format_test.dart                   Bytes, rate, duration, file categories
|       +-- atoms_test.dart                    Button, badge, progress, card, chip
|
|-- flutter_seekserve_app/             FLUTTER APP: example / SDK integration reference
|   |-- pubspec.yaml                   Depends on flutter_seekserve + flutter_seekserve_ui
|   |-- lib/
|   |   |-- main.dart                  WidgetsApp, SsTheme, ManagerScope, engine init
|   |   |-- router.dart                3 routes: /, /detail, /player
|   |   +-- screens/
|   |       |-- home_screen.dart       Add torrent bar + torrent list + error banner
|   |       |-- torrent_detail_screen.dart  Metadata panel + file tree
|   |       +-- player_screen.dart     SsVideoPlayer + top bar
|   +-- test/
|       +-- widget_test.dart           App startup smoke test
|
|-- scripts/
|   |-- build-ios.sh                 iOS arm64 (device + simulator) -> XCFramework
|   |-- build-android.sh            Android ABIs via NDK -> .so files
|   |-- android-toolchain.sh        Finds or downloads the fixed NDK and vcpkg
|   |-- check-android-lib.sh        What a slim .so must be: exports, pages, size
|   |-- build-flutter-natives.sh    Orchestrator: build + copy to plugin
|   +-- dev-ios-sim.sh              Incremental build + run on iOS Simulator
|
|-- triplets/
|   |-- arm-neon-android.cmake       Custom vcpkg triplet (NEON=ON)
|   +-- slim/                        The Android triplets, release only
|
|-- docs/                            Specification & design documents
|   |-- ARCHITECTURE.md, HTTP_RANGE_SPEC.md, SCHEDULER_POLICY.md
|   |-- STORAGE_POLICY.md, SECURITY.md, C_API.md
|
+-- fixtures/
    +-- Sintel_archive.torrent       Test torrent (CC BY 3.0, 12 files, 4 MP4s)
```

---

## Build & Run

### Prerequisites

- CMake >= 3.21
- Ninja
- C++17 compiler (Clang or GCC)
- Git (for submodules + vcpkg)

### One-Command Setup

```bash
./setup.sh debug       # Full bootstrap: vcpkg + submodules + cmake + build
```

This will:
1. Install missing tools via Homebrew (macOS) or check availability (Linux)
2. Clone and bootstrap vcpkg at `~/vcpkg`
3. Initialize the libtorrent git submodule + recursive deps (libdatachannel for WebTorrent)
4. Leave WebTorrent off, unless `SEEKSERVE_ENABLE_WEBTORRENT=ON` is set
5. Configure CMake with vcpkg toolchain
6. Build all targets (core, serve, capi, demo, tests)

### Build Variants

```bash
./setup.sh debug       # Debug build (default)
./setup.sh release     # Optimized release build
./setup.sh asan        # Debug + AddressSanitizer
./setup.sh tsan        # Debug + ThreadSanitizer
```

### Manual CMake

```bash
cmake --preset debug
cmake --build --preset debug
```

### Run Demo

```bash
./build/debug/seekserve-demo/seekserve-demo fixtures/Sintel_archive.torrent
```

The demo will:
1. Load the torrent and display all files
2. Auto-select the smallest MP4
3. Print a stream URL you can paste into VLC

### Run Tests

```bash
cd build/debug && ctest    # All tests
```

---

## Build Commands Reference

All build scripts are in the project root (`setup.sh`) or in the `scripts/` directory. Below is a complete reference of which commands to run for each scenario.

### Quick Reference

| Scenario | Command |
|----------|---------|
| First-time C++ SDK build | `./setup.sh debug` |
| Release build (optimized) | `./setup.sh release` |
| Run C++ tests | `cd build/debug && ctest` |
| Run them on the slim library | `cmake --preset slim && cmake --build --preset slim` |
| Build the Android library alone | `scripts/build-android.sh` |
| The same, with only Docker | `docker build --platform linux/amd64 -f docker/android.Dockerfile --output build/docker .` |
| Build iOS native libs | `scripts/build-flutter-natives.sh ios` |
| Build Android native libs | `scripts/build-flutter-natives.sh android` |
| Build all native libs | `scripts/build-flutter-natives.sh all` |
| Dev loop on iOS Simulator | `scripts/dev-ios-sim.sh` |
| Run Flutter plugin tests | `cd flutter_seekserve && flutter test` |
| Run Flutter UI tests | `cd flutter_seekserve_ui && flutter test` |
| Build Flutter app (iOS) | `cd flutter_seekserve_app && flutter build ios` |
| Build Flutter app (Android) | `cd flutter_seekserve_app && flutter build apk` |

### `setup.sh` -- C++ SDK Bootstrap

The main entry point for building the C++ SDK from scratch. It handles all dependencies (vcpkg, git submodules, CMake configure, and compile).

```bash
./setup.sh debug       # Debug build with tests + demo
./setup.sh release     # Optimized release build (no tests)
./setup.sh asan        # Debug + AddressSanitizer (memory errors)
./setup.sh tsan        # Debug + ThreadSanitizer (data races)
```

**When to use:** First-time setup, after pulling changes, or when you need a clean rebuild of the native C++ SDK for desktop (macOS/Linux).

**What it does (6 steps):**
1. Checks system dependencies (cmake, ninja, git) -- installs via Homebrew on macOS
2. Clones and bootstraps vcpkg at `~/vcpkg` (full clone, not shallow)
3. Initializes libtorrent submodule + recursive deps (libdatachannel for WebTorrent)
4. Leaves WebTorrent off, unless `SEEKSERVE_ENABLE_WEBTORRENT=ON` is set
5. Configures CMake with vcpkg toolchain
6. Builds all targets (core, serve, capi, demo, tests)

**Output:**
```
build/{debug|release|asan|tsan}/
  seekserve-demo/seekserve-demo           # CLI demo executable
  tests/seekserve-unit-tests              # unit tests
  tests/seekserve-integration-tests       # integration tests
  tests/seekserve-capi-tests              # C API tests (run with the offline filter of RESUME.md)
  seekserve-capi/libseekserve.dylib       # Shared library (macOS)
```

**Note:** WebTorrent is off everywhere by default. `SEEKSERVE_ENABLE_WEBTORRENT=ON ./setup.sh debug` turns it on, and takes OpenSSL in the place of BoringSSL.

### `scripts/build-ios.sh` -- iOS Cross-Compilation

Builds the C++ SDK as a static XCFramework for iOS (device arm64 + simulator arm64).

```bash
scripts/build-ios.sh
```

**When to use:** When you need to rebuild native libraries for the iOS Flutter plugin.

**Prerequisites:** Xcode command-line tools, vcpkg at `~/vcpkg`.

**What it does:**
1. Builds for `iphoneos` (arm64-ios vcpkg triplet, `SEEKSERVE_CAPI_STATIC=ON`)
2. Builds for `iphonesimulator` (arm64-ios-simulator vcpkg triplet)
3. Combines 22+ static libraries per slice via `libtool -static`
4. Wraps each in a `.framework` bundle with module map and header
5. Creates XCFramework via `xcodebuild -create-xcframework`

**Output:**
```
build/ios-xcframework/seekserve.xcframework
```

**Build details:**
- Deployment target: iOS 15.0
- Build type: Release
- WebTorrent: OFF
- Each slice: ~85 MB (static, all deps combined)

### `scripts/build-android.sh` -- Android Cross-Compilation

Builds the C++ SDK as a shared library for each Android ABI, the same from any machine.

```bash
scripts/build-android.sh                                        # arm64-v8a, what the app ships
SEEKSERVE_ANDROID_ABIS="arm64-v8a x86_64" scripts/build-android.sh
SEEKSERVE_SLIM=OFF scripts/build-android.sh                     # everything in, with libtorrent's logs
```

**When to use:** When you need to rebuild native libraries for the Android Flutter plugin or for the app.

**Prerequisites:** a C compiler, cmake, ninja, git, curl, zip, unzip, make, perl, pkg-config. The script says which are missing and how to install them. The NDK and vcpkg are downloaded if the right ones are not there.

On a new Mac or macOS VM, with [Homebrew](https://brew.sh) and the network:

```bash
xcode-select --install
brew install cmake ninja pkg-config
git clone -b dev https://github.com/mapo80/seekserve.git && cd seekserve
scripts/build-android.sh
```

In a clone made before the submodule moved, `git submodule update --init --force extern/libtorrent` first: the patches CMake applied there are in the way of a plain update, and it applies them again.

**What it does:**
1. `android-toolchain.sh` finds the NDK 28.2.13676358 (`ANDROID_NDK_HOME`, the SDK's folders) and a vcpkg with the commit of `vcpkg.json` (`VCPKG_ROOT`, `~/vcpkg`), or downloads them into `build/toolchain`
2. Restores the libtorrent submodule, if a file of it is missing
3. vcpkg downloads and compiles the dependencies, at fixed versions and checksums: slow the first time, then from its cache
4. CMake applies `patches/libtorrent/` to the submodule and configures the build; `cmake/slim.cmake` says what stays out
5. Compiles libtorrent, `seekserve-core`, `seekserve-serve` and `seekserve-capi`, and links them into one library
6. Strips it and checks it (`check-android-lib.sh`): the functions of `seekserve_c.h` and nothing else, 16 KB pages, no WebRTC, no path of the machine, no bigger than it was

**Output:**
```
build/android-<abi>/stripped/libseekserve.so          # the one to ship
build/android-<abi>/seekserve-capi/libseekserve.so    # with its symbols, to read crashes
```

| Variable | Default | |
|---|---|---|
| `SEEKSERVE_ANDROID_ABIS` | `arm64-v8a` | also `x86_64`, for the emulator. Not `armeabi-v7a`: `mp4_sample_cursor.cpp` counts in `__int128`, which 32 bits do not have |
| `SEEKSERVE_SLIM` | `ON` | see [The Slim Android Library](#the-slim-android-library) |
| `SEEKSERVE_ENABLE_WEBTORRENT` | `OFF` | `ON` needs `SEEKSERVE_SLIM=OFF` |
| `SEEKSERVE_TOOLCHAIN_DIR` | `build/toolchain` | where the NDK and vcpkg go when they are missing |
| `SEEKSERVE_JOBS` | the processors | parallel compilations |

### `scripts/build-flutter-natives.sh` -- All-in-One Plugin Build

Orchestrator script that builds native libraries and copies them to the Flutter plugin directories.

```bash
scripts/build-flutter-natives.sh all       # iOS + Android
scripts/build-flutter-natives.sh ios       # iOS only
scripts/build-flutter-natives.sh android   # Android only
```

**When to use:** The primary command for preparing the Flutter plugin for deployment. Run this before `flutter build` or `flutter run`.

**What it does:**
1. Calls `build-ios.sh` and/or `build-android.sh`
2. Copies XCFramework to `flutter_seekserve/ios/Frameworks/seekserve.xcframework`
3. Copies the stripped `.so` files to `flutter_seekserve/android/src/main/jniLibs/{abi}/libseekserve.so`

**Output after build:**
```
flutter_seekserve/
  ios/Frameworks/seekserve.xcframework          # ~170 MB (2 slices)
  android/src/main/jniLibs/
    arm64-v8a/libseekserve.so                   # 3.36 MB
```

### `scripts/dev-ios-sim.sh` -- iOS Simulator Dev Loop

Fast incremental development script for testing on the iOS Simulator.

```bash
./scripts/dev-ios-sim.sh              # Incremental build + run
./scripts/dev-ios-sim.sh --full       # Clean rebuild of native libs
./scripts/dev-ios-sim.sh --native     # Rebuild native libs only (no Flutter)
./scripts/dev-ios-sim.sh --flutter    # Flutter build + install only (skip native)
./scripts/dev-ios-sim.sh --run        # Install + launch only (skip build)
```

**When to use:** During active development to quickly iterate on changes and test on the simulator. Much faster than a full `build-flutter-natives.sh` because it does incremental builds and only targets the simulator.

**Prerequisites:** Booted iOS Simulator, Xcode CLI tools, vcpkg, Flutter SDK.

**What it does (4 steps):**
1. Builds native library for simulator arm64 (incremental, Debug)
2. Packages XCFramework (builds device slice if needed, one-time cost)
3. Builds Flutter example app (`flutter build ios --simulator --debug`)
4. Installs and launches on the booted simulator

### Typical Build Workflows

**First-time setup (from clean clone):**
```bash
# 1. Build C++ SDK (desktop)
./setup.sh debug

# 2. Run C++ tests to verify
cd build/debug && ctest && cd ../..

# 3. Build native libs for mobile
scripts/build-flutter-natives.sh all

# 4. Run Flutter app
cd flutter_seekserve_app
flutter pub get
flutter run
```

**After C++ code changes (iterating on iOS Simulator):**
```bash
scripts/dev-ios-sim.sh
```

**After C++ code changes (full rebuild for both platforms):**
```bash
scripts/build-flutter-natives.sh all
cd flutter_seekserve_app && flutter run
```

**After Dart-only changes (no native rebuild needed):**
```bash
cd flutter_seekserve_app && flutter run
```

**Running all tests:**
```bash
# C++ tests
cd build/debug && ctest && cd ../..

# Dart plugin tests
cd flutter_seekserve && flutter test && cd ..

# Dart UI tests
cd flutter_seekserve_ui && flutter test && cd ..
```

---

## Flutter Plugin

### Overview

The `flutter_seekserve` plugin wraps the C API via `dart:ffi`, providing a high-level Dart API with async events. It supports iOS and Android with pre-built native libraries.

### Building Native Libraries

Native libraries are **not committed** to the repository. Build them with:

```bash
# Build for all platforms
scripts/build-flutter-natives.sh all

# Or build individually
scripts/build-flutter-natives.sh ios       # XCFramework (device + simulator)
scripts/build-flutter-natives.sh android   # arm64-v8a (.so, stripped)
```

This builds the C++ SDK with all dependencies and copies the artifacts to the plugin directories:
- iOS: `flutter_seekserve/ios/Frameworks/seekserve.xcframework`
- Android: `flutter_seekserve/android/src/main/jniLibs/{abi}/libseekserve.so`

### Library Sizes

| Platform | Architecture | Size (stripped) |
|----------|-------------|----------------|
| iOS | arm64 (device) | ~85 MB (static, combined with all deps) |
| iOS | arm64 (simulator) | ~85 MB |
| Android | arm64-v8a | 3.36 MB (1.74 MB compressed) |

### Dart API

```dart
import 'package:flutter_seekserve/seekserve.dart';

// Create client with config
final client = SeekServeClient(config: SeekServeConfig(
  savePath: '/path/to/downloads',
  authToken: 'my_secret',
  enableWebtorrent: true,
  extraTrackers: ['wss://tracker.webtorrent.dev'],
));

// Start HTTP servers
final port = await client.startServer();

// Add torrent
final torrentId = await client.addTorrent('magnet:?xt=urn:btih:...');

// Listen for events
client.events.listen((event) {
  switch (event) {
    case MetadataReceived(:final torrentId):
      print('Metadata ready for $torrentId');
    case FileCompleted(:final torrentId, :final fileIndex):
      print('File $fileIndex completed');
    case TorrentError(:final message):
      print('Error: $message');
  }
});

// List files and select one
final files = await client.listFiles(torrentId);
final videoFile = files.firstWhere((f) => f.isVideo);
await client.selectFile(torrentId, videoFile.index);

// Get stream URL for video player
final url = await client.getStreamUrl(torrentId, videoFile.index);
// -> http://127.0.0.1:54321/stream/{id}/{fi}?token=...

// Monitor progress
final status = await client.getStatus(torrentId);
print('Progress: ${(status.progress * 100).toStringAsFixed(1)}%');
print('Peers: ${status.numPeers}, Rate: ${status.downloadRate} B/s');

// Cleanup
client.dispose();
```

### Example App

The example app demonstrates all plugin capabilities:

```bash
cd flutter_seekserve/example

# iOS (requires native libs built first)
flutter build ios --no-codesign

# Android (requires native libs built first)
flutter build apk
```

**Screens:**
1. **Home** — paste torrent URL/magnet, see active torrents with progress, rates, peer count
2. **File Selection** — browse all files, video files highlighted, tap to stream
3. **Player** — `media_kit` video player with live status bar (progress, rates, peers, mode)

### Flutter Tests

```bash
cd flutter_seekserve
flutter test          # 15 Dart unit tests
flutter analyze       # Static analysis
```

### Requirements

| Platform | Minimum |
|----------|---------|
| iOS | 15.0 |
| Android | API 28 (Android 9) |
| Dart | 3.2+ |
| Flutter | 3.19+ |

---

## Flutter UI Package

The `flutter_seekserve_ui` package provides a complete set of themed widgets for torrent management and video playback. It has **zero Material/Cupertino dependency** — all widgets are built from `flutter/widgets.dart` only.

### Design Principles

- **Atomic Design** — atoms (buttons, badges) compose into composites (torrent tiles, file trees), which compose into player and screen-level widgets
- **Theme-driven** — every widget reads colours and styles from `SsTheme.of(context)`, no hardcoded values
- **No Material** — uses `WidgetsApp` instead of `MaterialApp`, `EditableText` instead of `TextField`, `GestureDetector` instead of `InkWell`
- **Custom painting** — `SsProgressBar` and `SsSlider` use `CustomPaint` for full control

### Widget Inventory

| Category | Widget | Purpose |
|----------|--------|---------|
| **Atom** | `SsButton` | Primary / secondary / danger button with press feedback |
| **Atom** | `SsIconButton` | Icon button with opacity feedback |
| **Atom** | `SsTextField` | Themed text input field |
| **Atom** | `SsProgressBar` | Linear progress bar (CustomPaint) |
| **Atom** | `SsBadge` | Pill-shaped coloured status badge |
| **Atom** | `SsChip` | Icon + label info chip |
| **Atom** | `SsSlider` | Horizontal drag slider (CustomPaint) |
| **Atom** | `SsCard` | Themed container card with optional tap |
| **Atom** | `SsDialog` | Overlay confirmation dialog (PageRouteBuilder) |
| **Composite** | `SsTorrentTile` | Torrent row: name, progress bar, DL/UL rates, peer count, state badge |
| **Composite** | `SsTorrentList` | Scrollable list with swipe-to-delete via `Dismissible` |
| **Composite** | `SsTorrentDetail` | Full metadata panel: infohash, size, files, playhead, deadlines |
| **Composite** | `SsFileTile` | File row with type icon (video/audio/subtitle/image/doc) |
| **Composite** | `SsFileTree` | Expandable folder tree, auto-skips single root dir |
| **Composite** | `SsTransferStats` | DL rate, UL rate, peer/seed count as `SsChip` widgets |
| **Composite** | `SsStreamModeBadge` | STREAM / ASSIST / DOWNLOAD badge with mode colour |
| **Composite** | `SsAddTorrentBar` | URI text input + paste from clipboard + add button |
| **Composite** | `SsAddTorrentDialog` | Full-screen overlay dialog for magnet URI / .torrent path input |
| **Composite** | `SsDeleteConfirm` | 3-option dialog: Cancel / Keep files / Delete all |
| **Composite** | `SsServerStatusPanel` | Server health diagnostics: ports, auth, rates, endpoints |
| **Player** | `SsSeekControls` | Slider + skip ±10s + play/pause via `media_kit` streams |
| **Player** | `SsLoadingCircle` | Loading circle (`SsSpinner`) of a film that wants to go, unless the app says the wait itself |
| **Player** | `SsPlayerStatusBar` | Download progress + transfer stats + stream mode |
| **Player** | `SsVideoPlayer` | Complete video player with HTTP probe, `media_kit`, all sub-widgets |
| **Player** | `SsHoldOverlay` | The panel of a wait of the host app, with its ways out |
| **Player** | `SsTrackSelector` | Audio and subtitle tracks, with the host's own choices |
| **Controller** | `SsTorrentManager` | `ChangeNotifier` wrapping `SeekServeClient`, poll + events |

### Usage

```dart
import 'package:flutter_seekserve_ui/flutter_seekserve_ui.dart';

// Wrap your app with the theme
SsTheme(
  data: SsThemeData.dark(),
  child: MyApp(),
);

// Custom theme
SsTheme(
  data: SsThemeData.dark().copyWith(
    primary: Color(0xFFFF5722),
    downloading: Color(0xFF00BCD4),
  ),
  child: MyApp(),
);

// Use widgets anywhere
SsTorrentList(
  torrents: manager.statuses,
  onTap: (status) => navigateToDetail(status.torrentId),
  onDelete: (status) => manager.removeTorrent(status.torrentId),
);

// File tree with auto-play
SsFileTree(
  files: fileList,
  onFileTap: (file) => manager.selectAndStream(torrentId, file.index),
);

// Complete video player
SsVideoPlayer(
  streamUrl: 'http://127.0.0.1:54321/stream/abc.../8?token=xxx',
  torrentStatus: currentStatus,  // optional, shows status bar
);
```

### Tests

```bash
cd flutter_seekserve_ui
flutter test          # theme, format, atoms, player (160)
flutter analyze       # 0 errors
```

---

## Flutter App (Example)

The `flutter_seekserve_app` is an **example application** that demonstrates how to integrate the SeekServe SDK into a real Flutter project. It serves as a reference implementation showing the recommended patterns for torrent management, file browsing, and video playback using `flutter_seekserve` and `flutter_seekserve_ui`. Built entirely with `WidgetsApp` (not `MaterialApp`) to showcase the Material-free widget library.

### Screens

| Screen | Route | Widgets Used |
|--------|-------|-------------|
| **Home** | `/` | `SsAddTorrentBar`, `SsTorrentList`, `SsBadge`, `SsDeleteConfirm` |
| **Torrent Detail** | `/detail` | `SsTorrentDetail`, `SsFileTree`, `SsIconButton` |
| **Player** | `/player` | `SsVideoPlayer`, `SsSeekControls`, `SsLoadingCircle`, `SsPlayerStatusBar` |

### State Management

The app uses `SsTorrentManager` (from the UI package) as a `ChangeNotifier`, injected via `ManagerScope` (`InheritedWidget`):

```dart
// Access from any widget
final manager = context.manager;
manager.addTorrent('magnet:?xt=urn:btih:...');
manager.selectAndStream(torrentId, fileIndex);
```

### Running

```bash
cd flutter_seekserve_app

# iOS (requires native libs built first)
flutter run --device-id <simulator_or_device>

# Android
flutter run
```

---

## Usage

### Typical Workflow

```
1. Create engine        ->  ss_engine_create(config_json)
2. Start HTTP servers   ->  ss_start_server(engine, 0, &port)
3. Add torrent          ->  ss_add_torrent(engine, "path.torrent", id_buf, 128)
4. Wait for metadata    ->  (event callback fires "metadata_received")
5. List files           ->  ss_list_files(engine, id, &json)
6. Select file          ->  ss_select_file(engine, id, file_index)
7. Get stream URL       ->  ss_get_stream_url(engine, id, file_index, &url)
8. Open in VLC          ->  vlc <url>
9. Cleanup              ->  ss_engine_destroy(engine)
```

### VLC Example

```bash
# Start the demo
./build/debug/seekserve-demo/seekserve-demo fixtures/Sintel_archive.torrent

# Output:
#   Stream URL: http://127.0.0.1:54321/stream/e4d37e62.../8?token=abc123
#
# Open in VLC:
vlc "http://127.0.0.1:54321/stream/e4d37e62.../8?token=abc123"
```

VLC will:
- Send `HEAD` to discover file size and `Accept-Ranges: bytes`
- Send `Range: bytes=0-` to start playback
- Send seek requests (`Range: bytes=N-`) when scrubbing

---

## Testing the System

### Test Torrent: Sintel (CC BY 3.0)

SeekServe ships with a reference torrent for end-to-end testing:

**Sintel** is an open-source short film by the [Blender Foundation](https://durian.blender.org/), released under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).

| Property | Value |
|----------|-------|
| Infohash | `e4d37e62d14ba96d29b9e760148803b458aee5b6` |
| Files | 12 total (4 MP4, 1 MKV, 1 OGV, 1 AVI, subtitles, poster) |
| Test target | Index 8 — `sintel-2048-stereo_512kb.mp4` (73.8 MB) |

```
Index  Size       File
-----  ---------  ------------------------------------------
  0       483 B   Sintel.de.srt
  1       549 B   Sintel.en.srt
  2       471 B   Sintel.es.srt
  3       487 B   Sintel.fr.srt
  4       459 B   Sintel.it.srt
  5       466 B   Sintel.nl.srt
  6       466 B   Sintel.pl.srt
  7       509 B   Sintel.pt.srt
  8    73.8 MB    sintel-2048-stereo_512kb.mp4    <-- test target
  9   296.1 MB    Sintel (Surround).mp4
 10   269.3 MB    Sintel.2010.720p.mkv
 11   129.5 KB    poster.jpg
```

### Quick Functional Test

```bash
# 1. Build and run the demo
./setup.sh debug
./build/debug/seekserve-demo/seekserve-demo fixtures/Sintel_archive.torrent

# 2. Open the stream URL in VLC
vlc "http://127.0.0.1:PORT/stream/TORRENT_ID/8?token=TOKEN"

# 3. Verify:
#    - Playback starts within seconds (streaming-first mode)
#    - Seek forward/backward responds within 1-2s (seek boost activates)
#    - Piece scheduler prioritizes hot window around playhead
```

### Manual HTTP Verification

```bash
# HEAD request
curl -I "http://127.0.0.1:PORT/stream/TORRENT_ID/8?token=TOKEN"
# -> 200 OK, Accept-Ranges: bytes, Content-Length: 77395579, Content-Type: video/mp4

# Range request (first 1KB)
curl -r 0-1023 -o /dev/null -w "%{http_code}" \
  "http://127.0.0.1:PORT/stream/TORRENT_ID/8?token=TOKEN"
# -> 206

# Invalid token
curl -I "http://127.0.0.1:PORT/stream/TORRENT_ID/8?token=wrong"
# -> 403 Forbidden
```

### Control API Verification

```bash
TOKEN="your_auth_token"
BASE="http://127.0.0.1:CONTROL_PORT"

curl -H "Authorization: Bearer $TOKEN" "$BASE/api/torrents"
curl -H "Authorization: Bearer $TOKEN" "$BASE/api/torrents/TORRENT_ID/files"
curl -H "Authorization: Bearer $TOKEN" "$BASE/api/torrents/TORRENT_ID/status"
curl -H "Authorization: Bearer $TOKEN" "$BASE/api/torrents/TORRENT_ID/stream-url"
```

---

## C API (FFI)

The C API (`seekserve_c.h`) provides a stable, FFI-friendly interface:

```c
// Lifecycle
SeekServeEngine* ss_engine_create(const char* config_json);
void             ss_engine_destroy(SeekServeEngine* engine);

// Torrents
ss_error_t ss_add_torrent(engine, uri, out_id, id_len);
ss_error_t ss_remove_torrent(engine, torrent_id, delete_files);
ss_error_t ss_pause_torrent(engine, torrent_id);
ss_error_t ss_resume_torrent(engine, torrent_id);   // back into the download queue
ss_error_t ss_start_torrent(engine, torrent_id);    // outside the queue, for streaming
ss_error_t ss_force_reannounce(engine, torrent_id);
ss_error_t ss_recheck_torrent(engine, torrent_id);  // check the pieces on disk again
ss_error_t ss_remove_trackers(engine, torrent_id, trackers_json);  // a JSON array; kept away at the next start too
ss_error_t ss_list_torrents(engine, &out_json);

// Files
ss_error_t ss_list_files(engine, torrent_id, &out_json);
ss_error_t ss_select_file(engine, torrent_id, file_index);
ss_error_t ss_set_wanted_files(engine, torrent_id, reader_file, background_file);  // -1 = none
ss_error_t ss_fetch_ends_ahead(engine, torrent_id, file_index);  // the start and the end of a file, ahead
ss_error_t ss_get_stream_url(engine, torrent_id, file_index, &out_url);
ss_error_t ss_get_status(engine, torrent_id, &out_json);

// Server and network
ss_error_t ss_start_server(engine, port, &out_port);
ss_error_t ss_stop_server(engine);
ss_error_t ss_set_proxy(engine, proxy_json);
ss_error_t ss_set_upload_gear(engine, gear);        // normal, reduced, off

// Shares: one file for one device of the network, a TV
ss_error_t ss_open_share(engine, torrent_id, file_index, bind_address, peer_address, &out_json);
ss_error_t ss_open_file_share(engine, file_path, bind_address, peer_address, &out_json);
ss_error_t ss_open_share_with_subtitles(...);       // the same, subtitles put into the file
ss_error_t ss_open_file_share_with_subtitles(...);
ss_error_t ss_get_share_subtitles(engine, share_id, &out_json);
ss_error_t ss_close_share(engine, share_id);

// Events
ss_error_t ss_set_event_callback(engine, callback_fn, user_data);

// Memory
void ss_free_string(char* str);  // MUST call on all library-allocated strings
```

Error codes: `SS_OK` (0), `SS_ERR_INVALID_ARG`, `SS_ERR_NOT_FOUND`, `SS_ERR_METADATA_PENDING`, `SS_ERR_TIMEOUT`, `SS_ERR_IO`, `SS_ERR_ALREADY_RUNNING`, `SS_ERR_CANCELLED`.

See [docs/C_API.md](docs/C_API.md) for the full reference.

---

## REST Control API

```
POST   /api/torrents                      Add torrent (body: {"uri":"..."})
GET    /api/torrents                      List all torrents
GET    /api/torrents/{id}/files           List files in torrent
POST   /api/torrents/{id}/files/{fi}/select   Select file for streaming
GET    /api/torrents/{id}/status          Torrent status + metrics
GET    /api/torrents/{id}/stream-url      Get stream URL for selected file
POST   /api/torrents/{id}/pause           Pause
POST   /api/torrents/{id}/resume          Resume
DELETE /api/torrents/{id}                 Remove torrent
GET    /api/cache                         List cached files
POST   /api/server/stop                   Graceful shutdown
```

Authentication: `Authorization: Bearer <token>` header or `?token=<token>` query parameter.

All responses include `Access-Control-Allow-Origin: *` for CORS.

A request does what the C API call of the same name does: a torrent added here is there at the next start, a file selected here has its stream.

---

## Configuration

Engine configuration is passed as JSON to `ss_engine_create()` (C API) or via `SeekServeConfig` (Dart):

```json
{
    "save_path": "./downloads",
    "auth_token": "my_secret_token",
    "stream_port": 0,
    "control_port": 0,
    "max_storage_bytes": 0,
    "cache_db_path": "seekserve_cache.db",
    "log_level": "info",
    "enable_webtorrent": true,
    "extra_trackers": [
        "udp://tracker.opentrackr.org:1337/announce",
        "wss://tracker.webtorrent.dev"
    ]
}
```

| Field | Default | Description |
|-------|---------|-------------|
| `save_path` | `./downloads` | Download directory |
| `auth_token` | (empty) | Auth token for HTTP servers |
| `stream_port` | `0` (auto) | HTTP Range server port |
| `control_port` | `0` (auto) | Control API server port |
| `max_storage_bytes` | `0` (unlimited) | Offline cache quota: past it the oldest entries leave the index, and are no longer `offline_ready`; no file is deleted |
| `cache_db_path` | `seekserve_cache.db` | SQLite database path |
| `log_level` | `info` | `debug`, `info`, `warn`, `error` |
| `enable_webtorrent` | `false` | Enable WebRTC-based BitTorrent peers |
| `extra_trackers` | `[]` | Additional tracker URLs (including `wss://` for WebTorrent) |
| `ca_cert_file` | (empty) | PEM file of CAs for HTTPS trackers and web seeds, added to the TLS library's defaults; required on Android, which has no default CA locations for OpenSSL |
| `max_concurrent_torrents` | libtorrent's | Active downloads at a time (the download queue); `ss_start_torrent` bypasses it |
| `proxy_enabled`, `proxy_hostname`, `proxy_port` | off | SOCKS5 proxy for peers and trackers, also set later with `ss_set_proxy` |
| `resume_data` | `false` | Keep each torrent's resume data (no peer addresses) and restore torrents from it, paused |
| `resume_save_interval` | `0` | Seconds between saves of a torrent that changed while the servers run; `0` = only on events |
| `close_redundant_connections` | `true` | With every wanted piece there, disconnect the seeds; `false` keeps them for the next file of a pack |
| `min_reconnect_time` | `60` | Seconds before a peer that was let go is taken back |
| `tracker_answer_timeout` | `30` | Seconds a tracker has to answer before it counts as not reached |

The keys of the stream servers, of the start of a stream, of a passenger and of the sharing are in [docs/C_API.md](docs/C_API.md).

---

## Testing

### Run All Tests

```bash
cd build/debug && ctest          # All tests at once

# Or individually:
./build/debug/tests/seekserve-unit-tests          # unit tests
./build/debug/tests/seekserve-integration-tests    # integration tests
./build/debug/tests/seekserve-capi-tests           # C API tests (off the network only with the filter of RESUME.md)
```

The current counts, and the filters that keep a run off the network, are in [RESUME.md](RESUME.md). The breakdown below is the one of the first release (189 tests); the suites have grown since.

### Test Breakdown

```
189 tests total
|
+-- Unit (138)
|   +-- ByteRangeMapper       Byte-to-piece mapping, cross-boundary, multi-file offset
|   +-- PieceAvailability     Atomic bitfield, contiguous calc, progress, reset
|   +-- MetadataCatalog       File enumeration, selection, priorities, Sintel torrent
|   +-- ByteSource            Read available/unavailable, wait, cancel, timeout
|   +-- StreamingScheduler    Deadlines, seek boost, budget, mode switching
|   +-- RangeParser           20+ cases: closed, open, suffix, malformed, edge cases
|   +-- OfflineCache          CRUD, LRU eviction, quota, persistence, Sintel files
|   +-- C API                 Lifecycle, null guards, buffer handling, full lifecycle
|
+-- Integration (32)
|   +-- SessionLifecycle      Real lt::session, metadata, file selection
|   +-- HttpRangeServer       HTTP GET/HEAD, 200/206/403/404/416, data verification
|   +-- EndToEndStream        Control API + torrent + file selection
|   +-- Stress                20-thread concurrency, 50-request seek, connection limits
|
+-- C API (19)
    +-- Engine lifecycle, add/remove torrent, list files, server start/stop
```

### Sanitizer Builds

```bash
./setup.sh asan    # AddressSanitizer
./build/asan/tests/seekserve-unit-tests

./setup.sh tsan    # ThreadSanitizer
./build/tsan/tests/seekserve-unit-tests
```

### Flutter Tests

```bash
cd flutter_seekserve
flutter test          # the models (32)
flutter analyze       # one known error, in the example app (RESUME.md)

cd flutter_seekserve_ui
flutter test          # theme, atoms, utils, player (160)
flutter analyze       # Static analysis (0 errors)
```

---

## Cross-Compilation

### iOS (arm64 device + arm64 simulator)

```bash
scripts/build-ios.sh
```

Builds a static XCFramework combining 22+ static libraries (libtorrent, Boost, BoringSSL, seekserve) per architecture slice. Output:

```
build/ios-xcframework/seekserve.xcframework
```

### Android (arm64-v8a, x86_64)

```bash
scripts/build-android.sh
```

What it does, its options and its output are in the [Build Commands Reference](#scriptsbuild-androidsh----android-cross-compilation).

On a machine with nothing but Docker:

```bash
docker build --platform linux/amd64 -f docker/android.Dockerfile --output build/docker .
```

### Flutter Native Build (all-in-one)

```bash
scripts/build-flutter-natives.sh all     # iOS + Android
scripts/build-flutter-natives.sh ios     # iOS only
scripts/build-flutter-natives.sh android # Android only
```

Builds for all platforms and copies the artifacts into the Flutter plugin directories.

### Cross-Compile Notes

- **iOS**: uses vcpkg `arm64-ios` / `arm64-ios-simulator` triplets. Static library (`SEEKSERVE_CAPI_STATIC=ON`).
- **Android**: uses vcpkg `arm64-android` / `arm-neon-android` / `x64-android` triplets. Shared library.
- **Android NDK**: 28.2.13676358 and no other, so that every machine compiles the same.
- **Android host**: macOS or x86_64 Linux; Google has no NDK for Linux on ARM.
- **Android minSdk 28**: required because Boost.Asio uses `std::aligned_alloc` (API 28+).
- **WebTorrent**: off in both scripts unless `SEEKSERVE_ENABLE_WEBTORRENT=ON`.

---

## The Slim Android Library

`scripts/build-android.sh` leaves out of `libseekserve.so` everything the engine does not use. The C API, the HTTP servers, the database and what goes over the network are the same.

| arm64-v8a, stripped | Before | Now |
|---|---|---|
| In the APK | 15.85 MB | **3.36 MB** |
| Compressed | 6.20 MB | **1.74 MB** |
| Symbols it shows | 14,672 | 30, the C API |

### Results

- **3,362,120 bytes** for arm64-v8a, stripped: 79% less than before.
- **On a phone** (Essential PH-1, Android 15), with the tests built the same way: 367 unit tests, 51 of the C API on the library that ships, 170 of integration, all passed; one is skipped, as it needs RTTI.
- **libtorrent** is at `59b9c607b` of `RC_2_1` (25 December 2026), newer than 2.1.3.
- **Defects found on the way and corrected**, most of them older than this work: the ends of the next episode forgotten, a crash when the engine closed during a request to the control API, servers that did not start again, a file chosen before the start that was not served, resume data lost. They are in the [CHANGELOG](CHANGELOG.md).

### What went, and what it weighed

| Cut | MB |
|---|---|
| The library shows only `ss_*`: the linker drops what nobody reaches | 2.5 |
| Compiled for size (`-Oz`, LTO, no RTTI, relocations as a bitmap), and without spdlog, fmt, `std::regex`, string streams and the C++ locales, for a [small logger](seekserve-core/include/seekserve/logger.hpp) and plain code | 4.7 |
| OpenSSL 3, first cut down, then BoringSSL in its place | 3.4 |
| Parts of libtorrent the engine never uses (patch 0004) | 1.3 |
| SQLite generated with only what the cache asks | 0.6 |

The figures were taken one after the other while the work went on: they say where the weight was, not what each is worth alone.

`-Oz` costs no measurable CPU while downloading (9.5 s for 384 MB on loopback, on a Mac, as with `-O2`), and the stream server gives 1,200 MiB/s instead of 1,900: a film asks for ten. `-Os` would be 4.0 MB, `-O2` 4.5.

**Out of libtorrent:** its log, the alerts the engine has no handler for, I2P, HTTP proxies, UPnP and NAT-PMP, local peer discovery, torrents with a certificate, mutable torrents, super-seeding, share mode, predictive pieces, the `pread` disk. **Still in:** DHT, uTP, peer exchange, encrypted peers, SOCKS5, v1, v2 and hybrid torrents, HTTPS trackers, web seeds, piece deadlines.

### Where each cut is

| File | |
|---|---|
| `cmake/slim.cmake` | the parts of libtorrent, the compiler and linker options, each with its reason |
| `patches/libtorrent/0004-*` | the switches libtorrent did not have |
| `vcpkg-ports/` | BoringSSL and the small SQLite: sources, checksums, options |
| `seekserve-capi/exports.map` | the symbols the library shows |

### What to know

- **An alert the engine starts to handle** goes into `is_alert_used()` of patch 0004 too, or it never comes.
- **An SQL the cache did not use before** may be one SQLite was built without: the list is in `vcpkg-ports/seekserve-sqlite/portfile.cmake`.
- **To look into a problem of libtorrent** build with `SEEKSERVE_SLIM=OFF`: the slim library has no libtorrent log.
- **The other builds are not slim**: iOS and the desktop have the whole of libtorrent and of SQLite.
- **The size is checked**: `build-android.sh` stops if the arm64 library grows more than 3%. The limit is `most_bytes` there.

### BoringSSL, for every build

HTTPS trackers and web seeds, and the hashes of the pieces, go through [BoringSSL](https://boringssl.googlesource.com/boringssl), Google's own OpenSSL, on every platform. `CMakeLists.txt` takes OpenSSL in its place only with `SEEKSERVE_ENABLE_WEBTORRENT=ON`, as `libdatachannel` is written for it.

- It speaks TLS 1.2 and 1.3: a tracker with only older ones is not reached.
- Google promises no stable versions to others, so ours is fixed. **To update it**, for a security fix above all: the tag in `vcpkg-ports/boringssl/vcpkg.json`, the `SHA512` in its `portfile.cmake`, then the tests.
- It is linked into the app statically on iOS: an app with another BoringSSL or OpenSSL inside may not link, as with OpenSSL before.

### The same library from any machine

The NDK, vcpkg, every dependency and libtorrent are at a fixed version, with the checksum of what is downloaded, and no path of the machine goes into the library. A Mac and a bare Ubuntu gave the same bytes, but for the 20 of the build id, which follows the debug symbols: `build-android.sh` prints a `code sha256` without it, to compare two machines.

| Machine | |
|---|---|
| Mac with Apple silicon | built here |
| x86_64 Linux, or Docker | built from a bare Ubuntu 24.04, before the last changes |
| Intel Mac, a macOS VM with nothing on it | supported by the script, not tried yet |
| Linux on ARM | only through Docker with `--platform linux/amd64`: Google has no NDK for it |

The `code sha256` of the library described here is `5f10f4e9b17a0dd422210c2998a1445f1baae0d3102d0317280d0e87f6436bfd`.

### Testing it

```bash
cmake --preset slim && cmake --build --preset slim
./build/slim/tests/seekserve-unit-tests
```

It is the slim library with its tests, for the machine at hand: BoringSSL, the small SQLite and the cut libtorrent, with libtorrent's log, which one test reads. The filters that keep a run off the network are those of [RESUME.md](RESUME.md).

---

## WebTorrent

SeekServe supports WebTorrent (WebRTC-based BitTorrent) via libtorrent and libdatachannel.

### How It Works

When WebTorrent is enabled:
1. libtorrent is compiled with `TORRENT_USE_RTC` define
2. The STUN server (`stun.l.google.com:19302`) is configured for NAT traversal
3. WebTorrent trackers (e.g. `wss://tracker.webtorrent.dev`) can be added via `extra_trackers`
4. The SDK can connect to both standard BitTorrent peers AND WebRTC-based browser peers

### Enabling WebTorrent

**Build time** (CMake):
```bash
-DSEEKSERVE_ENABLE_WEBTORRENT=ON    # Off by default on every platform
```

The mobile scripts (`scripts/build-android.sh`, `scripts/build-ios.sh`, `scripts/dev-ios-sim.sh`) pass `OFF` unless `SEEKSERVE_ENABLE_WEBTORRENT=ON` is set: WebRTC connections do not go through the SOCKS proxy.

**Runtime** (config JSON):
```json
{
    "enable_webtorrent": true,
    "extra_trackers": ["wss://tracker.webtorrent.dev"]
}
```

**Dart API:**
```dart
SeekServeConfig(
  enableWebtorrent: true,
  extraTrackers: ['wss://tracker.webtorrent.dev'],
)
```

### WebTorrent Build Requirements

WebTorrent pulls additional dependencies via recursive git submodules:
- **libdatachannel** — WebRTC Data Channels
- **libjuice** — ICE / NAT traversal
- **usrsctp** — SCTP protocol
- **plog** — Logging (header-only)

These are automatically initialized by `setup.sh` (`git submodule update --init --recursive --force`).

### Disabling WebTorrent

```bash
-DSEEKSERVE_ENABLE_WEBTORRENT=OFF
```

The SDK falls back to standard BitTorrent only. It is off in the presets and in the mobile scripts, and the slim library cannot have it.

---

## Documentation Index

| Document | Description |
|----------|-------------|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Module overview, data flow, thread model, design decisions |
| [docs/HTTP_RANGE_SPEC.md](docs/HTTP_RANGE_SPEC.md) | HTTP endpoint format, Range handling (RFC 7233), response codes, MIME types |
| [docs/SCHEDULER_POLICY.md](docs/SCHEDULER_POLICY.md) | Hot window, lookahead, seek boost, deadline budget, mode switching |
| [docs/STORAGE_POLICY.md](docs/STORAGE_POLICY.md) | Piece storage, file selection, SQLite cache, LRU eviction, quota |
| [docs/SECURITY.md](docs/SECURITY.md) | Loopback binding, token auth, connection limits, logging safety |
| [docs/C_API.md](docs/C_API.md) | C function reference, error codes, config JSON, memory management |

---

## Dependencies

| Dependency | Source | Purpose |
|------------|--------|---------|
| [libtorrent](https://github.com/arvidn/libtorrent) | Git submodule (a commit of RC_2_1), with `patches/libtorrent/` applied by CMake | BitTorrent protocol, piece management, WebTorrent |
| [libdatachannel](https://github.com/nicknacknow/libdatachannel) | Nested submodule (via libtorrent) | WebRTC Data Channels for WebTorrent |
| Boost (Asio, Beast, JSON, System) | vcpkg | HTTP server, async I/O, JSON parsing |
| [BoringSSL](https://boringssl.googlesource.com/boringssl) | `vcpkg-ports/` | TLS and hashes for libtorrent |
| [OpenSSL](https://www.openssl.org/) | vcpkg | In its place, only with WebTorrent |
| [nlohmann/json](https://github.com/nlohmann/json) | vcpkg | JSON serialization (C++ side) |
| [SQLite3](https://www.sqlite.org/) | vcpkg; `vcpkg-ports/` in the slim library | Offline cache persistence |
| [Google Test](https://github.com/google/googletest) | vcpkg | Unit and integration testing |
| [media_kit](https://github.com/media-kit/media-kit) | pub.dev (UI + app) | Video player for Flutter (libmpv-based) |
| [path_provider](https://pub.dev/packages/path_provider) | pub.dev (app) | Platform-specific document directory |

---

## License

SeekServe is proprietary software. All rights reserved.

Test torrent (`fixtures/Sintel_archive.torrent`) is [Sintel](https://durian.blender.org/) by the Blender Foundation, licensed under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).
