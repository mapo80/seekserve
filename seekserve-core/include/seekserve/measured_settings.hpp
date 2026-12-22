#pragma once

#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>

#include "seekserve/config.hpp"

namespace seekserve {

// What libtorrent 2.1 changed by default, kept as it was when the app was
// measured on its phones (app #542). disk_disable_copy_on_write changed too
// and is left alone: no file system of a phone copies on write.
void keep_measured_settings(lt::settings_pack& settings, const SessionConfig& config);

// A session with these settings, its files written and read through
// mmap_disk_io as before 2.1: the default there, pread_disk_io, keeps in
// memory what it has not written yet, up to max_queued_disk_bytes, and may say
// that a piece is there before it is in the file, which ByteSource, FileSource
// and the app read as soon as they are told. Read in its code, never seen: to
// be measured before it is taken.
lt::session_params measured_session(lt::settings_pack settings);

} // namespace seekserve
