// A film downloading with nobody watching, read by a passenger that asks for
// its bytes (app BUG-895): on the app's phone, with slow peers, the film's
// first piece came after 16 minutes and 51 MB of other pieces, as 25 of them
// were urgent at once and the bandwidth went to all. Offline: one seeder on
// 127.0.0.1 behind a slow proxy.

#include <gtest/gtest.h>

#include <chrono>
#include <cstdint>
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
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <nlohmann/json.hpp>

#include "seekserve/engine.hpp"

#include "http_range_client.hpp"
#include "loopback_socks5.hpp"

namespace seekserve {
namespace {

namespace fs = std::filesystem;
using json = nlohmann::json;
using test::http_status;

constexpr int kPieceSize = 256 * 1024;
constexpr int kPieces = 48;

class PassengerLeads : public ::testing::Test {
protected:
    void SetUp() override {
        dir_ = fs::temp_directory_path() / ("seekserve_leads_" + std::to_string(
            std::chrono::steady_clock::now().time_since_epoch().count()));
        fs::create_directories(dir_ / "seed");
        fs::create_directories(dir_ / "engine");
        std::string data(static_cast<std::size_t>(kPieces) * kPieceSize, '\0');
        std::uint32_t x = 7;
        for (auto& c : data) c = static_cast<char>((x = x * 1664525u + 1013904223u) >> 24);
        std::ofstream((dir_ / "seed" / "film.mkv").string(), std::ios::binary)
            .write(data.data(), static_cast<std::streamsize>(data.size()));

        lt::create_torrent ct(lt::list_files((dir_ / "seed" / "film.mkv").string()), kPieceSize,
                              lt::create_torrent::v1_only);
        lt::set_piece_hashes(ct, (dir_ / "seed").string());
        const auto bytes = ct.generate_buf();
        std::ofstream(torrent_file(), std::ios::binary)
            .write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
        start_seeder(lt::load_torrent_buffer(bytes).ti);

        config_.session.save_path = (dir_ / "engine").string();
        config_.session.enable_webtorrent = false;
        config_.session.proxy.enabled = true;
        config_.session.proxy.hostname = "127.0.0.1";
        config_.session.proxy.port = proxy_.port();
        config_.cache.db_path = (dir_ / "cache.db").string();
        config_.auth_token = "tok";
        config_.scheduler.listener_need_pieces = 2;
        config_.scheduler.listener_need_deadline = std::chrono::milliseconds(300);
        // A reader is helped as the app asks: alone it would wait for minutes here.
        config_.scheduler.startup_focus_bytes = 8 * 1024 * 1024;
        config_.scheduler.wait_focus_after = std::chrono::seconds(5);
    }

    void TearDown() override {
        seeder_.reset();
        std::error_code ec;
        fs::remove_all(dir_, ec);
    }

    std::string torrent_file() const { return (dir_ / "film.torrent").string(); }

    void start_seeder(const std::shared_ptr<const lt::torrent_info>& ti) {
        lt::settings_pack sp;
        sp.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
        sp.set_bool(lt::settings_pack::enable_dht, false);
        sp.set_bool(lt::settings_pack::enable_lsd, false);
        sp.set_bool(lt::settings_pack::enable_upnp, false);
        sp.set_bool(lt::settings_pack::enable_natpmp, false);
        seeder_ = std::make_unique<lt::session>(lt::session_params{sp});
        lt::add_torrent_params atp;
        atp.ti = std::make_shared<lt::torrent_info>(*ti);
        atp.save_path = (dir_ / "seed").string();
        atp.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
        auto handle = seeder_->add_torrent(std::move(atp));
        for (int i = 0; i < 400 && handle.status().state != lt::torrent_status::seeding; ++i) {
            std::this_thread::sleep_for(std::chrono::milliseconds(20));
        }
        const auto v1 = ti->info_hashes().v1;
        magnet_ = "magnet:?xt=urn:btih:" +
                  lt::aux::to_hex({v1.data(), static_cast<std::ptrdiff_t>(v1.size())}) +
                  "&x.pe=127.0.0.1:" + std::to_string(seeder_->listen_port());
    }

