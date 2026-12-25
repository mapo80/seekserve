# C API Reference

## Overview

The C API (`seekserve_c.h`) provides an opaque handle-based interface for embedding SeekServe in any language with C FFI support (Dart/Flutter, Swift, Kotlin, etc.).

## Engine Lifecycle

```c
// Create engine with JSON config (or NULL/empty for defaults)
SeekServeEngine* ss_engine_create(const char* config_json);

// Destroy engine (stops servers, frees all resources)
void ss_engine_destroy(SeekServeEngine* engine);
```

### Config JSON

```json
{
    "save_path": "./downloads",
    "auth_token": "my_secret_token",
    "stream_port": 0,
    "control_port": 0,
    "max_storage_bytes": 0,
    "cache_db_path": "seekserve_cache.db",
    "log_level": "info",
    "enable_webtorrent": false,
    "extra_trackers": ["udp://tracker.example.com:6969"],
    "ca_cert_file": "/path/to/ca-bundle.pem"
}
```

All fields are optional. Unknown fields are ignored.

The stream servers take three more keys, in seconds (app BUG-88): `read_timeout` (default
30) for the whole request to arrive; `connection_timeout` (default 0 = no limit) for a write
to the newest reader of a stream; `stale_reader_timeout` (default 0 = no limit) for a reader
that a newer request of its stream left behind. See `HTTP_RANGE_SPEC.md`.

The start of a stream with priority takes two more (app BUG-228): `startup_focus_bytes`
(default 0 = off) and `startup_focus_timeout` (seconds, default 30). When a reader starts or
jumps far, the pieces of its first so many bytes come first and every other wanted piece
last, until those bytes are there or the time passed. `wait_focus_after` (seconds, default
0 = never; app BUG-246): a reader that waits for the same piece and gets no block of it this
long gets that piece asked first (its deadline the only one, so libtorrent cancels the peers'
requests of other pieces) and each of its blocks asked of a second peer too, without waiting
for the time a piece usually takes (app BUG-898; `patches/libtorrent/0002-…`), again after
each such while, as long as a connected peer has it;
libtorrent asks a peer for a piece with a deadline only while the peer's queue is short, and
through Tor the queue of pieces not due can keep it from being asked at all. The status says
`wait_kicks`, how many times that happened, and `total_redundant`, the bytes that came twice.

`listener_need_pieces` (default 0 = never) and `listener_need_deadline_ms` (default 0; app
BUG-831): while the film waits for a passenger, a passenger read with `need=1` that finds
nothing asks for its first so many missing pieces, outside the player's deadlines, with that
deadline, again at each such read (`HTTP_RANGE_SPEC.md`). The status says `listener_needs`,
how many reads asked.
While no reader ever came to the file, those pieces are the only urgent ones, for `listener_lead_ms`
(default 30000; app BUG-895) after the last such read.

`urgent_horizon_ms` (default 0 = off; app BUG-897): at most so many of the reader's pieces are
urgent as the download brings in this long, at least `urgent_floor_bytes` (default 2621440) of
them and never fewer than two (`SCHEDULER_POLICY.md`).

`piece_cache_bytes` (default 16 MB): a piece that arrives during a stream is read through
libtorrent, which has it before it is written to the file (app BUG-236); a stream keeps so
many bytes of such pieces for its next chunks, always at least one piece.

Downloads, sharing and resume data:

| Key | Default | Meaning |
|---|---|---|
| `max_concurrent_torrents` | 0 = libtorrent's (3) | How many queued torrents download at once |
| `resume_data` | `false` | Keep each torrent's resume data, without peer addresses, and restore torrents from it, paused |
| `resume_save_interval` | 0 = only on events | Seconds between saves of a torrent that changed |
| `close_redundant_connections` | `true` | With every wanted piece there, disconnect the seeds; `false` keeps them for the next file of a pack |
| `min_reconnect_time` | 60 | Seconds before a peer that was let go is taken back |
| `tracker_answer_timeout` | 30 | Seconds a tracker has to answer before it counts as not reached |
| `share_when_finished` | `true` | `false`: a torrent with every wanted piece gives almost nothing (a byte a second) and makes no new connection only to give |
| `reduced_upload_slots` | 2 | How many peers get pieces from us in the reduced gear (`ss_set_upload_gear`) |
| `tap_reopen_grace_ticks` | 2 | With `share_when_finished` off, ticks a torrent that wants pieces again keeps sharing before a finished state can stop it |
| `peer_share_interval` | 0 = never | Seconds between reads of who gave and got how many bytes, for the status |
| `log_to_system` | `false` | Android: warnings and errors to the system log too |

