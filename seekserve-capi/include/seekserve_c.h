#ifndef SEEKSERVE_C_H
#define SEEKSERVE_C_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SeekServeEngine SeekServeEngine;

typedef int32_t ss_error_t;
#define SS_OK                    0
#define SS_ERR_INVALID_ARG      -1
#define SS_ERR_NOT_FOUND        -2
#define SS_ERR_METADATA_PENDING -3
#define SS_ERR_TIMEOUT          -4
#define SS_ERR_IO               -5
#define SS_ERR_ALREADY_RUNNING  -6
#define SS_ERR_CANCELLED        -7

typedef void (*ss_event_callback_t)(const char* event_json, void* user_data);

// config_json keys added for resume data (both optional; without them the
// engine behaves as before):
//   "resume_data" (bool): keep each torrent's resume data in the cache
//     database, without peer addresses, and restore torrents from it; a
//     restored torrent then has its metadata at once and comes back paused.
//   "resume_save_interval" (int, seconds): how often a torrent that changed
//     is saved again while the servers run; 0 or absent = only on events
//     (metadata, a completed file, a pause, ss_engine_destroy).
// config_json keys for the peers of a complete torrent (both optional;
// without them libtorrent's defaults hold):
//   "close_redundant_connections" (bool, default true): with every wanted
//     piece there, disconnect the seeds; false keeps them, so the next file
//     of a pack starts at once (app BUG-198).
//   "min_reconnect_time" (int, seconds, default 60): how long a peer that
//     was let go waits before it is taken back.
//   "tracker_answer_timeout" (int, seconds, default 30): how long a tracker
//     has to answer before it counts as not reached (app #542).
//   "peer_share_interval" (int, seconds, default 0 = never): how often each
//     connection of a torrent is read, besides when it closes and at the
//     tick after a status, for the bytes
//     of pieces each kind of peer gave and got since the torrent was added
//     ("peer_share" in the status; app DEC-995, BUG-792). Read with the two
//     keys above.
//   "share_when_finished" (bool, default true): false closes the tap of a
//     torrent with every wanted piece to a byte a second, opened again before
//     it asks for pieces ("upload_tap_closed" in the status; app DEC-996).
//   "tap_reopen_grace_ticks" (int, default 2): seconds a tap just opened
//     stays open before a finished state can close it again.
//   "reduced_upload_slots" (int, default 2): the peers served in the reduced
//     gear of ss_set_upload_gear.
// Both are read after every other key: a value of the wrong type cannot
// cost the proxy or the resume settings.
// config_json keys for the stream servers (all optional, in seconds; read
// after the keys above, for the same reason; app BUG-88):
//   "read_timeout" (default 30): how long a client may take to send its
//     whole request; then the connection is closed. 0 = no limit.
//   "connection_timeout" (default 0 = no limit): how long a write to the
//     newest reader of a stream may wait for the client to read. With 0 a
//     paused player keeps its connection.
//   "stale_reader_timeout" (default 0 = no limit): how long a reader that a
//     newer request of the same stream left behind may wait, for its client
//     or for pieces, before it is closed. A TV that seeks leaves its old
//     connection open without reading it. Whatever this says, when every
//     slot is taken the oldest reader left behind makes room for a new
//     connection.
// config_json keys for the start of a stream with priority (both optional;
// read after every key above, for the same reason; app BUG-228, DEC-656):
//   "startup_focus_bytes" (int, default 0 = off): when a reader starts or
//     jumps far, the pieces of its first so many bytes go to the top
//     priority and every other wanted piece to the lowest (never to zero),
//     until those bytes are there. Through Tor this keeps the pieces a
//     player waits for from queuing behind the rest of the file. For an
//     MP4 or QuickTime file the file's last so many bytes too, where its
//     index may be (app BUG-231).
//   "startup_focus_timeout" (int, seconds, default 30): the longest such a
//     start lasts; then the files' priorities hold again.
//   "wait_focus_after" (int, seconds, default 0 = never; app BUG-246,
//     DEC-670): a reader that waits for the same piece and gets no block of
//     it this long gets that piece asked first, again after each such while,
//     as long as a connected peer has it. libtorrent asks a peer for a piece
//     with a deadline only while the peer's queue is short, and through Tor
//     the queue of pieces not due can keep it from being asked at all.
// config_json key for the pieces a stream reads through libtorrent
// (optional; read after the keys above; app BUG-236, DEC-657):
//   "piece_cache_bytes" (int, default 16 MB): how many bytes of such pieces a
//     stream keeps for its next chunks, always at least one piece. A piece
//     that arrives during the stream is read through libtorrent, which has
//     it before it is written to the file.
// config_json keys for a passenger the film waits for (optional; read after
// the keys above; app BUG-831, DEC-1080):
//   "listener_need_pieces" (int, default 0 = never): a passenger read
//     (role=listener) with need=1 that finds nothing asks for its first so
//     many missing pieces, outside the player's deadlines, at each such read.
//     While no reader ever came to the file they are the only urgent ones.
//   "listener_need_deadline_ms" (int, milliseconds, default 0): their
//     deadline. The status says `listener_needs`, how many reads asked.
//   "listener_lead_ms" (int, milliseconds, default 30000): how long after
//     the last such read they stay so, while no reader ever came.
//   "urgent_horizon_ms" (int, milliseconds, default 0 = off): at most so
//     many of the reader's pieces are urgent as the download brings in this
//     long, at least "urgent_floor_bytes" (int, default 2621440) of them.
// config_json key for the system log (optional; read last; app BUG-266):
//   "log_to_system" (bool, default false): on Android the engine's warnings
//     and errors also go to logcat, tag "seekserve", from the first engine
//     that asks until the process ends. Elsewhere it changes nothing. Meant
//     for debug builds: a release keeps the system log free of what the
//     user does.
__attribute__((visibility("default")))
SeekServeEngine* ss_engine_create(const char* config_json);

