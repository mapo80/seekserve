// Libtorrent patch 0013. A handle command queued before removal may run
// afterwards. It must not arm a new tracker timer on the removed torrent.
#include <gtest/gtest.h>

#include <boost/asio/post.hpp>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_status.hpp>

#include <filesystem>
#include <future>
#include <utility>

namespace {

TEST(LibtorrentRemoval, AQueuedResumeOnlyArmsTheTimerOfALiveTorrent) {
    lt::settings_pack settings;
    settings.set_str(lt::settings_pack::listen_interfaces, "");
    for (int off : {int(lt::settings_pack::enable_dht), int(lt::settings_pack::enable_lsd),
                    int(lt::settings_pack::enable_upnp), int(lt::settings_pack::enable_natpmp)}) {
        settings.set_bool(off, false);
    }
    lt::session session{lt::session_params{settings}};
    for (bool remove : {false, true}) {
        lt::add_torrent_params params;
        params.save_path = std::filesystem::temp_directory_path().string();
        params.info_hashes.v1[0] = remove ? 1 : 2;
        params.flags &= ~lt::torrent_flags::auto_managed;
        params.flags |= lt::torrent_flags::paused;
        auto handle = session.add_torrent(std::move(params));
        ASSERT_TRUE(handle.in_session());

        // Recreate the ordering on the network thread. A queued command
        // holds a reference until it completes, even after remove_torrent.
        std::packaged_task<std::pair<bool, bool>()> inspect([&, handle] {
            auto keep_alive = handle.native_handle();
            if (remove) session.remove_torrent(handle);
            handle.resume();
            // With no trackers this schedules a local retry, without I/O.
            handle.force_reannounce();
            const auto next = handle.status().next_announce;
            handle.pause();  // Cancel the timer even on a regression.
            return std::pair{handle.in_session(), next.count() > 0};
        });
        auto result = inspect.get_future();
        boost::asio::post(session.get_context(), std::move(inspect));
        const auto [live, timer] = result.get();
        EXPECT_EQ(live, !remove);
        EXPECT_EQ(timer, live);
    }
}

}  // namespace