    // The film downloads, a piece about every five seconds; nobody reads it yet.
    void download_slowly(SeekServeEngine& engine, std::string& id, std::string& url) {
        proxy_.limit_download(kPieceSize / 5);
        ASSERT_TRUE(engine.start_server());
        const auto added = engine.add_torrent(magnet_, "", torrent_file());
        ASSERT_TRUE(added);
        id = added.value();
        for (int i = 0; i < 100 && !engine.select_file(id, 0); ++i) {
            std::this_thread::sleep_for(std::chrono::milliseconds(50));
        }
        const auto stream = engine.get_stream_url(id, 0);
        ASSERT_TRUE(stream);
        url = stream.value();
    }

    static std::string piece_range(int piece) {
        const auto from = static_cast<std::int64_t>(piece) * kPieceSize;
        return "bytes=" + std::to_string(from) + "-" + std::to_string(from + kPieceSize - 1);
    }

    fs::path dir_;
    test::LoopbackSocks5 proxy_;
    SeekServeEngine::Config config_;
    std::unique_ptr<lt::session> seeder_;
    std::string magnet_;
};

TEST_F(PassengerLeads, WithSlowPeersItsPiecesComeInOrder) {
    ASSERT_NE(proxy_.port(), 0);
    SeekServeEngine engine(config_);
    std::string id, url;
    ASSERT_NO_FATAL_FAILURE(download_slowly(engine, id, url));
    const auto passenger = url + "&role=listener&need=1";
    // The window of a player that never came is urgent already, as on the
    // phone, where the passenger comes a moment after the download starts.
    const auto status_now = [&] { return json::parse(engine.get_status_json(id)); };
    for (int i = 0; i < 100 && status_now().value("active_deadlines", 0) <= 2; ++i) {
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
    ASSERT_GT(status_now().value("active_deadlines", 0), 2);

    constexpr int kRead = 5;
    int next = 0;
    const auto until = std::chrono::steady_clock::now() + std::chrono::seconds(75);
    while (next < kRead && std::chrono::steady_clock::now() < until) {
        if (http_status(passenger, piece_range(next)) == 206) ++next;
        else std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
    const auto status = status_now();
    ASSERT_EQ(next, kRead) << status.dump();
    // The rest goes on downloading meanwhile, but does not come first.
    EXPECT_LE(status.value("total_download", std::int64_t{0}), 2 * kRead * kPieceSize)
        << status.dump();
}

// The film is opened while it downloads: the player does not wait for the
// passenger's place to be served first. That the passenger's pieces lose their
// deadlines is in the scheduler's unit tests: here it costs about a piece.
TEST_F(PassengerLeads, AReaderThatComesGoesFirst) {
    ASSERT_NE(proxy_.port(), 0);
    SeekServeEngine engine(config_);
    std::string id, url;
    ASSERT_NO_FATAL_FAILURE(download_slowly(engine, id, url));
    const auto passenger = url + "&role=listener&need=1";
    const auto status_now = [&] { return json::parse(engine.get_status_json(id)); };
    const auto until = std::chrono::steady_clock::now() + std::chrono::seconds(40);
    while (http_status(passenger, piece_range(0)) != 206 &&
           std::chrono::steady_clock::now() < until) {
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
    http_status(passenger, piece_range(1));  // it leads: the next is urgent

    constexpr int kPlace = 20;
    const auto before = status_now().value("total_download", std::int64_t{0});
    EXPECT_EQ(http_status(url, piece_range(kPlace)), 206);
    const auto after = status_now();
    EXPECT_EQ(after.value("playhead_piece", -1), kPlace) << after.dump();
    EXPECT_LE(after.value("total_download", std::int64_t{0}) - before, 6 * kPieceSize)
        << after.dump();
}

}  // namespace
}  // namespace seekserve
