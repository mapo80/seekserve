// The trackers asked again before their time (app BUG-900): the app does it
// while it waits for a magnet's metadata, as through Tor the first announces
// often fail and libtorrent waits longer after each. Offline: the trackers
// are on loopback, behind the loopback proxy.

#include <gtest/gtest.h>

#include <chrono>
#include <filesystem>
#include <memory>
#include <string>
#include <thread>

#include "seekserve/engine.hpp"

#include "loopback_socks5.hpp"
#include "loopback_tracker.hpp"

namespace seekserve {
namespace {

namespace fs = std::filesystem;
using std::chrono::seconds;
using test::LoopbackSocks5;
using test::LoopbackTracker;

// libtorrent asks a tracker that failed once again after 17 seconds: well
// before that the request can only be the forced one.
constexpr seconds kSoon{6};
constexpr int kHalfAnHour = 30 * 60;

template <typename Pred>
bool wait_for(Pred pred, seconds timeout) {
    const auto deadline = std::chrono::steady_clock::now() + timeout;
    while (std::chrono::steady_clock::now() < deadline) {
        if (pred()) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
    return pred();
}

class Reannounce : public ::testing::Test {
protected:
    void SetUp() override {
        dir_ = fs::temp_directory_path() / ("seekserve_reannounce_" + std::to_string(
            std::chrono::steady_clock::now().time_since_epoch().count()));
        fs::create_directories(dir_ / "engine");
        ASSERT_NE(proxy_.port(), 0);
        SeekServeEngine::Config config;
        config.session.save_path = (dir_ / "engine").string();
        config.session.enable_webtorrent = false;
        config.session.proxy.enabled = true;
        config.session.proxy.hostname = "127.0.0.1";
        config.session.proxy.port = proxy_.port();
        config.cache.db_path = (dir_ / "cache.db").string();
        engine_ = std::make_unique<SeekServeEngine>(config);
    }

    void TearDown() override {
        engine_.reset();
        std::error_code ec;
        fs::remove_all(dir_, ec);
    }

    // A magnet nobody has, with these trackers.
    TorrentId wait_for_metadata(std::initializer_list<const LoopbackTracker*> trackers) {
        std::string magnet = "magnet:?xt=urn:btih:" + std::string(40, 'b');
        for (const auto* t : trackers) {
            magnet += "&tr=http%3A%2F%2F127.0.0.1%3A" + std::to_string(t->port()) + "%2Fannounce";
        }
        auto added = engine_->add_torrent(magnet);
        EXPECT_TRUE(added);
        return added ? added.value() : TorrentId{};
    }

    // Once each has had its first request and its answer has been read.
    void ask_again_after_the_first(std::initializer_list<const LoopbackTracker*> trackers,
                                   const TorrentId& id) {
        for (const auto* t : trackers) {
            ASSERT_TRUE(wait_for([&] { return t->requests() == 1; }, seconds(10)));
        }
        std::this_thread::sleep_for(seconds(1));
        ASSERT_TRUE(engine_->force_reannounce(id));
    }

    fs::path dir_;
    LoopbackSocks5 proxy_;
    std::unique_ptr<SeekServeEngine> engine_;
};

TEST_F(Reannounce, EveryTrackerNotReachedIsAskedAgainAtOnce) {
    LoopbackTracker first(LoopbackTracker::silence());
    LoopbackTracker second(LoopbackTracker::silence());
    const auto id = wait_for_metadata({&first, &second});
    ask_again_after_the_first({&first, &second}, id);
    EXPECT_TRUE(wait_for([&] { return first.requests() == 2; }, kSoon));
    EXPECT_TRUE(wait_for([&] { return second.requests() == 2; }, kSoon));
}

TEST_F(Reannounce, ATrackerWithNobodyIsAskedAgainAfterItsLeastWait) {
    LoopbackTracker tracker(LoopbackTracker::nobody(kHalfAnHour, 2));
    const auto id = wait_for_metadata({&tracker});
    ask_again_after_the_first({&tracker}, id);
    EXPECT_TRUE(wait_for([&] { return tracker.requests() == 2; }, kSoon));
}

// Three that said to wait, each its own way.
TEST_F(Reannounce, ATrackerThatAskedToWaitIsLeftAlone) {
    LoopbackTracker nobody(LoopbackTracker::nobody(kHalfAnHour, kHalfAnHour));
    LoopbackTracker refuses(LoopbackTracker::refuses_for(30));
    LoopbackTracker busy(LoopbackTracker::busy());
    const auto id = wait_for_metadata({&nobody, &refuses, &busy});
    ask_again_after_the_first({&nobody, &refuses, &busy}, id);
    EXPECT_FALSE(wait_for(
        [&] { return nobody.requests() + refuses.requests() + busy.requests() > 3; }, kSoon));
}

TEST_F(Reannounce, ATorrentThatIsNotThereIsAnError) {
    EXPECT_FALSE(engine_->force_reannounce(TorrentId(40, 'c')));
}

}  // namespace
}  // namespace seekserve
