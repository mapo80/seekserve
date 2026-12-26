// The last blocks of the piece a reader waits for, asked of a peer that all
// but stopped (app BUG-898): on the app's phone seven of them stayed with it
// for eight seconds, two better peers there, and asking the piece first did
// not move them. Offline: two seeders on this machine behind a proxy that
// slows each down.

#include <gtest/gtest.h>

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <functional>
#include <future>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/address.hpp>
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
using Clock = std::chrono::steady_clock;
using std::chrono::milliseconds;
using std::chrono::seconds;

constexpr int kPieceSize = 256 * 1024;
constexpr int kPieces = 48;
constexpr int kGood = 200 * 1024;
constexpr int kBefore = 100 * 1024;
// A block every second and a half: libtorrent gives up a peer that sends
// nothing for longer than it used to, and its blocks are free again.
constexpr int kAllButStopped = 10 * 1024;

class StuckBlocks : public ::testing::Test {
protected:
    void SetUp() override {
        dir_ = fs::temp_directory_path() /
               ("seekserve_stuck_" + std::to_string(Clock::now().time_since_epoch().count()));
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
        ti_ = lt::load_torrent_buffer(bytes).ti;
        good_ = start_seeder();
        stopping_ = start_seeder();
    }

    void TearDown() override {
        seeders_.clear();
        std::error_code ec;
        fs::remove_all(dir_, ec);
    }

    std::string torrent_file() const { return (dir_ / "film.torrent").string(); }

    static lt::settings_pack quiet_settings() {
        lt::settings_pack sp;
        sp.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
        sp.set_bool(lt::settings_pack::enable_dht, false);
        sp.set_bool(lt::settings_pack::enable_lsd, false);
        sp.set_bool(lt::settings_pack::enable_upnp, false);
        sp.set_bool(lt::settings_pack::enable_natpmp, false);
        return sp;
    }

    lt::add_torrent_params film_in(const char* folder) const {
        lt::add_torrent_params atp;
        atp.ti = std::make_shared<lt::torrent_info>(*ti_);
        atp.save_path = (dir_ / folder).string();
        atp.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
        return atp;
    }

    // The port it listens on.
    int start_seeder() {
        seeders_.push_back(std::make_unique<lt::session>(lt::session_params{quiet_settings()}));
        const auto handle = seeders_.back()->add_torrent(film_in("seed"));
        until(seconds(8), [&] { return handle.status().state == lt::torrent_status::seeding; });
        return seeders_.back()->listen_port();
    }

    static bool until(milliseconds limit, const std::function<bool()>& done) {
        const auto end = Clock::now() + limit;
        while (!done()) {
            if (Clock::now() > end) return false;
            std::this_thread::sleep_for(milliseconds(20));
        }
        return true;
    }

    fs::path dir_;
    test::LoopbackSocks5 proxy_;
    std::vector<std::unique_ptr<lt::session>> seeders_;
    std::shared_ptr<const lt::torrent_info> ti_;
    int good_ = 0;
    int stopping_ = 0;
};

// libtorrent alone, with the patch's flag and without it.
class StuckBlocksOfOnePiece : public StuckBlocks {
protected:
    static constexpr lt::piece_index_t kPiece{20};
    // Its share of the piece would take longer than a whole test.
    static constexpr int kSlowest = 3 * 1024;
    // Slower than the good one: asked third, if anyone is.
    static constexpr int kFair = 100 * 1024;

    void SetUp() override {
        StuckBlocks::SetUp();
        proxy_.limit_download(kSlowest);
        const int fair = start_seeder();
        auto sp = quiet_settings();
        sp.set_int(lt::settings_pack::proxy_type, lt::settings_pack::socks5);
        sp.set_str(lt::settings_pack::proxy_hostname, "127.0.0.1");
        sp.set_int(lt::settings_pack::proxy_port, proxy_.port());
        session_ = std::make_unique<lt::session>(lt::session_params{sp});
        auto atp = film_in("engine");
        handle_ = session_->add_torrent(std::move(atp));
        // Make the premise observable. If all peers race the first
        // request, a fast one can now finish the whole piece in SetUp.
        handle_.set_piece_deadline(kPiece, 0);
        handle_.connect_peer({lt::make_address("127.0.0.3"), static_cast<std::uint16_t>(stopping_)});
        ASSERT_TRUE(until(seconds(10), [&] { return most_peers_a_block() == 1; }));
        handle_.connect_peer({lt::make_address("127.0.0.2"), static_cast<std::uint16_t>(good_)});
        handle_.connect_peer({lt::make_address("127.0.0.4"), static_cast<std::uint16_t>(fair)});
        ASSERT_TRUE(until(seconds(10), [&] {
            std::vector<lt::peer_info> peers;
            handle_.get_peer_info(peers);
            int ready = 0;
            for (const auto& p : peers) ready += bool(p.flags & lt::peer_info::seed);
            return ready == 3;
        }));
        proxy_.limit_download_from(good_, kGood);
        proxy_.limit_download_from(fair, kFair);
        // Two peers bring their share, the third keeps the rest.
        ASSERT_FALSE(there_within(seconds(5)));
        ASSERT_GT(blocks_there(), 0);
    }

    bool there_within(milliseconds limit) {
        return until(limit, [&] { return handle_.have_piece(kPiece); });
    }

