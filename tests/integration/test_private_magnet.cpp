// A magnet whose torrent turns out to be private (BEP 27) once its metadata
// arrives (app WORK-53): the trackers the client added, named in the magnet
// by `x.added`, and the peer exchange go. Offline: a second session on
// 127.0.0.1 gives the metadata, every tracker is a closed port on loopback.

#include <gtest/gtest.h>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/hex.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <nlohmann/json.hpp>

#include "seekserve/engine.hpp"
#include "seekserve/offline_cache.hpp"

#include "loopback_socks5.hpp"

namespace seekserve {
namespace {

namespace fs = std::filesystem;
using json = nlohmann::json;
using Trackers = std::vector<std::string>;

constexpr int kFileSize = 64 * 1024;

const std::string kSource = "http://127.0.0.1:2/source";
const std::string kAdded = "http://127.0.0.1:3/announce";
const std::string kSourceTr = "&tr=http%3A%2F%2F127.0.0.1%3A2%2Fsource";
const std::string kAddedTr = "&tr=http%3A%2F%2F127.0.0.1%3A3%2Fannounce";
const std::string kMark = "&x.added=http%3A%2F%2F127.0.0.1%3A3%2Fannounce";

template <typename Pred>
bool wait_for(Pred pred, std::chrono::seconds timeout = std::chrono::seconds(20)) {
    auto deadline = std::chrono::steady_clock::now() + timeout;
    while (std::chrono::steady_clock::now() < deadline) {
        if (pred()) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
    return pred();
}

class PrivateMagnet : public ::testing::Test {
protected:
    void SetUp() override {
        dir_ = fs::temp_directory_path() / ("seekserve_private_" + std::to_string(
            std::chrono::steady_clock::now().time_since_epoch().count()));
        fs::create_directories(dir_ / "seed");
        fs::create_directories(dir_ / "engine");
        std::vector<char> data(kFileSize);
        for (std::size_t i = 0; i < data.size(); ++i) data[i] = static_cast<char>(i * 31 + 7);
        std::ofstream((dir_ / "seed" / "video.mkv").string(), std::ios::binary)
            .write(data.data(), static_cast<std::streamsize>(data.size()));

        ASSERT_NE(proxy_.port(), 0);
        config_.session.save_path = (dir_ / "engine").string();
        config_.session.enable_webtorrent = false;
        config_.session.proxy.enabled = true;
        config_.session.proxy.hostname = "127.0.0.1";
        config_.session.proxy.port = proxy_.port();
        config_.session.resume_data = true;
        config_.cache.db_path = (dir_ / "cache.db").string();
    }

    void TearDown() override {
        seeder_.reset();
        std::error_code ec;
        fs::remove_all(dir_, ec);
    }

    // Seeds the file on 127.0.0.1, its torrent private or not; returns the
    // magnet with the seeder as its one peer and no tracker.
    std::string seed(bool is_private) {
        lt::create_torrent ct(lt::list_files((dir_ / "seed" / "video.mkv").string()), 16 * 1024);
        ct.set_priv(is_private);
        lt::set_piece_hashes(ct, (dir_ / "seed").string());
        auto ti = lt::load_torrent_buffer(ct.generate_buf()).ti;

        lt::settings_pack sp;
        sp.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
        sp.set_bool(lt::settings_pack::enable_dht, false);
        sp.set_bool(lt::settings_pack::enable_lsd, false);
        sp.set_bool(lt::settings_pack::enable_upnp, false);
        sp.set_bool(lt::settings_pack::enable_natpmp, false);
        seeder_ = std::make_unique<lt::session>(lt::session_params{sp});
        // From its hashes, the metadata given after: libtorrent, as
        // Transmission, never gives a private torrent's metadata when it was
        // added from its file (create_ut_metadata_plugin), only when it came
        // from a magnet itself.
        lt::add_torrent_params atp;
        atp.info_hashes = ti->info_hashes();
        atp.save_path = (dir_ / "seed").string();
        atp.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
        auto handle = seeder_->add_torrent(std::move(atp));
        handle.set_metadata(ti->info_section());
        wait_for([&] { return handle.status().state == lt::torrent_status::seeding; });

        auto const& v1 = ti->info_hashes().v1;
        return "magnet:?xt=urn:btih:" +
               lt::aux::to_hex({v1.data(), static_cast<std::ptrdiff_t>(v1.size())}) +
               "&x.pe=127.0.0.1:" + std::to_string(seeder_->listen_port());
    }

    // What the engine keeps of the torrent; `ti` empty until the metadata is
    // in what it keeps.
    lt::add_torrent_params kept(const std::string& id) {
        auto data = OfflineCacheManager(config_.cache).load_resume_data(id);
        lt::error_code ec;
        return data.empty() ? lt::add_torrent_params{} : lt::read_resume_data(data, ec);
    }

    bool metadata_kept(const std::string& id) {
        return wait_for([&] { return kept(id).ti != nullptr; });
    }

    static bool pex_off(const lt::add_torrent_params& params) {
        return bool(params.flags & lt::torrent_flags::disable_pex);
    }

    std::string uri_of(const std::string& id) {
        for (const auto& [saved, uri] : OfflineCacheManager(config_.cache).list_torrent_uris()) {
            if (saved == id) return uri;
        }
        return "";
    }

    fs::path dir_;
    test::LoopbackSocks5 proxy_;
    SeekServeEngine::Config config_;
    std::unique_ptr<lt::session> seeder_;
};

// The URI stays as the client gave it: the resume data come later, and a
// process that dies before them must find both the trackers, without which
// the metadata may never come, and the marks, which take them away again.
TEST_F(PrivateMagnet, LosesTheAddedTrackersAndThePeerExchange) {
    const auto magnet = seed(true) + kSourceTr + kAddedTr + kMark;
    SeekServeEngine engine(config_);
    auto added = engine.add_torrent(magnet);
    ASSERT_TRUE(added);

    ASSERT_TRUE(metadata_kept(added.value()));

    EXPECT_EQ(kept(added.value()).trackers, Trackers{kSource});
    EXPECT_TRUE(pex_off(kept(added.value())));
    EXPECT_EQ(uri_of(added.value()), magnet);
    EXPECT_TRUE(engine.list_files(added.value()));
}

TEST_F(PrivateMagnet, ATorrentThatIsNotPrivateKeepsEverything) {
    SeekServeEngine engine(config_);
    auto added = engine.add_torrent(seed(false) + kSourceTr + kAddedTr + kMark);
    ASSERT_TRUE(added);

    ASSERT_TRUE(metadata_kept(added.value()));

    EXPECT_EQ(kept(added.value()).trackers, (Trackers{kSource, kAdded}));
    EXPECT_FALSE(pex_off(kept(added.value())));
}

// The client did not ask for it: a private torrent published again on a
// public source would lose its only way to find anyone.
TEST_F(PrivateMagnet, WithoutAMarkItKeepsEverything) {
    SeekServeEngine engine(config_);
    auto added = engine.add_torrent(seed(true) + kSourceTr + kAddedTr);
    ASSERT_TRUE(added);

    ASSERT_TRUE(metadata_kept(added.value()));

    EXPECT_EQ(kept(added.value()).trackers, (Trackers{kSource, kAdded}));
    EXPECT_FALSE(pex_off(kept(added.value())));
}

// A private source's torrent, to which the client added nothing.
TEST_F(PrivateMagnet, AnEmptyMarkTakesOnlyThePeerExchange) {
    SeekServeEngine engine(config_);
    auto added = engine.add_torrent(seed(true) + kSourceTr + kAddedTr + "&x.added=");
    ASSERT_TRUE(added);

    ASSERT_TRUE(metadata_kept(added.value()));

    EXPECT_EQ(kept(added.value()).trackers, (Trackers{kSource, kAdded}));
    EXPECT_TRUE(pex_off(kept(added.value())));
}

// The process died after the metadata and before the trackers went: what it
// kept still has them, and the next start takes them away.
TEST_F(PrivateMagnet, ARestartTakesAwayWhatWasLeft) {
    const auto magnet = seed(true) + kSourceTr + kAddedTr;
    std::string id;
    {
        SeekServeEngine engine(config_);
        auto added = engine.add_torrent(magnet);
        ASSERT_TRUE(added);
        id = added.value();
        ASSERT_TRUE(metadata_kept(id));
    }
    ASSERT_EQ(kept(id).trackers, (Trackers{kSource, kAdded}));
    OfflineCacheManager(config_.cache).update_torrent_uri(id, magnet + kMark);

    SeekServeEngine engine(config_);

    EXPECT_TRUE(wait_for([&] { return kept(id).trackers == Trackers{kSource}; }));
    EXPECT_TRUE(pex_off(kept(id)));
}

// Added again by who does not know its source, before the metadata: the
// marks are still there when the metadata comes.
TEST_F(PrivateMagnet, AddedAgainWithoutMarksItKeepsThem) {
    const std::string magnet =
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567" + kSourceTr + kAddedTr;
    SeekServeEngine engine(config_);
    ASSERT_TRUE(engine.add_torrent(magnet + kMark));

    auto again = engine.add_torrent(magnet);

    ASSERT_TRUE(again);
    EXPECT_EQ(uri_of(again.value()), magnet + kMark);
}

// Marked only when added again, its metadata already in: no alert will come.
TEST_F(PrivateMagnet, AddedAgainWithMarksItLosesTheTrackersAtOnce) {
    const auto magnet = seed(true) + kSourceTr + kAddedTr;
    SeekServeEngine engine(config_);
    auto added = engine.add_torrent(magnet);
    ASSERT_TRUE(added);
    const auto id = added.value();
    ASSERT_TRUE(metadata_kept(id));
    ASSERT_EQ(kept(id).trackers, (Trackers{kSource, kAdded}));

    ASSERT_TRUE(engine.add_torrent(magnet + kMark));

    EXPECT_TRUE(wait_for([&] { return kept(id).trackers == Trackers{kSource}; }));
    EXPECT_TRUE(pex_off(kept(id)));
}

}  // namespace
}  // namespace seekserve
