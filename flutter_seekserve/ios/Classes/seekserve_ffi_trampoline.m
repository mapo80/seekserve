// Dart looks symbols up at runtime. The Objective-C class makes -ObjC load
// this object from the static archive. Keep a reference to every binding
// so that -dead_strip preserves the C functions in the final image.
// Verify with python3 test/native/ios_symbols.py on a Mac with Xcode.

#import <Foundation/Foundation.h>
#include "../../native_header/seekserve_c.h"

__attribute__((used, visibility("default")))
void* _seekserve_force_link_symbols[] = {
    (void*)&ss_engine_create,
    (void*)&ss_engine_destroy,
    (void*)&ss_add_torrent,
    (void*)&ss_remove_torrent,
    (void*)&ss_pause_torrent,
    (void*)&ss_resume_torrent,
    (void*)&ss_force_reannounce,
    (void*)&ss_list_torrents,
    (void*)&ss_list_files,
    (void*)&ss_select_file,
    (void*)&ss_set_wanted_files,
    (void*)&ss_fetch_ends_ahead,
    (void*)&ss_get_stream_url,
    (void*)&ss_get_status,
    (void*)&ss_set_event_callback,
    (void*)&ss_start_server,
    (void*)&ss_stop_server,
    (void*)&ss_set_proxy,
    (void*)&ss_free_string,
};

@interface SeekServeFFIForceLink : NSObject
@end

@implementation SeekServeFFIForceLink
@end