    int blocks_there() {
        for (const auto& partial : handle_.get_download_queue()) {
            if (partial.piece_index == kPiece) return partial.finished + partial.writing;
        }
        return 0;
    }

    // The most peers one of its blocks still to come is asked of.
    int most_peers_a_block() {
        int most = 0;
        for (const auto& partial : handle_.get_download_queue()) {
            if (partial.piece_index != kPiece) continue;
            for (int b = 0; b < partial.blocks_in_piece; ++b) {
                if (partial.blocks[b].state != lt::block_info::requested) continue;
                most = std::max(most, static_cast<int>(partial.blocks[b].num_peers));
            }
        }
        return most;
    }

    void ask_first(lt::deadline_flags_t flags) {
        handle_.clear_piece_deadlines();
        handle_.set_piece_deadline(kPiece, 0, flags);
    }

    std::unique_ptr<lt::session> session_;
    lt::torrent_handle handle_;
};

TEST_F(StuckBlocksOfOnePiece, AnotherPeerIsAskedForThemOnceWithTheFlag) {
    ASSERT_EQ(most_peers_a_block(), 1);
    ask_first(lt::torrent_handle::ask_a_second_peer);
    int most = 0;
    EXPECT_TRUE(until(seconds(4), [&] {
        most = std::max(most, most_peers_a_block());
        return handle_.have_piece(kPiece);
    }));
    EXPECT_EQ(most, 2);
}

TEST_F(StuckBlocksOfOnePiece, TheyStayWhereTheyAreWithoutIt) {
    ask_first({});
    EXPECT_FALSE(there_within(seconds(4)));
}

// The engine: a reader jumps as one of its two peers all but stops.
TEST_F(StuckBlocks, TheEngineAsksAnotherPeerForThem) {
    ASSERT_NE(proxy_.port(), 0);
    SeekServeEngine::Config config;
    config.session.save_path = (dir_ / "engine").string();
    config.session.enable_webtorrent = false;
    config.session.proxy.enabled = true;
    config.session.proxy.hostname = "127.0.0.1";
    config.session.proxy.port = proxy_.port();
    config.cache.db_path = (dir_ / "cache.db").string();
    config.auth_token = "tok";
    config.scheduler.urgent_horizon = seconds(3);
    config.scheduler.urgent_floor_bytes = 2 * kPieceSize;
    config.scheduler.wait_focus_after = seconds(1);

    // While the first pieces come libtorrent learns how long one takes, and
    // would ask another peer for a stuck block only after that long; it is
    // more than `wait_focus_after`, as in the app.
    proxy_.limit_download(kBefore);
    SeekServeEngine engine(config);
    ASSERT_TRUE(engine.start_server());
    const auto v1 = ti_->info_hashes().v1;
    const auto magnet = "magnet:?xt=urn:btih:" +
                        lt::aux::to_hex({v1.data(), static_cast<std::ptrdiff_t>(v1.size())}) +
                        "&x.pe=127.0.0.2:" + std::to_string(good_) +
                        "&x.pe=127.0.0.3:" + std::to_string(stopping_);
    const auto added = engine.add_torrent(magnet, "", torrent_file());
    ASSERT_TRUE(added);
    ASSERT_TRUE(until(seconds(5), [&] { return bool(engine.select_file(added.value(), 0)); }));
    const auto url = engine.get_stream_url(added.value(), 0);
    ASSERT_TRUE(url);
    const auto read = [&](int piece) {
        const auto from = static_cast<std::int64_t>(piece) * kPieceSize;
        return test::http_status(url.value(), "bytes=" + std::to_string(from) + "-" +
                                                  std::to_string(from + kPieceSize - 1));
    };
    for (int piece = 0; piece < 6; ++piece) ASSERT_EQ(read(piece), 206);

    proxy_.limit_download_from(good_, kGood);
    proxy_.limit_download_from(stopping_, kAllButStopped);
    // Either peer can take the first blocks. A slow peer alone does not
    // guarantee a stall if the other keeps finishing blocks. Hold the
    // downlink until this seek, with both seeds present, triggers a new kick.
    const auto status_now = [&] { return json::parse(engine.get_status_json(added.value())); };
    const int before = status_now().at("wait_kicks");
    proxy_.suspend_download(true);
    const auto start = Clock::now();
    auto response = std::async(std::launch::async, read, 30);
    json stalled;
    const bool kicked = until(seconds(4), [&] {
        if (!proxy_.download_blocked()) return false;
        stalled = status_now();
        return stalled.value("playhead_piece", -1) == 30 && stalled.value("num_seeds", 0) == 2 &&
               stalled.value("readers_waiting_download", 0) > 0 &&
               stalled.value("wait_kicks", 0) > before;
    });
    proxy_.suspend_download(false);
    EXPECT_TRUE(kicked) << stalled.dump();
    EXPECT_EQ(response.get(), 206);
    const auto took = std::chrono::duration_cast<milliseconds>(Clock::now() - start);
    const auto status = status_now();
    EXPECT_GT(status.value("wait_kicks", 0), before) << status.dump();
    // It was 25 seconds, as long as the slow peer took.
    EXPECT_LT(took, seconds(12)) << status.dump();
}

}  // namespace
}  // namespace seekserve
