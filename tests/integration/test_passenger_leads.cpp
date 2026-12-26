// A film downloading with nobody watching, read by a passenger that asks for
// its bytes (app BUG-895): on the app's phone, with slow peers, the film's
// first piece came after 16 minutes and 51 MB of other pieces, as 25 of them
// were urgent at once and the bandwidth went to all. Offline: one seeder on
// 127.0.0.1 behind a slow proxy.

#include <gtest/gtest.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <future>
#include <iostream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include <unistd.h>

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
        create_dirs();
        write_film("film.mkv");
        seed("film.mkv", kPieceSize);
    }

    void write_film(const std::string& name) {
        std::string data(static_cast<std::size_t>(kPieces) * kPieceSize, '\0');
        std::uint32_t x = 7;
        for (auto& c : data) c = static_cast<char>((x = x * 1664525u + 1013904223u) >> 24);
        std::ofstream((dir_ / "seed" / name).string(), std::ios::binary)
            .write(data.data(), static_cast<std::streamsize>(data.size()));
    }

    void create_dirs() {
        // Concurrent decoders can sample exactly the same clock tick.
        dir_ = fs::temp_directory_path() / ("seekserve_leads_" + std::to_string(::getpid()) + "_" +
            std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
        fs::create_directories(dir_ / "seed");
        fs::create_directories(dir_ / "engine");
    }

    void seed(const std::string& name, int piece_size) {
        lt::create_torrent ct(lt::list_files((dir_ / "seed" / name).string()), piece_size,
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

    std::string expected_piece(int piece, const char* name = "film.mkv") const {
        std::ifstream in(dir_ / "seed" / name, std::ios::binary);
        in.seekg(piece * kPieceSize);
        std::string data(kPieceSize, ' ');
        EXPECT_TRUE(in.read(data.data(), kPieceSize));
        return data;
    }

    static std::string piece_range(int piece) {
        const auto from = static_cast<std::int64_t>(piece) * kPieceSize;
        return "bytes=" + std::to_string(from) + "-" + std::to_string(from + kPieceSize - 1);
    }

    // Background selection can already have filled the first candidate.
    // Verify every hit and keep the first genuinely missing Range open.
    void request_missing_piece(const std::string& url, int& piece, std::future<std::string>& pending) {
        for (piece = kPieces - 3; piece >= kPieces / 2; --piece) {
            pending = std::async(std::launch::async, [&url, piece] {
                return test::http_get_body(url, piece_range(piece));
            });
            if (pending.wait_for(std::chrono::milliseconds(1200)) == std::future_status::timeout) {
                ASSERT_TRUE(proxy_.download_blocked());
                return;
            }
            ASSERT_TRUE(pending.get() == expected_piece(piece));
        }
        FAIL() << "all distant ranges were already cached";
    }

    fs::path dir_;
    test::LoopbackSocks5 proxy_;
    SeekServeEngine::Config config_;
    std::unique_ptr<lt::session> seeder_;
    std::string magnet_;
};

// FFmpeg reads the first bytes, then opens a second range at the moov
// box of an MP4 whose index follows its media. Keep that trip affordable.
class Mp4Index : public PassengerLeads {
protected:
    void SetUp() override {
        create_dirs();
        write_film("film.mp4");
        seed("film.mp4", kPieceSize);
        config_.scheduler.urgent_horizon = std::chrono::seconds(3);
        config_.scheduler.urgent_floor_bytes = 2 * kPieceSize;
        config_.server.stall_timeout = std::chrono::seconds(12);
    }
};

TEST_F(Mp4Index, DecoderCanReadTheTailAfterTheFirstPiece) {
    using namespace std::chrono;
    SeekServeEngine engine(config_);
    std::string id, url;
    const auto start = steady_clock::now();
    ASSERT_NO_FATAL_FAILURE(download_slowly(engine, id, url));
    proxy_.limit_download(4 * kPieceSize);
    for (int p : {0, kPieces - 1, 0}) {
        auto body = test::http_get_body(url, piece_range(p));
        ASSERT_TRUE(body == expected_piece(p, "film.mp4"));
    }
    const auto status = json::parse(engine.get_status_json(id));
    const auto bytes = status.at("total_download").get<long long>();
    std::cout << "head_tail_head_ms=" << duration_cast<milliseconds>(steady_clock::now() - start).count()
              << " downloaded=" << bytes << std::endl;
    EXPECT_LT(bytes, 3 * kPieceSize);
}

// File selection and prefetch are separate calls. Let a known seeder
// complete the handshake between them, while all files are filtered.
// With redundant connections kept, it should still serve the next call.
TEST_F(PassengerLeads, KeepsTheSeederWhileWaitingForPrefetch) {
    using namespace std::chrono;
    config_.session.close_redundant_connections = false;
    proxy_.suspend_download(true);
    SeekServeEngine engine(config_);
    ASSERT_TRUE(engine.start_server());
    const auto added = engine.add_torrent(magnet_, "", torrent_file());
    ASSERT_TRUE(added);
    const auto id = added.value();
    auto status = [&] { return json::parse(engine.get_status_json(id)); };
    auto until = [](auto ready) {
        const auto limit = steady_clock::now() + seconds(4);
        while (!ready()) {
            if (steady_clock::now() >= limit) return false;
            std::this_thread::sleep_for(milliseconds(5));
        }
        return true;
    };
    ASSERT_TRUE(until([&] { return proxy_.download_blocked(); }));
    ASSERT_TRUE(engine.set_wanted_files(id, -1, -1));
    ASSERT_TRUE(until([&] {
        return status().at("state") == static_cast<int>(lt::torrent_status::finished);
    }));
    proxy_.suspend_download(false);
    ASSERT_TRUE(until([&] { return status().at("total_download").get<long long>() > 0; }));
    ASSERT_TRUE(engine.fetch_ends_ahead(id, 0));
    ASSERT_TRUE(until([&] {
        return status().at("all_time_download").get<long long>() >= kPieceSize;
    })) << status().dump();
}

// File checks may finish before the first file is enabled. Move the
// session tick out of the test window and observe the actual handshake.
TEST_F(PassengerLeads, ConnectsWhenTheFirstFilteredFileIsEnabled) {
    using namespace std::chrono;
    config_.session.close_redundant_connections = false;
    proxy_.suspend_download(true);
    for (const int budget : {0, 1}) {
        SCOPED_TRACE(budget);
        TorrentSessionManager manager(config_.session);
        lt::settings_pack settings;
        settings.set_int(lt::settings_pack::tick_interval, 10000);
        settings.set_int(lt::settings_pack::torrent_connect_boost, budget);
        manager.session().apply_settings(settings);

        auto atp = lt::load_torrent_file(torrent_file());
        atp.save_path = config_.session.save_path;
        atp.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
        atp.file_priorities.push_back(lt::dont_download);
        // Both loopback addresses go to the fixture's single seeder.
        atp.peers.emplace_back(lt::address_v4::loopback(), seeder_->listen_port());
        atp.peers.emplace_back(lt::make_address_v4("127.0.0.2"), seeder_->listen_port());
        auto handle = manager.session().add_torrent(std::move(atp));
        const auto checked = steady_clock::now() + seconds(3);
        while (handle.status().state != lt::torrent_status::finished) {
            ASSERT_LT(steady_clock::now(), checked);
            std::this_thread::sleep_for(milliseconds(5));
        }
        ASSERT_EQ(handle.status().list_peers, 2);
        ASSERT_EQ(handle.status().num_connections, 0);
        const auto start = steady_clock::now();
        auto want = [&](lt::download_priority_t priority) {
            handle.prioritize_files(std::vector<lt::download_priority_t>{priority});
        };
        want(lt::default_priority);
        if (budget > 0) {
            while (!proxy_.download_blocked() && steady_clock::now() - start < seconds(2)) {
                std::this_thread::sleep_for(milliseconds(5));
            }
            std::cout << "start_filtered_ms="
                      << duration_cast<milliseconds>(steady_clock::now() - start).count() << std::endl;
            EXPECT_TRUE(proxy_.download_blocked());
        }
        EXPECT_EQ(handle.status().num_connections, budget);
        // A second transition must neither replenish the budget nor
        // open a duplicate while the first handshake is outstanding.
        want(lt::dont_download);
        want(lt::default_priority);
        EXPECT_EQ(handle.status().num_connections, budget);
    }
    proxy_.suspend_download(false);
}

// Optional decoder benchmark. scripts/benchmark-frames.sh generates the
// media in a scratch directory and checks every frame against the source.
class StreamingFrames : public PassengerLeads {
protected:
    void SetUp() override {
        create_dirs();
        const auto* file = std::getenv("BENCH_FILE");
        ASSERT_NE(file, nullptr);
        const auto name = fs::path(file).filename().string();
        fs::copy_file(file, dir_ / "seed" / name);
        if (std::getenv("BENCH_SEEKS")) {
            fs::copy_file(file, dir_ / "engine" / name);
        }
        seed(name, std::getenv("BENCH_HANDOFF") ? 2 * 1024 * 1024 : 512 * 1024);
        using namespace std::chrono;
        config_.scheduler.urgent_horizon = milliseconds(3000);
        config_.scheduler.startup_focus_bytes = 1024 * 1024;
        config_.scheduler.urgent_floor_bytes = 512 * 1024;
        config_.session.close_redundant_connections = false;
        config_.server.stall_timeout = seconds(15);
        proxy_.limit_download(1024 * 1024);
    }

    template <typename Callback>
    void decode_frames(const std::string& url, const std::string& options, int count, Callback first_frame) {
        ASSERT_EQ(url.find("http://127.0.0.1:"), 0u);
        ASSERT_EQ(url.find('\''), std::string::npos);
        const auto command = "ffmpeg -nostdin -v error -rw_timeout 18000000 -threads 1 " +
            options + " -i '" + url + "' -frames:v " + std::to_string(count) +
            " -an -threads 1 -f framehash -flush_packets 1 -hash sha256 -";
        auto* pipe = popen(command.c_str(), "r");
        ASSERT_NE(pipe, nullptr);
        char line[1024];
        int frames = 0;
        while (fgets(line, sizeof(line), pipe)) {
            if (line[0] == '#') continue;
            if (frames++ == 0) first_frame();
            std::cout << "FRAME " << line;
        }
        EXPECT_EQ(pclose(pipe), 0);
        EXPECT_EQ(frames, count);
    }
};

TEST_F(StreamingFrames, DISABLED_Decode) {
    using namespace std::chrono;
    SeekServeEngine engine(config_);
    ASSERT_TRUE(engine.start_server());
    const auto start = steady_clock::now();
    auto ms = [&] { return duration_cast<milliseconds>(steady_clock::now() - start).count(); };
    if (std::getenv("BENCH_SEEKS")) magnet_.erase(magnet_.find("&x.pe="));
    auto added = engine.add_torrent(magnet_, "", torrent_file());
    ASSERT_TRUE(added);
    const auto id = added.value();
    const bool handoff = std::getenv("BENCH_HANDOFF") != nullptr;
    if (handoff || std::getenv("BENCH_PREPARE")) {
        while (!engine.set_wanted_files(id, -1, -1)) {
            ASSERT_LT(ms(), 3000);
            std::this_thread::sleep_for(milliseconds(2));
        }
        ASSERT_TRUE(engine.fetch_ends_ahead(id, 0));
        for (;;) {
            auto status = json::parse(engine.get_status_json(id));
            const int left = status.value("ends_ahead_left", -1);
            if (handoff && status.at("total_download").get<long long>() >= 1600 * 1024) {
                ASSERT_GT(left, 0);
                break;
            }
            if (!handoff && left == 0) break;
            ASSERT_LT(ms(), 15000);
            std::this_thread::sleep_for(milliseconds(20));
        }
    }
    if (std::getenv("BENCH_SEEKS")) {
        while (json::parse(engine.get_status_json(id)).at("progress").get<double>() < 1.0) {
            ASSERT_LT(ms(), 15000);
            std::this_thread::sleep_for(milliseconds(20));
        }
        ASSERT_EQ(json::parse(engine.get_status_json(id)).at("total_download"), 0);
    }
    const auto prep = ms();
    while (!engine.select_file(id, 0)) {
        ASSERT_LT(ms() - prep, 3000);
        std::this_thread::sleep_for(milliseconds(2));
    }
    const auto url = engine.get_stream_url(id, 0);
    ASSERT_TRUE(url);
    auto decode = [&](const std::string& options, int count) {
        const auto begin = options.empty() ? prep : ms();
        decode_frames(url.value(), options, count, [&] {
            std::cout << "TIMING prep_ms=" << prep << " first_ms=" << ms() - begin
                      << " " << options << std::endl;
        });
    };
    if (std::getenv("BENCH_SEEKS")) {
        ASSERT_NO_FATAL_FAILURE(decode("-multiple_requests 1", 1));
        // Each seek opens a fresh decoder, as on a buffering reopen.
        for (const auto* target : {"31.375", "8.625", "50.125", "17.625"}) {
            ASSERT_NO_FATAL_FAILURE(decode(std::string("-multiple_requests 1 -ss ") + target, 1));
        }
    } else {
        decode("", 144);
    }
}

// scripts/benchmark-frames.sh --outage supplies the video, target piece and
// expected frame hashes. Run each mode in a fresh process with an empty cache.
TEST_F(StreamingFrames, DISABLED_DecodeDuringOutage) {
    using namespace std::chrono;
    const auto* fault = std::getenv("BENCH_FAULT");
    const auto* piece = std::getenv("BENCH_TARGET_PIECE");
    ASSERT_NE(fault, nullptr);
    ASSERT_NE(piece, nullptr);
    const int target = std::atoi(piece);
    ASSERT_GT(target, 0);
    const std::string mode(fault);
    ASSERT_TRUE(mode == "clear" || mode == "select" || mode == "seek");
    ASSERT_EQ(std::getenv("BENCH_SEEKS"), nullptr);
    ASSERT_EQ(std::getenv("BENCH_HANDOFF"), nullptr);
    SeekServeEngine engine(config_);
    ASSERT_TRUE(engine.start_server());
    const auto added = engine.add_torrent(magnet_, "", torrent_file());
    ASSERT_TRUE(added);
    const auto id = added.value();
    const auto start = steady_clock::now();
    auto ms = [&] { return duration_cast<milliseconds>(steady_clock::now() - start).count(); };
    while (!engine.select_file(id, 0)) {
        ASSERT_LT(ms(), 3000);
        std::this_thread::sleep_for(milliseconds(2));
    }
    if (mode == "select") proxy_.suspend_download(true);
    const auto url = engine.get_stream_url(id, 0);
    ASSERT_TRUE(url);

    auto decode = [&](bool seek) {
        const auto begin = seek ? ms() : 0;
        const bool interrupt = mode == (seek ? "seek" : "select");
        long long armed = -1, blocked = -1, restored = -1, first = -1, before = -1;
        std::atomic<bool> done{false};
        auto status = [&] { return json::parse(engine.get_status_json(id)); };
        auto monitor = std::async(std::launch::async, [&] {
            if (seek) {
                // Wait for FFmpeg's actual target Range, past any index
                // lookup. The downlink is still open until this point.
                while (!done && ms() - begin < 8000) {
                    if (status().at("playhead_piece") == target) {
                        armed = ms() - begin;
                        break;
                    }
                    std::this_thread::sleep_for(milliseconds(3));
                }
                if (armed < 0) return;
            } else {
                armed = 0;
            }
            if (!interrupt) return;
            if (seek) proxy_.suspend_download(true);
            while (!proxy_.download_blocked() && !done && ms() - begin - armed < 3000)
                std::this_thread::sleep_for(milliseconds(2));
            if (!proxy_.download_blocked() || done) {
                proxy_.suspend_download(false);
                return;
            }
            blocked = ms() - begin;
            before = status().at("total_download").get<long long>();
            std::this_thread::sleep_for(milliseconds(1200));
            proxy_.limit_download(32 * 1024);
            proxy_.suspend_download(false);
            std::this_thread::sleep_for(milliseconds(600));
            restored = ms() - begin;
            proxy_.limit_download(1024 * 1024);
        });
        const auto options = seek ? "-multiple_requests 1 -ss 50.125" : "-multiple_requests 1";
        decode_frames(url.value(), options, 1, [&] {
            first = ms() - begin;
            done = true;
        });
        done = true;
        monitor.get();
        const auto bytes = before < 0 ? -1 : status().at("total_download").get<long long>() - before;
        std::cout << "FAULT scenario=" << mode << " seek=" << seek << " interrupt=" << interrupt
                  << " arm_ms=" << armed << " blocked_ms=" << blocked << " restored_ms=" << restored
                  << " first_ms=" << first << " recovery_ms=" << (restored < 0 ? -1 : first - restored)
                  << " bytes=" << bytes << std::endl;
        if (interrupt) {
            EXPECT_GE(blocked, 0);
            EXPECT_GE(restored - blocked, 1800);
            EXPECT_GT(first, restored);
        }
    };
    ASSERT_NO_FATAL_FAILURE(decode(false));
    if (mode != "select") {
        ASSERT_NO_FATAL_FAILURE(decode(true));
    }
}

// A player takes time to open its decoder after selecting a file. The
// scheduler can start the head now, while leaving the first actual range
// free to move it and to start focus.
TEST_F(PassengerLeads, SelectionPrimesTheHeadBeforeTheDecoderOpens) {
    using namespace std::chrono;
    config_.server.stall_timeout = seconds(10);
    SeekServeEngine engine(config_);
    std::string id, url;
    ASSERT_NO_FATAL_FAILURE(download_slowly(engine, id, url));
    auto status = json::parse(engine.get_status_json(id));
    EXPECT_GT(status.at("active_deadlines").get<int>(), 0);
    EXPECT_FALSE(status.at("startup_focus").get<bool>());
    proxy_.limit_download(4 * kPieceSize);
    std::this_thread::sleep_for(milliseconds(80));
    ASSERT_TRUE(test::http_get_body(url, piece_range(0)) == expected_piece(0));
    const auto bytes = json::parse(engine.get_status_json(id)).at("total_download").get<long long>();
    EXPECT_LT(bytes, kPieceSize * 2);
}

// With metadata and a known seeder, waiting a whole session tick before
// connecting would cost more than transferring the first piece.
TEST_F(PassengerLeads, KnownPeerStartsBeforeTheNextSecond) {
    using namespace std::chrono;
    config_.server.stall_timeout = seconds(15);
    SeekServeEngine engine(config_);
    std::string id, url;
    const auto start = steady_clock::now();
    ASSERT_NO_FATAL_FAILURE(download_slowly(engine, id, url));
    proxy_.limit_download(8 * kPieceSize);
    const auto body = test::http_get_body(url, piece_range(0));
    const auto elapsed = duration_cast<milliseconds>(steady_clock::now() - start);
    std::cout << "first_piece_ms=" << elapsed.count() << std::endl;
    ASSERT_TRUE(body == expected_piece(0));
    EXPECT_LT(elapsed, milliseconds(950));
}

TEST_F(PassengerLeads, CachedSeeksDuringOutageAndPendingRangeRecovers) {
    using namespace std::chrono;
    config_.server.stall_timeout = seconds(15);
    SeekServeEngine engine(config_);
    std::string id, url;
    ASSERT_NO_FATAL_FAILURE(download_slowly(engine, id, url));
    proxy_.limit_download(4 * kPieceSize);
    auto read = [&](int p) { return test::http_get_body(url, piece_range(p)); };
    auto downloaded = [&] {
        return json::parse(engine.get_status_json(id)).at("total_download").get<std::int64_t>();
    };
    ASSERT_TRUE(read(0) == expected_piece(0));
    const auto at_head = downloaded();
    const auto jump = steady_clock::now();
    ASSERT_TRUE(read(12) == expected_piece(12));
    proxy_.suspend_download(true);
    const auto jump_ms = duration_cast<milliseconds>(steady_clock::now() - jump).count();
    const auto limit = steady_clock::now() + seconds(3);
    while (!proxy_.download_blocked() && steady_clock::now() < limit) {
        std::this_thread::sleep_for(milliseconds(5));
    }
    ASSERT_TRUE(proxy_.download_blocked());
    const auto at_outage = downloaded();
    std::cout << "jump_ms=" << jump_ms << " jump_bytes=" << at_outage - at_head << std::endl;
    std::vector<long long> samples;
    for (int i = 0; i < 30; ++i) {
        const int piece = (i % 2 == 0) ? 0 : 12;
        auto start = steady_clock::now();
        auto body = read(piece);
        samples.push_back(duration_cast<microseconds>(steady_clock::now() - start).count());
        ASSERT_TRUE(body == expected_piece(piece));
    }
    std::sort(samples.begin(), samples.end());
    std::cout << "cached_256KiB_us p50=" << samples[14] << " p95=" << samples[28]
              << " max=" << samples.back() << std::endl;
    EXPECT_LT(samples[28], 100000);
    // Keep the same HTTP response open through the outage and a trickle.
    int far = -1;
    std::future<std::string> pending;
    ASSERT_NO_FATAL_FAILURE(request_missing_piece(url, far, pending));
    proxy_.limit_download(32 * 1024);
    proxy_.suspend_download(false);
    EXPECT_EQ(pending.wait_for(milliseconds(600)), std::future_status::timeout);
    const auto recovery = steady_clock::now();
    proxy_.limit_download(8 * kPieceSize);
    auto response = pending.get();
    const auto elapsed = duration_cast<milliseconds>(steady_clock::now() - recovery);
    const auto traffic = downloaded() - at_outage;
    std::cout << "recovery_ms=" << elapsed.count() << " recovery_bytes=" << traffic
              << " target=" << far << std::endl;
    EXPECT_TRUE(response == expected_piece(far));
    EXPECT_LT(elapsed, seconds(5));
}

// Even if the HTTP thread wakes up late, no more than 512 KiB can
// cross the proxy after the blackout. That includes protocol overhead
// and any blocks already queued for the previous playhead.
TEST_F(PassengerLeads, ASeekAfterAnOutageFitsInTwoPiecesOfTraffic) {
    using namespace std::chrono;
    config_.server.stall_timeout = seconds(15);
    SeekServeEngine engine(config_);
    std::string id, url;
    ASSERT_NO_FATAL_FAILURE(download_slowly(engine, id, url));
    proxy_.limit_download(4 * kPieceSize);
    auto read = [&](int p) { return test::http_get_body(url, piece_range(p)); };
    ASSERT_TRUE(read(0) == expected_piece(0));
    ASSERT_TRUE(read(12) == expected_piece(12));
    proxy_.suspend_download(true);
    const auto limit = steady_clock::now() + seconds(3);
    while (!proxy_.download_blocked() && steady_clock::now() < limit) {
        std::this_thread::sleep_for(milliseconds(5));
    }
    ASSERT_TRUE(proxy_.download_blocked());
    int far = -1;
    std::future<std::string> pending;
    ASSERT_NO_FATAL_FAILURE(request_missing_piece(url, far, pending));
    EXPECT_EQ(json::parse(engine.get_status_json(id)).at("playhead_piece"), far);
    proxy_.limit_download(8 * kPieceSize);
    proxy_.grant_download(2 * kPieceSize);
    const bool ready = pending.wait_for(seconds(3)) == std::future_status::ready;
    proxy_.suspend_download(false);
    EXPECT_TRUE(ready) << "The new range sat behind more than one piece of stale traffic";
    EXPECT_TRUE(pending.get() == expected_piece(far));
}

// Compare with and without a delayed request path. Keep the full
// downstream pacing in both cases. This optional benchmark includes a
// separate cold start and a byte-for-byte check of all 16 pieces.
TEST_F(PassengerLeads, DISABLED_SequentialThroughput) {
    using namespace std::chrono;
    const auto delay = std::getenv("BENCH_DELAY") ? milliseconds(150) : milliseconds(0);
    proxy_.delay_requests(delay);
    config_.server.stall_timeout = seconds(15);
    SeekServeEngine engine(config_);
    std::string id, url;
    const auto start = steady_clock::now();
    ASSERT_NO_FATAL_FAILURE(download_slowly(engine, id, url));
    proxy_.limit_download(8 * kPieceSize);
    ASSERT_TRUE(test::http_get_body(url, piece_range(0)) == expected_piece(0));
    const auto steady = steady_clock::now();
    const int count = 16;
    for (int p = 1; p < count; ++p) {
        ASSERT_TRUE(test::http_get_body(url, piece_range(p)) == expected_piece(p));
    }
    // Count from addition. The seeder may already have sent more pieces
    // while the first HTTP read was waiting for disk or CPU.
    const auto elapsed = steady_clock::now() - start;
    const auto rate = count * kPieceSize / 1024 / duration<double>(elapsed).count();
    std::cout << "throughput_KiB_s=" << rate << " delay_ms=" << delay.count()
              << " cold_ms=" << duration_cast<milliseconds>(steady - start).count()
              << " total_ms=" << duration_cast<milliseconds>(elapsed).count() << std::endl;
}

// Byte budget instead of elapsed time: one peer, metadata already local.
// The first player request must get its own piece before a long lookahead
// consumes the connection, even when playback starts far into the file.
TEST_F(PassengerLeads, FirstRangeGetsItsPieceBeforeTheLookahead) {
    using namespace std::chrono;
    config_.server.stall_timeout = seconds(15);
    SeekServeEngine engine(config_);
    std::string id, url;
    const auto start = steady_clock::now();
    ASSERT_NO_FATAL_FAILURE(download_slowly(engine, id, url));
    proxy_.limit_download(2 * kPieceSize);
    const int first = 20;
    auto body = test::http_get_body(url, piece_range(first));
    const auto elapsed = duration_cast<milliseconds>(steady_clock::now() - start);
    auto status = json::parse(engine.get_status_json(id));
    std::cout << "distant_piece_ms=" << elapsed.count()
              << " downloaded=" << status.at("total_download") << std::endl;
    ASSERT_TRUE(body == expected_piece(first));
    EXPECT_LE(status.at("total_download").get<std::int64_t>(), 3 * kPieceSize)
        << status.dump();
}

// A complete film on disk. Cross piece boundaries in both directions
// using independent HTTP requests. No seeder is needed for these bytes.
TEST_F(PassengerLeads, ScatteredRangesOnDisk) {
    using namespace std::chrono;
    config_.server.stall_timeout = seconds(4);
    fs::copy_file(dir_ / "seed" / "film.mkv", dir_ / "engine" / "film.mkv");
    magnet_.erase(magnet_.find("&x.pe="));
    SeekServeEngine engine(config_);
    std::string id, url;
    ASSERT_NO_FATAL_FAILURE(download_slowly(engine, id, url));
    ASSERT_TRUE(test::http_get_body(url, piece_range(0)) == expected_piece(0));
    std::ifstream in(dir_ / "seed" / "film.mkv", std::ios::binary);
    constexpr int len = 64 * 1024;
    std::vector<long long> samples;
    for (int i = 0; i < 100; ++i) {
        const int offset = (1 + (i * 19) % (kPieces - 1)) * kPieceSize - len / 2;
        const auto range = "bytes=" + std::to_string(offset) + "-" +
                           std::to_string(offset + len - 1);
        auto start = steady_clock::now();
        auto body = test::http_get_body(url, range);
        samples.push_back(duration_cast<microseconds>(steady_clock::now() - start).count());
        std::string expected(len, ' ');
        in.seekg(offset);
        ASSERT_TRUE(in.read(expected.data(), len));
        ASSERT_TRUE(body == expected);
    }
    EXPECT_EQ(json::parse(engine.get_status_json(id)).at("total_download").get<long long>(), 0);
    std::sort(samples.begin(), samples.end());
    std::cout << "disk_64KiB_us p50=" << samples[49] << " p95=" << samples[94]
              << " max=" << samples.back() << std::endl;
    EXPECT_LT(samples[94], 100000);
}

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
