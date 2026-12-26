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

// See SeekServeConfig for the JSON keys available from Dart.
__attribute__((visibility("default")))
SeekServeEngine* ss_engine_create(const char* config_json);

__attribute__((visibility("default")))
void ss_engine_destroy(SeekServeEngine* engine);

__attribute__((visibility("default")))
ss_error_t ss_add_torrent(SeekServeEngine* engine,
                          const char* uri,
                          char* out_torrent_id,
                          int32_t out_torrent_id_len);

__attribute__((visibility("default")))
ss_error_t ss_remove_torrent(SeekServeEngine* engine,
                             const char* torrent_id,
                             bool delete_files);

__attribute__((visibility("default")))
ss_error_t ss_pause_torrent(SeekServeEngine* engine,
                            const char* torrent_id);

__attribute__((visibility("default")))
ss_error_t ss_resume_torrent(SeekServeEngine* engine,
                             const char* torrent_id);

__attribute__((visibility("default")))
ss_error_t ss_force_reannounce(SeekServeEngine* engine,
                               const char* torrent_id);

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

/* Assign the reader and background download. Pass -1 to clear a role.
 * Changing only the background file preserves the active stream. */
__attribute__((visibility("default")))
ss_error_t ss_set_wanted_files(SeekServeEngine* engine,
                               const char* torrent_id,
                               int32_t reader_file,
                               int32_t background_file);

/* Prioritize startup_focus_bytes at both ends of a different file without
 * changing the reader. A zero focus or the current reader is a no-op.
 * Check ends_ahead_file and ends_ahead_left in ss_get_status. */
__attribute__((visibility("default")))
ss_error_t ss_fetch_ends_ahead(SeekServeEngine* engine,
                               const char* torrent_id,
                               int32_t file_index);

__attribute__((visibility("default")))
ss_error_t ss_get_stream_url(SeekServeEngine* engine,
                             const char* torrent_id,
                             int32_t file_index,
                             char** out_url);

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

__attribute__((visibility("default")))
void ss_free_string(char* str);

#ifdef __cplusplus
}
#endif

#endif /* SEEKSERVE_C_H */
