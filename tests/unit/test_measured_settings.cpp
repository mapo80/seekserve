// The settings a newer libtorrent changed under us (app #542), as they were
// when the app was measured on its phones: a session has them whatever the
// library's defaults are.

#include <gtest/gtest.h>

#include <libtorrent/mmap_disk_io.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>

#include <chrono>
#include <filesystem>
#include <memory>

#include "seekserve/config.hpp"
#include "seekserve/measured_settings.hpp"
#include "seekserve/session_manager.hpp"

namespace seekserve {
namespace {

namespace fs = std::filesystem;

class MeasuredSettings : public ::testing::Test {
protected:
    void SetUp() override {
        config_.save_path = fs::temp_directory_path().string();
        config_.enable_webtorrent = false;
        // Nothing leaves this machine: a proxy on a closed port, no DHT.
        config_.proxy.enabled = true;
        config_.proxy.port = 1;
    }

    lt::settings_pack in_use() {
        TorrentSessionManager manager(config_);
        return manager.session().get_settings();
    }

    SessionConfig config_;
};

TEST_F(MeasuredSettings, WhatWaitsForTheDiskAndWhatIsAskedOfAPeerStayWithinAPhone) {
    const auto settings = in_use();
    EXPECT_EQ(settings.get_int(lt::settings_pack::max_queued_disk_bytes), 1024 * 1024);
    EXPECT_EQ(settings.get_int(lt::settings_pack::max_out_request_queue), 500);
}

// With mapped writes a disk that fills up is a signal, not an error.
TEST_F(MeasuredSettings, TheFilesAreNotWrittenThroughMappedMemory) {
    EXPECT_EQ(in_use().get_int(lt::settings_pack::disk_write_mode),
              lt::settings_pack::auto_mmap_write);
}

TEST(MeasuredDiskIo, TheFilesAreReadAndWrittenAsBeforeLibtorrent21) {
#ifndef __cpp_rtti
    // std::function tells what it holds only with RTTI, which SEEKSERVE_SLIM
    // builds without.
    GTEST_SKIP() << "built without RTTI";
#else
    using Constructor = std::unique_ptr<lt::disk_interface> (*)(
        lt::io_context&, const lt::settings_interface&, lt::counters&);
    const auto params = measured_session({});
    const auto* chosen = params.disk_io_constructor.target<Constructor>();
    ASSERT_NE(chosen, nullptr);
    EXPECT_EQ(*chosen, &lt::mmap_disk_io_constructor);
#endif
}

// Through Tor many trackers take more than the 10 seconds of libtorrent 2.1.
TEST_F(MeasuredSettings, ATrackerHasHalfAMinuteToAnswer) {
    EXPECT_EQ(in_use().get_int(lt::settings_pack::tracker_completion_timeout), 30);
}

TEST_F(MeasuredSettings, TheTimeATrackerHasIsTheConfigurations) {
    config_.tracker_answer_timeout = std::chrono::seconds(45);
    EXPECT_EQ(in_use().get_int(lt::settings_pack::tracker_completion_timeout), 45);
}

// WebRTC does not go through the proxy.
TEST_F(MeasuredSettings, WebTorrentIsThereOnlyIfAskedFor) {
    EXPECT_EQ(static_cast<bool>(TORRENT_USE_RTC), static_cast<bool>(SEEKSERVE_WEBTORRENT));
}

} // namespace
} // namespace seekserve