__attribute__((visibility("default")))
void ss_engine_destroy(SeekServeEngine* engine);

__attribute__((visibility("default")))
ss_error_t ss_add_torrent(SeekServeEngine* engine,
                          const char* uri,
                          char* out_torrent_id,
                          int32_t out_torrent_id_len);

/* Adds the torrent of `magnet` with the metadata of its .torrent at
 * `torrent_path`, which nobody then has to give: many clients refuse it for
 * a private torrent. The id, the trackers and the address kept for the next
 * start stay the magnet's. A torrent already here that still waits for its
 * metadata takes it. A file that cannot be read, or of another torrent, is
 * not used: the magnet is added alone. */
__attribute__((visibility("default")))
ss_error_t ss_add_torrent_with_file(SeekServeEngine* engine,
                                    const char* magnet,
                                    const char* torrent_path,
                                    char* out_torrent_id,
                                    int32_t out_torrent_id_len);

__attribute__((visibility("default")))
ss_error_t ss_remove_torrent(SeekServeEngine* engine,
                             const char* torrent_id,
                             bool delete_files);

__attribute__((visibility("default")))
ss_error_t ss_pause_torrent(SeekServeEngine* engine,
                            const char* torrent_id);

/* Resumes a torrent in the download queue. A torrent libtorrent put into
 * error ("torrent_error" in ss_get_status) is checked again first: the
 * check clears the error and reads the files again, and lets its peers go
 * (they come back after min_reconnect_time). */
__attribute__((visibility("default")))
ss_error_t ss_resume_torrent(SeekServeEngine* engine,
                             const char* torrent_id);

/* Resumes a torrent outside the download queue (max_concurrent_torrents),
 * as ss_add_torrent adds it: for streaming. ss_resume_torrent puts it back
 * into the queue. A torrent in error is checked again first, as there. */
__attribute__((visibility("default")))
ss_error_t ss_start_torrent(SeekServeEngine* engine,
                            const char* torrent_id);

__attribute__((visibility("default")))
ss_error_t ss_force_reannounce(SeekServeEngine* engine,
                               const char* torrent_id);

/* Checks the pieces of a torrent on disk again. libtorrent keeps the pieces
 * it had in memory: a file deleted while the torrent is in the engine stays
 * whole for it until this is called. The torrent leaves its peers while it
 * checks, then downloads what is missing. SS_ERR_NOT_FOUND for a torrent the
 * engine does not have. */
__attribute__((visibility("default")))
ss_error_t ss_recheck_torrent(SeekServeEngine* engine,
                              const char* torrent_id);