The proxy at start: `proxy_enabled` (default `false`), `proxy_hostname`, `proxy_port`, a SOCKS5 proxy for peers,
trackers and web seeds; later `ss_set_proxy`.

`ca_cert_file` is a PEM file with the CAs that HTTPS trackers and web seeds are
checked against, on top of OpenSSL's default locations. On Android it is
needed: the default locations do not exist there, and OpenSSL ignores
`SSL_CERT_FILE` in app processes, so without it every HTTPS tracker fails with
"certificate verify failed".

## Torrent Management

```c
// Add torrent from .torrent file path or magnet URI
// out_torrent_id: buffer for hex torrent ID (40 chars + null)
ss_error_t ss_add_torrent(SeekServeEngine* engine, const char* uri,
                           char* out_torrent_id, int32_t out_torrent_id_len);

// Remove torrent (optionally delete downloaded files)
ss_error_t ss_remove_torrent(SeekServeEngine* engine, const char* torrent_id,
                              bool delete_files);

// Pause / Resume torrent download and upload
ss_error_t ss_pause_torrent(SeekServeEngine* engine, const char* torrent_id);
ss_error_t ss_resume_torrent(SeekServeEngine* engine, const char* torrent_id);

// Resume a torrent outside the download queue (max_concurrent_torrents), as
// ss_add_torrent adds it: for streaming. ss_resume_torrent puts it back there.
ss_error_t ss_start_torrent(SeekServeEngine* engine, const char* torrent_id);

// Check the pieces on disk again: libtorrent keeps in memory the pieces it
// had, so a file deleted behind it stays whole until this is called.
ss_error_t ss_recheck_torrent(SeekServeEngine* engine, const char* torrent_id);

// Take trackers away (a JSON array of addresses), from the torrent, from the
// URI kept for it and from its resume data: the next start has them no more.
ss_error_t ss_remove_trackers(SeekServeEngine* engine, const char* torrent_id,
                               const char* trackers_json);

// Add a magnet with the metadata of its .torrent, which nobody then has to
// give: many clients refuse it for a private torrent. Id, trackers and saved
// address stay the magnet's; a torrent already here without metadata takes it;
// a file that cannot be read, or of another torrent, is not used.
ss_error_t ss_add_torrent_with_file(SeekServeEngine* engine, const char* magnet,
                                    const char* torrent_path,
                                    char* out_torrent_id, int32_t out_len);

// Asks the trackers again now, bypassing libtorrent's growing wait (17, 55, 117
// seconds...). Useful when SOCKS5/Tor is active (DHT disabled) and the initial
// announces fail because Tor circuits are not yet cached. Asked: those not reached,
// and those that answered, once their own `min interval` has passed. Left to
// libtorrent: those that refused (a failure, an HTTP error) or with a request under
// way. How often to call it is the caller's choice.
ss_error_t ss_force_reannounce(SeekServeEngine* engine, const char* torrent_id);

// List active torrent IDs (returns JSON array: ["id1","id2",...])
ss_error_t ss_list_torrents(SeekServeEngine* engine, char** out_json);
```

A magnet may carry marks: `x.added=<tracker, encoded>` for each tracker the client added to the source's own, or an empty `x.added=` when it added none. If the torrent turns out to be private (BEP 27) the engine takes those trackers away and turns its peer exchange off, at the metadata and again at each start; the saved URI stays as it was given. The marks do not cover the `extra_trackers` of the configuration.

`ss_remove_trackers` compares addresses without case, spaces around them or a `/` at the end; every other tracker stays. `SS_ERR_INVALID_ARG` for a list that is not a JSON array of strings (nothing changes), `SS_ERR_NOT_FOUND` for a torrent the engine does not have.

Torrents are automatically persisted to SQLite. On engine creation, previously added torrents are restored from the database: with `resume_data` on they come back paused, with their metadata and pieces; without it, from their URI, running.

## File Operations

```c
// List files in torrent (returns JSON: {"files":[{index,path,size,...}]})
ss_error_t ss_list_files(SeekServeEngine* engine, const char* torrent_id,
                          char** out_json);

// Select file for streaming (sets download priority)
ss_error_t ss_select_file(SeekServeEngine* engine, const char* torrent_id,
                           int32_t file_index);

// The two files the torrent wants from now on: the one a player reads and
// the one that downloads behind it (-1 for none)
ss_error_t ss_set_wanted_files(SeekServeEngine* engine, const char* torrent_id,
                                int32_t reader_file, int32_t background_file);

// The first and the last startup_focus_bytes of another file, ahead, while the
// reader's plays: the next episode's
ss_error_t ss_fetch_ends_ahead(SeekServeEngine* engine, const char* torrent_id,
                                int32_t file_index);

// Get HTTP stream URL for selected file
ss_error_t ss_get_stream_url(SeekServeEngine* engine, const char* torrent_id,
                              int32_t file_index, char** out_url);
```

