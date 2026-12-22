#include "seekserve/measured_settings.hpp"

#include <libtorrent/mmap_disk_io.hpp>
#include <libtorrent/posix_disk_io.hpp>

#include <utility>

namespace seekserve {

namespace {

// Received and not yet written, for the whole session. 100 MiB in 2.1.
constexpr int kMaxQueuedDiskBytes = 1024 * 1024;
// Blocks asked of one peer and not yet come. 1500 in 2.1.
constexpr int kMaxOutRequestQueue = 500;
// Below 64 bits there is no room in the addresses to map the files.
constexpr bool kRoomToMap = sizeof(void*) == 8;

} // namespace

void keep_measured_settings(lt::settings_pack& settings, const SessionConfig& config) {
    settings.set_int(lt::settings_pack::max_queued_disk_bytes, kMaxQueuedDiskBytes);
    settings.set_int(lt::settings_pack::max_out_request_queue, kMaxOutRequestQueue);
    // Mapped to be read, written with pwrite: on a full disk that fails with
    // an error, a mapped write with a signal.
    settings.set_int(lt::settings_pack::disk_write_mode, lt::settings_pack::auto_mmap_write);
    settings.set_int(lt::settings_pack::tracker_completion_timeout,
                     static_cast<int>(config.tracker_answer_timeout.count()));
}

lt::session_params measured_session(lt::settings_pack settings) {
    lt::session_params params{std::move(settings)};
    params.disk_io_constructor =
        kRoomToMap ? lt::mmap_disk_io_constructor : lt::posix_disk_io_constructor;
    return params;
}

} // namespace seekserve