/* Takes trackers away from a torrent: trackers_json is a JSON array of
 * tracker addresses, compared without case, spaces around them or a `/` at
 * the end. They go from the torrent, from the address the engine keeps for
 * it and from its resume data, so the next start does not bring them back;
 * every other tracker stays. SS_ERR_INVALID_ARG for a list that is not an
 * array of strings (nothing changes), SS_ERR_NOT_FOUND for a torrent the
 * engine does not have. */
__attribute__((visibility("default")))
ss_error_t ss_remove_trackers(SeekServeEngine* engine,
                              const char* torrent_id,
                              const char* trackers_json);

__attribute__((visibility("default")))
ss_error_t ss_list_torrents(SeekServeEngine* engine,
                            char** out_json);

__attribute__((visibility("default")))
ss_error_t ss_list_files(SeekServeEngine* engine,
                         const char* torrent_id,
                         char** out_json);

__attribute__((visibility("default")))
ss_error_t ss_select_file(SeekServeEngine* engine,
                          const char* torrent_id,
                          int32_t file_index);

/* The two files a torrent wants from now on: reader_file is the one a player
 * reads, with the stream and the deadlines, and background_file downloads
 * behind it. -1 for none; every other file is not downloaded. With both,
 * the reader's file comes first. A player keeps its stream while only
 * background_file changes. ss_select_file(fi) is a new reader alone.
 * SS_ERR_NOT_FOUND for a torrent or a file that is not there (nothing
 * changes), SS_ERR_METADATA_PENDING before the files are known. */
__attribute__((visibility("default")))
ss_error_t ss_set_wanted_files(SeekServeEngine* engine,
                               const char* torrent_id,
                               int32_t reader_file,
                               int32_t background_file);

/* The first and the last "startup_focus_bytes" of another file of the
 * torrent come first while the reader's file plays (app BUG-231, DEC-678):
 * the next episode's, which a TV reads at once. They stay wanted until that
 * file is the reader's or the torrent goes; the status says
 * "ends_ahead_file" and "ends_ahead_left" (pieces not there yet). Nothing
 * for the reader's own file or with "startup_focus_bytes" 0.
 * SS_ERR_NOT_FOUND for a torrent or a file that is not there,
 * SS_ERR_METADATA_PENDING before the files are known. */
__attribute__((visibility("default")))
ss_error_t ss_fetch_ends_ahead(SeekServeEngine* engine,
                               const char* torrent_id,
                               int32_t file_index);

__attribute__((visibility("default")))
ss_error_t ss_get_stream_url(SeekServeEngine* engine,
                             const char* torrent_id,
                             int32_t file_index,
                             char** out_url);

/* The torrent's status as JSON. "error" means the engine does not have the
 * torrent; "torrent_error" ({"message", "file"}) is libtorrent's own error,
 * which keeps the torrent paused until it is resumed or started again;
 * "file" is the file's index, or a negative value when no file is to blame. */
__attribute__((visibility("default")))
ss_error_t ss_get_status(SeekServeEngine* engine,
                         const char* torrent_id,
                         char** out_json);

__attribute__((visibility("default")))
ss_error_t ss_set_event_callback(SeekServeEngine* engine,
                                 ss_event_callback_t callback,
                                 void* user_data);

__attribute__((visibility("default")))
ss_error_t ss_start_server(SeekServeEngine* engine,
                           uint16_t port,
                           uint16_t* out_port);

__attribute__((visibility("default")))
ss_error_t ss_stop_server(SeekServeEngine* engine);

__attribute__((visibility("default")))
ss_error_t ss_set_proxy(SeekServeEngine* engine, const char* proxy_json);

// How much the engine shares while it downloads (app DEC-996): as libtorrent
// would, to fewer peers, or to none, for a device that heats or slows down.
// Our own requests for pieces never wait. Any other value is
// SS_ERR_INVALID_ARG and changes nothing.
#define SS_UPLOAD_GEAR_NORMAL  0
#define SS_UPLOAD_GEAR_REDUCED 1
#define SS_UPLOAD_GEAR_OFF     2
__attribute__((visibility("default")))
ss_error_t ss_set_upload_gear(SeekServeEngine* engine, int gear);