`ss_select_file` asks for one file alone: every other file of the torrent stops, and the file gets a new stream each time. A pack that downloads one episode while a player reads another asks for both with `ss_set_wanted_files`: `reader_file` has the stream and the deadlines and comes first (its pieces are asked for before the other file's), `background_file` goes on behind it and takes over by itself once the reader's file is whole; `-1` is no file, for either or for both, and the same index twice is the reader. A player keeps its stream while only `background_file` changes; when `reader_file` changes or goes to `-1`, its stream ends and its file stops unless it is the new `background_file`. A torrent or a file that is not there is `SS_ERR_NOT_FOUND` and changes nothing; before the metadata, `SS_ERR_METADATA_PENDING`. After a restart with `resume_data` no file is a reader's: the one that was comes back unwanted when another downloaded behind it, and wanted as it was when it was alone.

## Status

```c
// Get torrent status as JSON
ss_error_t ss_get_status(SeekServeEngine* engine, const char* torrent_id,
                          char** out_json);
```

Status JSON includes: `torrent_id`, `name`, `progress`, `download_rate`, `upload_rate`, `num_peers`, `num_seeds`, `state`, `has_metadata`, `selected_file`, `offline_ready`, `files`, `stream_mode`, `playhead_piece`, `active_deadlines`.

`files` is there once the metadata is known: one entry for each file the torrent downloads (every file until one is selected, then the wanted files and the subtitle files), `{"index", "size", "downloaded", "complete"}`, with `"role"` on the files the engine was asked for: `"reader"` for the one a player reads, which has the stream and the deadlines, and `"background"` for the one that downloads behind it. `ss_select_file` asks for a reader alone, `ss_set_wanted_files` for the two together, and then the reader's file comes first. `selected_file` is the reader's file, or the background one when no player reads; `stream_mode`, `playhead_piece` and `active_deadlines` are there only with a reader. `downloaded` is the bytes of that file that are there, the blocks of unfinished pieces included; `complete` is true when every piece the file has a byte in is checked, which is when `file_completed` fires, and goes back to false if the pieces are lost (a file deleted behind the engine, seen at the next check). A file not whole also has `"holders"`: how many connected peers have every piece it still misses, choking peers included; 0 is nobody who could send the rest now (app BUG-784). With it, `"span_downloaded"` and `"span_size"`: the bytes of the pieces the file has a byte in, there and in all (whole pieces, and the finished blocks of those on their way). `ends_ahead_urgent` says whether the file asked ahead with `ss_fetch_ends_ahead` is a subtitle file, whose missing pieces then have a deadline (app DEC-811). `progress` counts the wanted pieces of the whole torrent, which with two wanted files is neither file's own number, and `offline_ready` is a stored note that the selected file completed once: for one file, read its entry in `files`.

## Server Control

```c
// Start HTTP servers (port=0 for auto-assign). They can be started again
// after a stop; the files selected before have their stream, at a new URL.
ss_error_t ss_start_server(SeekServeEngine* engine, uint16_t port,
                            uint16_t* out_port);

// Stop HTTP servers, and every share
ss_error_t ss_stop_server(SeekServeEngine* engine);
```

## Network

```c
// The SOCKS5 proxy of peers, trackers and web seeds, changed while running:
// {"enabled": true, "hostname": "127.0.0.1", "port": 9050}
ss_error_t ss_set_proxy(SeekServeEngine* engine, const char* proxy_json);

// How much the engine shares while it downloads: SS_UPLOAD_GEAR_NORMAL (0, as
// libtorrent would), _REDUCED (1, to fewer peers), _OFF (2, to none)
ss_error_t ss_set_upload_gear(SeekServeEngine* engine, int gear);
```

A JSON without `"enabled"` turns the proxy off. With port 0 every connection fails, which is how a
host keeps the engine closed until its proxy is ready. The upload gear is for a device that heats or
slows down (app DEC-996): our own requests for pieces never wait; any other value is
`SS_ERR_INVALID_ARG` and changes nothing.

### Shares

```c
// Serve the file a player reads to one device (a TV), on one address of a
// network: out_json = {"share_id": "...", "url": "http://<bind_address>:<port>/..."}
ss_error_t ss_open_share(SeekServeEngine* engine, const char* torrent_id,
                         int32_t file_index, const char* bind_address,
                         const char* peer_address, char** out_json);

// The same for a whole file on disk that is no torrent's (a complete
// download), inside save_path only
ss_error_t ss_open_file_share(SeekServeEngine* engine, const char* file_path,
                              const char* bind_address, const char* peer_address,
                              char** out_json);

// The two above with subtitles put into the file
ss_error_t ss_open_share_with_subtitles(SeekServeEngine* engine, const char* torrent_id,
                                        int32_t file_index, const char* bind_address,
                                        const char* peer_address,
                                        const char* subtitles_json, char** out_json);
ss_error_t ss_open_file_share_with_subtitles(SeekServeEngine* engine, const char* file_path,
                                             const char* bind_address,
                                             const char* peer_address,
                                             const char* subtitles_json, char** out_json);

// Where those subtitles are: {"state": "pending" | "ready" | "unsupported",
// "reason": "..."}
ss_error_t ss_get_share_subtitles(SeekServeEngine* engine, const char* share_id,
                                  char** out_json);

// Close it and its connections
ss_error_t ss_close_share(SeekServeEngine* engine, const char* share_id);
```

A share is a stream server of its own (app WORK-37): it listens on `bind_address` only
(never `0.0.0.0` or `::`), serves `peer_address` only, and its URL has a random path and
token, never the torrent's id. The file must be the one a player reads
(`ss_select_file`, `ss_set_wanted_files`); the share follows it when it is selected again.
`ss_open_file_share` needs no torrent and no peer (app DEC-627): `file_path` must be an absolute
path to a regular file inside `save_path`, links and `..` resolved; a relative path, a path
outside, a folder are `SS_ERR_INVALID_ARG`, a path with nothing there `SS_ERR_NOT_FOUND`.
Errors of `ss_open_share`: `SS_ERR_INVALID_ARG` (missing argument, an address that is not one, a wildcard),
`SS_ERR_NOT_FOUND` (no such torrent, a file no player reads, no such share), `SS_ERR_IO`
(servers not started, an address that cannot be listened on). See `HTTP_RANGE_SPEC.md`.

With subtitles (app DEC-618), for a TV that shows only those inside the file: a Matroska file is served
rebuilt on the fly with them as its default text track, an MP4 as a Matroska file made from it
(`video/x-matroska`); any other file, or one that cannot be rebuilt, goes as it is, and
`ss_get_share_subtitles` says so. `subtitles_json` is `{"language": "ita", "name": "Italiano",
"cues": [{"start_ms": 500, "end_ms": 2000, "text": "..."}]}`: three ASCII letters for the language
(optional, `"und"`), an optional name, at least one cue, each ending after its start, with UTF-8 text
without NUL; at most 20000 cues of 2048 bytes each and 4 MiB in all. Anything else is
`SS_ERR_INVALID_ARG`, before anything opens. The state is `pending` while the head and the index of
the file are not on the device; asked then, it tries the file at once, without waiting.

## Event Callback

```c
typedef void (*ss_event_callback_t)(const char* event_json, void* user_data);

// Set async event callback (pass NULL to clear)
ss_error_t ss_set_event_callback(SeekServeEngine* engine,
                                  ss_event_callback_t callback, void* user_data);
```

Events are JSON: `{"type":"metadata_received","data":{"torrent_id":"..."}}`.

## Memory Management

```c
// Free strings allocated by the library (every char** out parameter)
void ss_free_string(char* str);
```

**Important**: All `char**` out parameters return library-allocated strings. Callers **must** call `ss_free_string()` on these strings to avoid memory leaks. Passing `NULL` to `ss_free_string()` is safe (`delete[] nullptr` is a no-op per C++ standard).

## Error Codes

No call lets a C++ exception out of the library: a caller across the C boundary (JNI, Dart FFI) could not catch it. A torrent removed by another thread while a call was working on it is `SS_ERR_NOT_FOUND`, as if it had not been there; any other failure inside a call is `SS_ERR_IO`.

| Code | Value | Meaning |
|------|-------|---------|
| `SS_OK` | 0 | Success |
| `SS_ERR_INVALID_ARG` | -1 | Null pointer or invalid argument |
| `SS_ERR_NOT_FOUND` | -2 | Torrent or file not found |
| `SS_ERR_METADATA_PENDING` | -3 | Metadata not yet received |
| `SS_ERR_TIMEOUT` | -4 | Operation timed out |
| `SS_ERR_IO` | -5 | I/O error |
| `SS_ERR_ALREADY_RUNNING` | -6 | Server already running |
| `SS_ERR_CANCELLED` | -7 | Operation cancelled |

## Null Safety

All functions accepting `SeekServeEngine*` return `SS_ERR_INVALID_ARG` when passed NULL. `ss_engine_destroy(NULL)` is a safe no-op (`delete nullptr`). `ss_free_string(NULL)` is a safe no-op (`delete[] nullptr`).

## Thread Safety

The C API is thread-safe. All functions can be called from any thread. Event callbacks are invoked from internal threads — callers should not block in callbacks.
