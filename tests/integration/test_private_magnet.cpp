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

    // Writes the .torrent of the file, private or not (hybrid, as libtorrent
    // makes them); returns its magnet, v1 hash only, no peer and no tracker.
    std::string make_torrent(bool is_private) {
        lt::create_torrent ct(lt::list_files((dir_ / "seed" / "video.mkv").string()), 16 * 1024);
        ct.set_priv(is_private);
        // Never the engine's: only the magnet says the trackers.
        ct.add_tracker("http://127.0.0.1:4/file");
        lt::set_piece_hashes(ct, (dir_ / "seed").string());
        const auto bytes = ct.generate_buf();
        std::ofstream(file(), std::ios::binary)
            .write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
        ti_ = lt::load_torrent_buffer(bytes).ti;
        auto const& v1 = ti_->info_hashes().v1;
        return "magnet:?xt=urn:btih:" +
               lt::aux::to_hex({v1.data(), static_cast<std::ptrdiff_t>(v1.size())});
    }

    std::string file() const { return (dir_ / "video.torrent").string(); }

    // Seeds the file on 127.0.0.1, its torrent private or not; returns the
    // magnet with the seeder as its one peer and no tracker. Without
    // `gives_metadata` the seeder starts from the .torrent.
    std::string seed(bool is_private, bool gives_metadata = true) {
        const auto magnet = make_torrent(is_private);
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
        if (gives_metadata) atp.info_hashes = ti_->info_hashes();
        else atp.ti = std::make_shared<lt::torrent_info>(*ti_);
        atp.save_path = (dir_ / "seed").string();
        atp.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
        auto handle = seeder_->add_torrent(std::move(atp));
        if (gives_metadata) handle.set_metadata(ti_->info_section());
        wait_for([&] { return handle.status().state == lt::torrent_status::seeding; });

        return magnet + "&x.pe=127.0.0.1:" + std::to_string(seeder_->listen_port());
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
    std::shared_ptr<lt::torrent_info const> ti_;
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

// With its .torrent beside the magnet (app BUG-887): no one has to give the
// metadata, which many clients refuse for a private torrent. The magnet stays
// the torrent's name, way back and trackers.
TEST_F(PrivateMagnet, WithItsFileItNeedsNobodyForTheMetadata) {
    const auto magnet = make_torrent(true) + kSourceTr + kAddedTr + kMark;
    SeekServeEngine engine(config_);

    auto added = engine.add_torrent(magnet, "", file());

    ASSERT_TRUE(added);
    EXPECT_EQ(added.value(), magnet.substr(20, 40));  // the magnet's hash, not the file's v2
    ASSERT_TRUE(wait_for([&] { return bool(engine.list_files(added.value())); }));
    ASSERT_TRUE(metadata_kept(added.value()));
    // With its metadata there at once, the alert thread may save it before
    // the magnet's marks are, and so with every tracker: the engine takes them
    // away and saves it again right after.
    EXPECT_TRUE(wait_for([&] { return kept(added.value()).trackers == Trackers{kSource}; }));
    EXPECT_TRUE(pex_off(kept(added.value())));
    EXPECT_EQ(uri_of(added.value()), magnet);
}

// Added before without the file, by its magnet alone, and waiting since.
TEST_F(PrivateMagnet, ATorrentThatWaitsForItsMetadataTakesItFromTheFile) {
    const auto magnet = make_torrent(true) + kSourceTr + kAddedTr;
    SeekServeEngine engine(config_);
    auto waiting = engine.add_torrent(magnet);
    ASSERT_TRUE(waiting);
    ASSERT_FALSE(engine.list_files(waiting.value()));
    ASSERT_TRUE(engine.pause_torrent(waiting.value()));  // as the app leaves it

    auto added = engine.add_torrent(magnet + kMark, "", file());

    ASSERT_TRUE(added);
    EXPECT_EQ(added.value(), waiting.value());
    ASSERT_TRUE(metadata_kept(added.value()));
    EXPECT_TRUE(wait_for([&] { return kept(added.value()).trackers == Trackers{kSource}; }));
    EXPECT_TRUE(engine.list_files(added.value()));
}

TEST_F(PrivateMagnet, AFileOfAnotherTorrentOrNoFileLeavesTheMagnetAlone) {
    make_torrent(true);
    const std::string other =
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567" + kSourceTr;
    SeekServeEngine engine(config_);

    auto mismatch = engine.add_torrent(other, "", file());
    ASSERT_TRUE(mismatch);
    auto missing = engine.add_torrent(
        "magnet:?xt=urn:btih:1123456789abcdef0123456789abcdef01234567", "", file() + ".gone");
    ASSERT_TRUE(missing);

    EXPECT_FALSE(engine.list_files(mismatch.value()));
    EXPECT_FALSE(engine.list_files(missing.value()));
    EXPECT_EQ(mismatch.value(), other.substr(20, 40));
}

// Two files under one name: libtorrent gives the second another one, which
// the .torrent's reader says beside the metadata.
TEST_F(PrivateMagnet, TheFileAlsoSaysTheNamesOfItsDoubles) {
    std::vector<lt::create_file_entry> files;
    files.emplace_back("pack/a.mkv", 16 * 1024);
    files.emplace_back("pack/a.mkv", 16 * 1024);
    lt::create_torrent ct(std::move(files), 16 * 1024, lt::create_torrent::v1_only);
    for (int i = 0; i < ct.num_pieces(); ++i) {
        ct.set_hash(lt::piece_index_t(i), lt::sha1_hash("01234567890123456789"));
    }
    const auto bytes = ct.generate_buf();
    std::ofstream(file(), std::ios::binary)
        .write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    const auto v1 = lt::load_torrent_buffer(bytes).ti->info_hashes().v1;
    SeekServeEngine engine(config_);

    auto added = engine.add_torrent(
        "magnet:?xt=urn:btih:" + lt::aux::to_hex({v1.data(), lt::sha1_hash::size()}), "", file());

    ASSERT_TRUE(added);
    ASSERT_TRUE(metadata_kept(added.value()));
    EXPECT_EQ(kept(added.value()).renamed_files.size(), 1u);
}

// The whole way, with a seeder that would refuse the metadata.
TEST_F(PrivateMagnet, WithItsFileItDownloadsAndComesBackTheSame) {
    const auto magnet = seed(true, false) + kSourceTr;
    std::string id;
    {
        SeekServeEngine engine(config_);
        auto added = engine.add_torrent(magnet, "", file());
        ASSERT_TRUE(added);
        id = added.value();
        ASSERT_TRUE(wait_for([&] { return bool(engine.list_files(id)); }));
        ASSERT_TRUE(engine.select_file(id, 0));
        ASSERT_TRUE(wait_for([&] {
            return json::parse(engine.get_status_json(id)).value("progress", 0.0) >= 1.0;
        })) << engine.get_status_json(id);
    }
    fs::remove(file());

    SeekServeEngine engine(config_);

    EXPECT_EQ(engine.list_torrents(), std::vector<std::string>{id});
    EXPECT_TRUE(wait_for([&] { return bool(engine.list_files(id)); }));
}

}  // namespace
}  // namespace seekserve