/* Opens a share (app WORK-37): the file a player reads (selected with
 * ss_select_file or ss_set_wanted_files), served to one other device, a TV,
 * by a stream server of its own. It listens on bind_address only (the
 * device's address on that network: never 0.0.0.0 or ::) and serves
 * peer_address only: a connection from any other address is closed without
 * an answer. The URL has a random path and token of its own, not the
 * torrent's id (its info hash), nor the engine's token; the control server
 * stays on 127.0.0.1. The share follows its file when the file is selected
 * again, answers 404 once the file is no longer the reader's, and lasts
 * until ss_close_share or ss_stop_server.
 * out_json: {"share_id": "…", "url": "http://<bind_address>:<port>/…"},
 * freed with ss_free_string. SS_ERR_INVALID_ARG for a missing argument or an
 * address that is not one, or a wildcard; SS_ERR_NOT_FOUND for a torrent the
 * engine does not have or a file no player reads; SS_ERR_IO before
 * ss_start_server or when the address cannot be listened on. */
__attribute__((visibility("default")))
ss_error_t ss_open_share(SeekServeEngine* engine,
                         const char* torrent_id,
                         int32_t file_index,
                         const char* bind_address,
                         const char* peer_address,
                         char** out_json);

/* Opens a share of a whole file on disk that is no torrent's (app WORK-37,
 * DEC-627): a download already complete, served like ss_open_share's file,
 * to peer_address only, on bind_address only, with a random path and token.
 * It needs no torrent and no peer, so it works while the session cannot
 * reach the network. file_path must be an absolute path to a regular file
 * inside save_path, once links and ".." are resolved. out_json as for
 * ss_open_share. SS_ERR_INVALID_ARG for a missing argument, an address that
 * is not one or a wildcard, a relative path, a path outside save_path, a
 * folder; SS_ERR_NOT_FOUND for a path with nothing there; SS_ERR_IO before
 * ss_start_server. Closed with ss_close_share. */
__attribute__((visibility("default")))
ss_error_t ss_open_file_share(SeekServeEngine* engine,
                              const char* file_path,
                              const char* bind_address,
                              const char* peer_address,
                              char** out_json);

/* ss_open_share and ss_open_file_share with subtitles put into the file
 * (app WORK-37 step 7, DEC-618), for a TV that shows only the subtitles
 * inside the file: a Matroska file is served rebuilt on the fly with them
 * as its default text track, an MP4 as a Matroska file made from it with
 * them (Content-Type video/x-matroska); any other file, or one that cannot
 * be rebuilt, as it is (ss_get_share_subtitles says which). subtitles_json:
 * {"language": "ita", "name": "Italiano", "cues": [{"start_ms": 500,
 * "end_ms": 2000, "text": "…"}, …]}: the language is three ASCII letters
 * (optional, "und"), the name optional; at least one cue, each with an end
 * after its start and UTF-8 text without NUL, at most 20000 cues of 2048
 * bytes each and 4 MiB in all. Anything else is SS_ERR_INVALID_ARG, before
 * anything opens; otherwise as ss_open_share and ss_open_file_share. */
__attribute__((visibility("default")))
ss_error_t ss_open_share_with_subtitles(SeekServeEngine* engine,
                                        const char* torrent_id,
                                        int32_t file_index,
                                        const char* bind_address,
                                        const char* peer_address,
                                        const char* subtitles_json,
                                        char** out_json);

__attribute__((visibility("default")))
ss_error_t ss_open_file_share_with_subtitles(SeekServeEngine* engine,
                                             const char* file_path,
                                             const char* bind_address,
                                             const char* peer_address,
                                             const char* subtitles_json,
                                             char** out_json);

/* Where the subtitles of a share opened with them are. out_json:
 * {"state": "pending" | "ready" | "unsupported", "reason": "…"}: pending
 * while the head and the index of the file are not on the device, then
 * ready, or unsupported with the reason (the file is served without them).
 * Asked while pending, it tries the file at once without waiting, so an
 * app knows before the device asks whether an MP4 goes as Matroska. Freed with ss_free_string. SS_ERR_NOT_FOUND for a share
 * that is not open, SS_ERR_INVALID_ARG for one opened without subtitles. */
__attribute__((visibility("default")))
ss_error_t ss_get_share_subtitles(SeekServeEngine* engine, const char* share_id,
                                  char** out_json);

/* Closes a share and the connections it has; SS_ERR_NOT_FOUND for a share
 * that is not open. */
__attribute__((visibility("default")))
ss_error_t ss_close_share(SeekServeEngine* engine, const char* share_id);

__attribute__((visibility("default")))
void ss_free_string(char* str);

#ifdef __cplusplus
}
#endif

#endif /* SEEKSERVE_C_H */
