// A torrent with several files, as a season pack is: what selecting one of
// them does (app WORK-29, phase P4, step P4-01), what the status says of
// each wanted file (step P4-02), and the two files a torrent may want at
// once, the one a player reads and the one that downloads behind it (step
// P4-03, app DEC-42).
// Offline: a second session seeds the torrent on 127.0.0.1 and the engine
// reaches it only through LoopbackSocks5, with no DHT and no trackers.

#include <gtest/gtest.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/download_priority.hpp>
#include <libtorrent/extensions.hpp>
#include <libtorrent/file_storage.hpp>
#include <libtorrent/hex.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/peer_request.hpp>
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

#include "http_range_client.hpp"
#include "loopback_socks5.hpp"
#ifdef SEEKSERVE_PENDING_WRITE_TEST
#include "pending_write.hpp"
#endif

namespace seekserve {
namespace {

namespace fs = std::filesystem;
using json = nlohmann::json;
using test::http_get_body;
using test::http_status;
using test::LoopbackSocks5;

constexpr int kPiece = 16 * 1024;
// Until a file is selected every file of a new torrent is wanted, and on
// loopback a small one would be complete before the test selects another:
// the tests keep the proxy this slow (bytes per second) until they select.
constexpr int kTrickle = 64 * 1024;
const char* const kFolder = "Show.S01";
const char* const kE01 = "Show.S01E01.mkv";
const char* const kE01Subtitles = "Show.S01E01.srt";
const char* const kE02 = "Show.S01E02.mkv";
const char* const kE03 = "Show.S01E03.mkv";

struct PackFile {
    const char* name;
    int size;
};

// In the order of the torrent. No size is a multiple of the piece size: the
// files of a v1 torrent follow one another, so each of them shares its last
// piece with the next one.
const PackFile kPack[] = {
    {kE01, 512 * 1024 + 4321},
    {kE01Subtitles, 700},
    {kE02, 4 * 1024 * 1024 + 1234},
    {kE03, 256 * 1024 + 99},
};

template <typename Pred>
bool wait_for(Pred done, std::chrono::seconds limit = std::chrono::seconds(20)) {
    auto until = std::chrono::steady_clock::now() + limit;
    while (std::chrono::steady_clock::now() < until) {
        if (done()) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    return done();
}

// Bytes that do not repeat from one piece to the next: a piece read in the
// place of another must not pass for the right one.
std::string content_of(int size, std::uint32_t seed) {
    std::string data(static_cast<std::size_t>(size), '\0');
    std::uint32_t x = seed * 2654435761u + 1;
    for (auto& c : data) {
        x = x * 1664525u + 1013904223u;
        c = static_cast<char>(x >> 24);
    }
    return data;
}

std::string read_file(const fs::path& path) {
    std::ifstream in(path.string(), std::ios::binary);
    return {std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>()};
}

// The files the engine said complete, in the order it said so.
class CompletedFiles {
public:
    explicit CompletedFiles(SeekServeEngine& engine) : engine_(engine) {
        engine_.set_event_callback([this](const std::string& event) {
            auto e = json::parse(event);
            if (e["type"] != "file_completed") return;
            std::lock_guard lock(mu_);
            files_.push_back(e["data"]["file_index"].get<FileIndex>());
        });
    }

    // set_event_callback waits for a callback in progress.
    ~CompletedFiles() { engine_.set_event_callback(nullptr); }

    bool has(FileIndex fi) const {
        std::lock_guard lock(mu_);
        return std::find(files_.begin(), files_.end(), fi) != files_.end();
    }

private:
    SeekServeEngine& engine_;
    mutable std::mutex mu_;
    std::vector<FileIndex> files_;
};

json status_of(SeekServeEngine& engine, const TorrentId& id) {
    return json::parse(engine.get_status_json(id));
}

// libtorrent's state for a torrent with every wanted piece and files it does
// not want: finished, not seeding.
constexpr int kFinished = static_cast<int>(lt::torrent_status::finished);

bool finished(SeekServeEngine& engine, const TorrentId& id) {
    auto status = status_of(engine, id);
    return status.value("state", 0) == kFinished && status.value("progress", 0.0) >= 1.0;
}

int peers_of(SeekServeEngine& engine, const TorrentId& id) {
    return status_of(engine, id).value("num_peers", -1);
}

// What the status says of file `fi` among the files the torrent wants; null
// when the file is not among them.
json wanted_file(const json& status, FileIndex fi) {
    if (!status.contains("files")) return nullptr;
    for (const auto& file : status["files"]) {
        if (file.value("index", -1) == fi) return file;
    }
    return nullptr;
}

std::int64_t bytes_of(const json& file) {
    return file.is_object() ? file.value("downloaded", std::int64_t{-1}) : -1;
}

bool whole(const json& file) {
    return file.is_object() && file.value("complete", false);
}

// What a wanted file is wanted for: "reader", "background", or nothing for
// the subtitles and for a file no call has named.
std::string role_of(const json& file) {
    return file.is_object() ? file.value("role", std::string()) : std::string();
}

int size_of(const std::string& name) {
    for (const auto& file : kPack) {
        if (name == file.name) return file.size;
    }
    return -1;
}

class MultiFileTorrent : public ::testing::Test {
protected:
    void SetUp() override {
        dir_ = fs::temp_directory_path() / ("seekserve_multi_file_" + std::to_string(
            std::chrono::steady_clock::now().time_since_epoch().count()));
        fs::create_directories(dir_ / "seed" / kFolder);
        fs::create_directories(dir_ / "engine");

        std::uint32_t seed = 1;
        for (const auto& file : kPack) {
            auto data = content_of(file.size, seed++);
            std::ofstream((dir_ / "seed" / kFolder / file.name).string(), std::ios::binary)
                .write(data.data(), static_cast<std::streamsize>(data.size()));
        }

        make_torrent(kPiece);
    }

    void make_torrent(int piece_length) {
        // v1 only: a v2 torrent pads every file to a piece boundary, and no
        // piece would belong to two files. Sorted, so the order is kPack's.
        auto files = lt::list_files((dir_ / "seed" / kFolder).string());
        std::sort(files.begin(), files.end(),
                  [](const auto& a, const auto& b) { return a.filename < b.filename; });
        lt::create_torrent ct(std::move(files), piece_length, lt::create_torrent::v1_only);
        lt::set_piece_hashes(ct, (dir_ / "seed").string());
        torrent_file_ = ct.generate_buf();
        ti_ = lt::load_torrent_buffer(torrent_file_).ti;
    }

    void TearDown() override {
        std::error_code ec;
        fs::remove_all(dir_, ec);
    }

    SeekServeEngine::Config engine_config(int proxy_port) const {
        SeekServeEngine::Config config;
        config.session.save_path = (dir_ / "engine").string();
        config.session.enable_webtorrent = false;
        config.session.proxy.enabled = true;
        config.session.proxy.hostname = "127.0.0.1";
        config.session.proxy.port = proxy_port;
        config.cache.db_path = (dir_ / "cache.db").string();
        config.auth_token = "tok";
        return config;
    }

    std::unique_ptr<lt::session> start_seeder() const {
        lt::settings_pack sp;
        sp.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
        sp.set_bool(lt::settings_pack::enable_dht, false);
        sp.set_bool(lt::settings_pack::enable_lsd, false);
        sp.set_bool(lt::settings_pack::enable_upnp, false);
        sp.set_bool(lt::settings_pack::enable_natpmp, false);
        auto seeder = std::make_unique<lt::session>(lt::session_params{sp});

        lt::add_torrent_params atp;
        atp.ti = ti_;
        atp.save_path = (dir_ / "seed").string();
        // Started at once: a paused torrent refuses the engine's connection,
        // and libtorrent retries a refused peer only after a minute.
        atp.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
        auto handle = seeder->add_torrent(std::move(atp));
        wait_for([&] { return handle.status().state == lt::torrent_status::seeding; });
        return seeder;
    }

    // The seeder as the one peer, no trackers.
    std::string magnet(const lt::session& seeder) const {
        auto const& v1 = ti_->info_hashes().v1;
        return "magnet:?xt=urn:btih:"
            + lt::aux::to_hex({v1.data(), static_cast<std::ptrdiff_t>(v1.size())})
            + "&dn=" + kFolder + "&x.pe=127.0.0.1:" + std::to_string(seeder.listen_port());
    }

    // Adds the torrent and waits for its files.
    TorrentId add(SeekServeEngine& engine, const lt::session& seeder) const {
        auto added = engine.add_torrent(magnet(seeder));
        EXPECT_TRUE(added);
        if (!added) return {};
        const TorrentId id = added.value();
        EXPECT_TRUE(wait_for([&] { return status_of(engine, id).value("has_metadata", false); }))
            << "no metadata from the seeder";
        return id;
    }

    // The index the engine lists `name` under, or -1.
    static FileIndex index_of(SeekServeEngine& engine, const TorrentId& id,
                              const std::string& name) {
        auto files = engine.list_files(id);
        if (!files) return -1;
        for (const auto& file : files.value()) {
            if (fs::path(file.path).filename() == name) return file.index;
        }
        return -1;
    }

    std::string seeded(const std::string& name) const {
        return read_file(dir_ / "seed" / kFolder / name);
    }

    // What the engine has of `name` on disk; empty if it has no such file.
    std::string downloaded(const std::string& name) const {
        return read_file(dir_ / "engine" / kFolder / name);
    }

    // How many of the first `pieces` piece-long stretches of `name` the
    // engine has on disk as the seeder has them.
    int stretches_there(const std::string& name, int pieces) const {
        const auto mine = downloaded(name);
        const auto theirs = seeded(name);
        int there = 0;
        for (int i = 0; i < pieces; ++i) {
            const auto from = static_cast<std::size_t>(i) * kPiece;
            if (from + kPiece > mine.size() || from + kPiece > theirs.size()) break;
            if (mine.compare(from, kPiece, theirs, from, kPiece) == 0) ++there;
        }
        return there;
    }

    fs::path dir_;
    std::shared_ptr<lt::torrent_info const> ti_;
    // The same torrent as a .torrent file would hold it.
    std::vector<char> torrent_file_;
};

#ifdef SEEKSERVE_PENDING_WRITE_TEST
// These cases link a test copy of the mmap backend. Piece 288 (or 36
// with larger pieces) overlaps the ends of E02 and the start of E03.
class DelayedWrite : public MultiFileTorrent {
protected:
    enum class Scenario { switch_to_background, all_files, active_reader, disk_full };

    void keep_background_active() {
        // Keep another file downloading while the player reads a
        // multi-block piece. Completing the torrent releases files.
        const auto data = content_of(12 * 1024 * 1024 + 99, 4);
        std::ofstream((dir_ / "seed" / kFolder / kE03).string(), std::ios::binary)
            .write(data.data(), static_cast<std::streamsize>(data.size()));
        make_torrent(8 * kPiece);
    }

    void check(Scenario scenario) {
        const bool active = scenario == Scenario::active_reader || scenario == Scenario::disk_full;
        const int length = active ? 8 * kPiece : kPiece;
        if (active) keep_background_active();

        LoopbackSocks5 proxy;
        ASSERT_NE(proxy.port(), 0);
        proxy.limit_download(kTrickle);
        auto seeder = start_seeder();
        SeekServeEngine engine(engine_config(proxy.port()));
        ASSERT_TRUE(engine.start_server());
        CompletedFiles completed(engine);
        const auto reference = seeded(kE02);
        const auto offset = size_of(kE01) + size_of(kE01Subtitles) + size_of(kE02) - 1;
        test::PendingWrite write(offset / length);
        const TorrentId id = add(engine, *seeder);
        const FileIndex e01 = index_of(engine, id, kE01);
        const FileIndex e02 = index_of(engine, id, kE02);
        const FileIndex e03 = index_of(engine, id, kE03);
        ASSERT_GE(e01, 0);
        ASSERT_GE(e02, 0);
        ASSERT_GE(e03, 0);
        if (active) {
            ASSERT_TRUE(engine.set_wanted_files(id, e02, e03));
        } else if (scenario == Scenario::switch_to_background) {
            ASSERT_TRUE(engine.set_wanted_files(id, e01, e02));
        }
        proxy.limit_download(active ? 4 * 1024 * 1024 : 0);
        ASSERT_TRUE(wait_for([&] {
            if (!write.blocked()) return false;
            const auto status = status_of(engine, id);
            if (active) return whole(wanted_file(status, e02));
            return status.value("progress", 0.0) >= 1.0 && completed.has(e01);
        })) << engine.get_status_json(id);
        if (!active) ASSERT_TRUE(engine.set_wanted_files(id, e02, -1));

        const auto last = reference.size() - 1;
        const auto first = last + 1 - 4096;
        const auto range = "bytes=" + std::to_string(first) + "-" + std::to_string(last);
        auto check_tail = [&] {
            auto url = engine.get_stream_url(id, e02);
            ASSERT_TRUE(url);
            const auto reply = test::http_get(url.value(), range);
            ASSERT_EQ(reply.substr(0, 12), "HTTP/1.1 206");
            auto body = reply.find("\r\n\r\n");
            ASSERT_NE(body, std::string::npos);
            EXPECT_TRUE(reply.substr(body + 4) == reference.substr(first));
        };
        // A player can read the verified data from the store buffer
        // immediately, before the physical file is usable.
        check_tail();
        EXPECT_TRUE(write.blocked());
        EXPECT_FALSE(completed.has(e02));
        const auto during = status_of(engine, id);
        EXPECT_FALSE(during.at("offline_ready").get<bool>());
        EXPECT_GT(during.at("piece_reads").get<int>(), 0);
        EXPECT_EQ(during.at("disk_reads"), 0);
        EXPECT_TRUE(downloaded(kE02) != reference);

        if (scenario == Scenario::disk_full) {
            // Queue two changes before the stalled write returns ENOSPC.
            // E03 must leave the set, and E02 must stay unavailable offline.
            ASSERT_TRUE(engine.set_wanted_files(id, e01, e02));
            ASSERT_TRUE(engine.set_wanted_files(id, e02, -1));
            ASSERT_TRUE(wanted_file(status_of(engine, id), e03).is_object());
            ASSERT_TRUE(write.fail_with_no_space());
            ASSERT_TRUE(wait_for([&] { return wanted_file(status_of(engine, id), e03).is_null(); }))
                << engine.get_status_json(id);
            const auto failed = status_of(engine, id);
            EXPECT_EQ(failed.at("selected_file"), e02);
            EXPECT_FALSE(completed.has(e02));
            EXPECT_FALSE(failed.at("offline_ready").get<bool>());
            EXPECT_TRUE(downloaded(kE02) != reference);
            return;
        }

        write.release();
        ASSERT_TRUE(wait_for([&] { return completed.has(e02); })) << engine.get_status_json(id);
        EXPECT_TRUE(status_of(engine, id).at("offline_ready").get<bool>());
        EXPECT_TRUE(downloaded(kE02) == reference);
        ASSERT_TRUE(engine.set_wanted_files(id, e01, -1));
        ASSERT_TRUE(engine.set_wanted_files(id, e02, -1));
        check_tail();
        const auto after = status_of(engine, id);
        EXPECT_EQ(after.at("piece_reads"), 0);
        EXPECT_GT(after.at("disk_reads").get<int>(), 0);
    }
};

TEST_F(DelayedWrite, SwitchingFilesReadsVerifiedBytesBeforeOfflineReady) {
    check(Scenario::switch_to_background);
}

TEST_F(DelayedWrite, ASeedRetainsItsOutstandingWrites) {
    check(Scenario::all_files);
}

TEST_F(DelayedWrite, OtherBlocksCanStillBeReadWhileTheFileCompletes) {
    check(Scenario::active_reader);
}

TEST_F(DelayedWrite, AFullDiskLeavesTheFileIncompleteAndAppliesTheLastSelection) {
    check(Scenario::disk_full);
}

TEST_F(DelayedWrite, ShutdownStoresTheLastOfTwoQueuedFileSelections) {
    keep_background_active();
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.session.resume_data = true;
    const auto offset = size_of(kE01) + size_of(kE01Subtitles) + size_of(kE02) - 1;
    test::PendingWrite write(offset / (8 * kPiece));
    TorrentId id;
    {
        SeekServeEngine engine(config);
        id = add(engine, *seeder);
        const auto e01 = index_of(engine, id, kE01);
        const auto e02 = index_of(engine, id, kE02);
        const auto e03 = index_of(engine, id, kE03);
        ASSERT_TRUE(engine.set_wanted_files(id, e02, e03));
        proxy.limit_download(4 * 1024 * 1024);
        ASSERT_TRUE(wait_for([&] {
            return write.blocked() && whole(wanted_file(status_of(engine, id), e02));
        })) << engine.get_status_json(id);
        ASSERT_TRUE(engine.set_wanted_files(id, e01, e02));
        ASSERT_TRUE(engine.set_wanted_files(id, e02, -1));
        ASSERT_TRUE(wanted_file(status_of(engine, id), e03).is_object());
        // The outstanding priority job can only finish once shutdown
        // queues its disk flush. Its callback will post the next selection.
        write.release_after_flush();
    }
    ASSERT_TRUE(write.saw_flush());
    OfflineCacheManager reader(config.cache);
    const auto saved = reader.load_resume_data(id);
    ASSERT_FALSE(saved.empty());
    lt::error_code ec;
    const auto params = lt::read_resume_data(saved, ec);
    ASSERT_FALSE(ec) << ec.message();
    const std::vector<lt::download_priority_t> expected{
        lt::dont_download, lt::default_priority, lt::default_priority, lt::dont_download};
    EXPECT_EQ(params.file_priorities, expected);
}
#endif

TEST_F(MultiFileTorrent, EachFileSharesAPieceWithTheNext) {
    const auto& layout = ti_->layout();
    ASSERT_EQ(layout.num_files(), static_cast<int>(std::size(kPack)));
    for (lt::file_index_t i{0}; static_cast<int>(i) < layout.num_files(); ++i) {
        auto const& expected = kPack[static_cast<int>(i)];
        EXPECT_EQ(fs::path(layout.file_path(i)).filename(), expected.name);
        EXPECT_EQ(layout.file_size(i), expected.size);
        if (static_cast<int>(i) > 0) {
            EXPECT_NE(layout.file_offset(i) % kPiece, 0) << expected.name;
        }
    }
}

// The file selected downloads, with the subtitles next to it, and nothing
// else.
TEST_F(MultiFileTorrent, ASelectedFileDownloadsAloneWithTheSubtitles) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex subtitles = index_of(engine, id, kE01Subtitles);
    const FileIndex e02 = index_of(engine, id, kE02);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e01, 0);
    ASSERT_GE(subtitles, 0);
    ASSERT_GE(e02, 0);
    ASSERT_GE(e03, 0);

    ASSERT_TRUE(engine.select_file(id, e01));
    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e01) && completed.has(subtitles); }))
        << engine.get_status_json(id);
    ASSERT_TRUE(wait_for([&] { return finished(engine, id); })) << engine.get_status_json(id);

    const auto status = status_of(engine, id);
    EXPECT_EQ(status["selected_file"], e01);
    EXPECT_EQ(status["offline_ready"], true);
    EXPECT_EQ(downloaded(kE01), seeded(kE01));
    EXPECT_EQ(downloaded(kE01Subtitles), seeded(kE01Subtitles));
    // The others are not wanted: neither completes.
    EXPECT_FALSE(completed.has(e02));
    EXPECT_FALSE(completed.has(e03));
    EXPECT_NE(downloaded(kE02), seeded(kE02));
    EXPECT_NE(downloaded(kE03), seeded(kE03));
}

// Nothing applied max_storage_bytes: the oldest entries leave the cache when
// a file completes. The files stay on the disk.
TEST_F(MultiFileTorrent, TheQuotaOfTheCacheIsApplied) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.session.close_redundant_connections = false;
    config.cache.max_storage_bytes = 600 * 1024;  // either episode, not both
    SeekServeEngine engine(config);
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e03, 0);

    ASSERT_TRUE(engine.select_file(id, e01));
    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e01) && finished(engine, id); }))
        << engine.get_status_json(id);
    OfflineCacheManager cache(config.cache);
    EXPECT_TRUE(cache.is_offline_ready(id, e01));

    std::this_thread::sleep_for(std::chrono::milliseconds(1100));  // the cache counts seconds
    ASSERT_TRUE(engine.select_file(id, e03));
    ASSERT_TRUE(wait_for([&] { return completed.has(e03); }, std::chrono::seconds(60)))
        << engine.get_status_json(id);
    EXPECT_FALSE(cache.is_offline_ready(id, e01));
    EXPECT_TRUE(cache.is_offline_ready(id, e03));
    EXPECT_EQ(downloaded(kE01), seeded(kE01));
}

// The status says, for each file the torrent wants, how big it is, how much
// of it is there and whether it is whole (app WORK-29, phase P4, step P4-02).
// `progress` counts the wanted pieces of the whole torrent: with two wanted
// files, as P4 will have, it is no file's own number.
TEST_F(MultiFileTorrent, TheStatusSaysWhatEachWantedFileHas) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex subtitles = index_of(engine, id, kE01Subtitles);
    const FileIndex e02 = index_of(engine, id, kE02);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e01, 0);
    ASSERT_GE(subtitles, 0);
    ASSERT_GE(e02, 0);
    ASSERT_GE(e03, 0);

    // Until a file is selected every file is wanted: the four of them.
    {
        const auto status = status_of(engine, id);
        ASSERT_TRUE(status.contains("files")) << status.dump();
        EXPECT_EQ(status["files"].size(), std::size(kPack)) << status.dump();
        for (const auto& file : kPack) {
            const auto listed = wanted_file(status, index_of(engine, id, file.name));
            ASSERT_TRUE(listed.is_object()) << file.name;
            EXPECT_EQ(listed["size"], file.size) << file.name;
        }
    }

    ASSERT_TRUE(engine.select_file(id, e02));
    ASSERT_TRUE(wait_for([&] { return bytes_of(wanted_file(status_of(engine, id), e02)) > 0; }))
        << engine.get_status_json(id);
    {
        // Still slow: the file is far from whole.
        const auto status = status_of(engine, id);
        const auto video = wanted_file(status, e02);
        EXPECT_LT(bytes_of(video), size_of(kE02)) << status.dump();
        EXPECT_FALSE(whole(video)) << status.dump();
        // The selected file and the subtitles, no other.
        EXPECT_EQ(status["files"].size(), 2u) << status.dump();
        EXPECT_TRUE(wanted_file(status, subtitles).is_object()) << status.dump();
        EXPECT_TRUE(wanted_file(status, e01).is_null()) << status.dump();
        EXPECT_TRUE(wanted_file(status, e03).is_null()) << status.dump();
    }

    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e02) && completed.has(subtitles); }))
        << engine.get_status_json(id);
    const auto status = status_of(engine, id);
    const auto video = wanted_file(status, e02);
    EXPECT_EQ(bytes_of(video), size_of(kE02)) << status.dump();
    EXPECT_TRUE(whole(video)) << status.dump();
    // The subtitles' only piece is also the last of the video before them
    // and the first of the one after: each file is told its own bytes of it.
    const auto text = wanted_file(status, subtitles);
    EXPECT_EQ(bytes_of(text), size_of(kE01Subtitles)) << status.dump();
    EXPECT_TRUE(whole(text)) << status.dump();
    EXPECT_EQ(status["files"].size(), 2u) << status.dump();
}

// With every wanted piece there, libtorrent closes its connections to the
// seeds (close_redundant_connections, on by default) and takes a peer back
// only a minute after it let it go (min_reconnect_time). So the next file of
// a pack, selected when the one before is complete, does not start at once:
// with one seeder, as here, it waits for that minute, which this test does
// not wait for. In a swarm the peers that are not seeds stay and the
// trackers may give others; how long the app's queue waits between two files
// of a pack was never measured on a phone (app BUG-198).
// To be looked at in P4, where the next file of a pack may start while a
// player holds the torrent (app DEC-246).
TEST_F(MultiFileTorrent, WithEveryWantedPieceThereTheSeederIsLetGo) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e03, 0);

    ASSERT_TRUE(engine.select_file(id, e01));
    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e01) && finished(engine, id); }))
        << engine.get_status_json(id);
    ASSERT_TRUE(wait_for([&] { return peers_of(engine, id) == 0; }))
        << engine.get_status_json(id);

    ASSERT_TRUE(engine.select_file(id, e03));
    std::this_thread::sleep_for(std::chrono::seconds(3));
    EXPECT_EQ(peers_of(engine, id), 0) << engine.get_status_json(id);
    EXPECT_FALSE(completed.has(e03));
    EXPECT_EQ(status_of(engine, id)["selected_file"], e03);
    // What the file before had stays as it was.
    EXPECT_EQ(downloaded(kE01), seeded(kE01));
}

// The same pack with the app's configuration (app BUG-198, phase P5, step
// P5-03): the seeder is kept after the file is complete, so the next file of
// the pack starts at once. The 20 seconds are the limit of this test.
TEST_F(MultiFileTorrent, SecondFileOfAPackStartsWithinSecondsWithTheAppSettings) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.session.close_redundant_connections = false;
    SeekServeEngine engine(config);
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e03, 0);

    ASSERT_TRUE(engine.select_file(id, e01));
    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e01) && finished(engine, id); }))
        << engine.get_status_json(id);

    ASSERT_TRUE(engine.select_file(id, e03));
    const auto before = bytes_of(wanted_file(status_of(engine, id), e03));
    ASSERT_LT(before, size_of(kE03)) << "the next file was whole before it was selected";
    const auto started = std::chrono::steady_clock::now();
    ASSERT_TRUE(wait_for([&] { return bytes_of(wanted_file(status_of(engine, id), e03)) > before; },
                         std::chrono::seconds(60)))
        << engine.get_status_json(id);
    const auto waited = std::chrono::duration_cast<std::chrono::seconds>(
        std::chrono::steady_clock::now() - started);
    EXPECT_LT(waited.count(), 20) << "the next file of the pack waited " << waited.count()
                                  << " s for its first byte";
}

// A player reads the selected file from the stream server while it comes,
// its last piece too, which is also the first of the next file.
TEST_F(MultiFileTorrent, TheReaderGetsTheBytesOfTheSelectedFile) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e02, 0);
    ASSERT_TRUE(engine.select_file(id, e02));
    proxy.limit_download(0);
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);

    const std::string expected = seeded(kE02);
    const auto size = expected.size();
    EXPECT_EQ(http_get_body(url.value(), "bytes=0-"), expected);
    EXPECT_EQ(http_get_body(url.value(), "bytes=" + std::to_string(size - 100) + "-"),
              expected.substr(size - 100));
}

// The first piece of a file of a pack is shared with the file before, which
// is not wanted: read while it downloads, its part of that piece is right
// (app BUG-236, DEC-657). libtorrent says a piece is complete before it is
// written to the file; the stream reads such a piece through libtorrent.
TEST_F(MultiFileTorrent, TheStartOfAFileOfAPackIsRightWhileItDownloads) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e02, 0);
    ASSERT_TRUE(engine.select_file(id, e02));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);

    const std::string expected = seeded(kE02);
    const std::size_t length = 2 * kPiece;
    EXPECT_EQ(http_get_body(url.value(), "bytes=0-" + std::to_string(length - 1)),
              expected.substr(0, length));
}

// The start of a stream with priority (app BUG-228, DEC-656): with it on,
// the player reads its file from the start and from a point far in and gets
// the right bytes, and the file then downloads to its last byte: the
// priorities come back after the start, and none is zero in between.
TEST_F(MultiFileTorrent, AStartWithPriorityGivesTheRightBytesAndTheWholeFile) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.scheduler.startup_focus_bytes = 8 * kPiece;
    config.scheduler.startup_focus_timeout = std::chrono::seconds(2);
    SeekServeEngine engine(config);
    ASSERT_TRUE(engine.start_server());
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e02, 0);
    ASSERT_TRUE(engine.select_file(id, e02));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);

    const std::string expected = seeded(kE02);
    const std::size_t length = 4 * kPiece;
    // From the start: the part of the first piece the file shares with the
    // one before is right too, read through libtorrent (app BUG-236).
    const std::size_t start = 0;
    const std::size_t far = expected.size() / 2;
    EXPECT_EQ(http_get_body(url.value(), "bytes=" + std::to_string(start) + "-" +
                                             std::to_string(start + length - 1)),
              expected.substr(start, length));
    EXPECT_EQ(http_get_body(url.value(), "bytes=" + std::to_string(far) + "-" +
                                             std::to_string(far + length - 1)),
              expected.substr(far, length));

    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e02); })) << engine.get_status_json(id);
    EXPECT_TRUE(downloaded(kE02) == seeded(kE02));
}

// What the status says of the start with priority (app BUG-228): how big the
// torrent's pieces are, and whether the start still holds the other pieces
// back, for the app's debug log.
TEST_F(MultiFileTorrent, TheStatusSaysThePieceLengthAndTheStartWithPriority) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    // 64 pieces at the trickle's 4 a second: still there after one piece.
    config.scheduler.startup_focus_bytes = 64 * kPiece;
    config.scheduler.startup_focus_timeout = std::chrono::seconds(60);
    SeekServeEngine engine(config);
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e02, 0);
    ASSERT_TRUE(engine.select_file(id, e02));
    EXPECT_EQ(status_of(engine, id).value("piece_length", 0), kPiece)
        << engine.get_status_json(id);
    EXPECT_FALSE(status_of(engine, id).value("startup_focus", true))
        << engine.get_status_json(id);

    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);
    EXPECT_EQ(http_get_body(url.value(), "bytes=0-" + std::to_string(kPiece - 1)),
              seeded(kE02).substr(0, kPiece));
    EXPECT_TRUE(status_of(engine, id).value("startup_focus", false))
        << engine.get_status_json(id);
    // And what the reads did (app BUG-238, DEC-660).
    {
        const auto status = status_of(engine, id);
        EXPECT_GE(status.value("piece_asks", 0), 1) << status.dump();
        EXPECT_GE(status.value("piece_answers", 0), 1) << status.dump();
        EXPECT_EQ(status.value("piece_errors", -1), 0) << status.dump();
        EXPECT_EQ(status.value("piece_waiting", -1), 0) << status.dump();
        EXPECT_EQ(status.value("piece_oldest_wait_ms", -1), 0) << status.dump();
        EXPECT_TRUE(status.contains("piece_repeats")) << status.dump();
        EXPECT_TRUE(status.contains("piece_late")) << status.dump();
        EXPECT_EQ(status.value("piece_last_error", std::string("?")), "") << status.dump();
        EXPECT_TRUE(status.contains("disk_reads")) << status.dump();
        EXPECT_TRUE(status.contains("read_timeouts")) << status.dump();
        EXPECT_EQ(status.value("readers_waiting_download", -1), 0) << status.dump();
        EXPECT_EQ(status.value("readers_waiting_answer", -1), 0) << status.dump();
        EXPECT_EQ(status.value("range_requests", 0), 1) << status.dump();
        EXPECT_EQ(status.value("alerts_dropped", -1), 0) << status.dump();
    }

    proxy.limit_download(0);
    EXPECT_TRUE(wait_for([&] { return !status_of(engine, id).value("startup_focus", true); }))
        << engine.get_status_json(id);
}

// While a reader waits for a piece, the status says which and where it is
// (app BUG-238, BUG-228, DEC-661): the seeder has it, its blocks add up.
TEST_F(MultiFileTorrent, TheStatusSaysThePieceAReaderWaitsFor) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e02, 0);
    ASSERT_TRUE(engine.select_file(id, e02));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);
    EXPECT_FALSE(status_of(engine, id).contains("wait_piece")) << engine.get_status_json(id);

    const std::size_t size = seeded(kE02).size();
    std::thread reader([&] {
        http_get_body(url.value(), "bytes=" + std::to_string(size - 4 * kPiece) + "-" +
                                       std::to_string(size - 1));
    });
    json waiting;
    EXPECT_TRUE(wait_for([&] {
        waiting = status_of(engine, id);
        return waiting.contains("wait_piece");
    })) << engine.get_status_json(id);
    EXPECT_GE(waiting.value("wait_piece", -1), 0) << waiting.dump();
    EXPECT_EQ(waiting.value("wait_piece_peers", -1), 1) << waiting.dump();
    const int blocks = waiting.value("wait_piece_blocks", 0);
    EXPECT_GE(blocks, 1) << waiting.dump();
    EXPECT_EQ(waiting.value("wait_piece_done", -1) + waiting.value("wait_piece_asked", -1) +
                  waiting.value("wait_piece_free", -1),
              blocks)
        << waiting.dump();
    EXPECT_TRUE(waiting.contains("wait_piece_peers_open")) << waiting.dump();
    EXPECT_TRUE(waiting.contains("wait_piece_askers")) << waiting.dump();
    EXPECT_TRUE(waiting.contains("wait_piece_slowest_kbs")) << waiting.dump();
    EXPECT_TRUE(waiting.contains("wait_piece_fastest_kbs")) << waiting.dump();
    EXPECT_TRUE(waiting.contains("wait_piece_still_ms")) << waiting.dump();

    proxy.limit_download(0);
    reader.join();
}

// A reader that waits for the same piece and gets no block of it for a while
// gets that piece asked first, again after each such while (app BUG-246,
// DEC-670): on the app's phone a reader waited 75 s for a piece a connected
// peer had, while libtorrent asked that peer for other pieces.
TEST_F(MultiFileTorrent, AReaderStuckOnAPieceGetsItAskedFirstAgainAndAgain) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    // A piece, one block here, in about 8 s: no block of it for a while.
    proxy.limit_download(kPiece / 8);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.scheduler.wait_focus_after = std::chrono::seconds(2);
    SeekServeEngine engine(config);
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e02, 0);
    ASSERT_TRUE(engine.select_file(id, e02));
    EXPECT_EQ(status_of(engine, id).value("wait_kicks", -1), 0) << engine.get_status_json(id);
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);

    const std::size_t size = seeded(kE02).size();
    std::thread reader([&] {
        http_get_body(url.value(), "bytes=" + std::to_string(size - 4 * kPiece) + "-" +
                                       std::to_string(size - 1));
    });
    EXPECT_TRUE(wait_for([&] { return status_of(engine, id).value("wait_kicks", 0) >= 1; }))
        << engine.get_status_json(id);
    EXPECT_TRUE(wait_for([&] { return status_of(engine, id).value("wait_kicks", 0) >= 2; }))
        << engine.get_status_json(id);

    proxy.limit_download(0);
    reader.join();
}

// While the film waits for a passenger, a passenger read that finds nothing
// asks for its pieces (app BUG-831, DEC-1080): on the app's phone the piece a
// listener waited for came 134 s later, asked by nobody. Here a piece takes
// about 8 s, and the file's last one comes first; the player's position and
// requests stay as they were.
TEST_F(MultiFileTorrent, APassengerThatNeedsBytesGetsThemAskedWithoutMovingThePlayer) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kPiece / 8);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.scheduler.listener_need_pieces = 1;
    config.scheduler.listener_need_deadline = std::chrono::milliseconds(0);
    SeekServeEngine engine(config);
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e02, 0);
    ASSERT_TRUE(engine.select_file(id, e02));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);
    const auto before = status_of(engine, id);
    EXPECT_EQ(before.value("listener_needs", -1), 0) << before.dump();

    const std::size_t size = seeded(kE02).size();
    const std::string passenger = url.value() + "&role=listener&need=1";
    const std::string last = "bytes=" + std::to_string(size - 100) + "-" + std::to_string(size - 1);
    ASSERT_EQ(http_status(passenger, last), 503) << "the end of the file came too soon";
    EXPECT_TRUE(wait_for([&] { return status_of(engine, id).value("listener_needs", 0) >= 1; }))
        << engine.get_status_json(id);
    // The four pieces already asked of the one seeder come first, eight
    // seconds each here: 43 seconds when the end is not among them. The whole
    // file would take over half an hour.
    EXPECT_TRUE(wait_for([&] { return http_status(passenger, last) == 206; },
                         std::chrono::seconds(60)))
        << engine.get_status_json(id);

    const auto after = status_of(engine, id);
    EXPECT_EQ(after.value("playhead_piece", -1), before.value("playhead_piece", -2))
        << after.dump();
    EXPECT_EQ(after.value("range_requests", -1), before.value("range_requests", -2))
        << after.dump();
    proxy.limit_download(0);
}

// Without need=1 a passenger stays a passenger: nothing asked (app DEC-925).
TEST_F(MultiFileTorrent, APassengerWithoutNeedAsksNothing) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kPiece / 8);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.scheduler.listener_need_pieces = 1;
    SeekServeEngine engine(config);
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e02, 0);
    ASSERT_TRUE(engine.select_file(id, e02));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);

    const std::size_t size = seeded(kE02).size();
    const std::string last = "bytes=" + std::to_string(size - 100) + "-" + std::to_string(size - 1);
    ASSERT_EQ(http_status(url.value() + "&role=listener", last), 503);
    std::this_thread::sleep_for(std::chrono::milliseconds(500));
    EXPECT_EQ(status_of(engine, id).value("listener_needs", -1), 0) << engine.get_status_json(id);
    proxy.limit_download(0);
}

// select_file is one selection: selecting another file takes the first one
// out, and what it had stays where it was. A torrent that wants two files,
// one for the player and one that downloads behind it, asks for them with
// set_wanted_files (below; app DEC-42, DEC-246).
TEST_F(MultiFileTorrent, SelectingAnotherFileStopsTheFirst) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    // Slow enough to act while the big file is still far from its end.
    proxy.limit_download(128 * 1024);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e02, 0);

    ASSERT_TRUE(engine.select_file(id, e02));
    ASSERT_TRUE(wait_for([&] { return status_of(engine, id).value("progress", 0.0) >= 0.05; }))
        << engine.get_status_json(id);
    ASSERT_LT(status_of(engine, id).value("progress", 0.0), 0.5) << "too fast to act in time";

    ASSERT_TRUE(engine.select_file(id, e01));
    ASSERT_TRUE(wait_for([&] { return completed.has(e01); }, std::chrono::seconds(40)))
        << engine.get_status_json(id);
    // Every wanted piece is there: the big file is not among the wanted.
    ASSERT_TRUE(wait_for([&] { return finished(engine, id); })) << engine.get_status_json(id);
    EXPECT_EQ(status_of(engine, id)["selected_file"], e01);
    EXPECT_EQ(downloaded(kE01), seeded(kE01));

    // And it stays so: nothing of it comes any more.
    std::this_thread::sleep_for(std::chrono::seconds(2));
    EXPECT_TRUE(finished(engine, id)) << engine.get_status_json(id);
    EXPECT_FALSE(completed.has(e02));
    EXPECT_NE(downloaded(kE02), seeded(kE02));
}

// What a restart keeps (resume data, app WORK-29 wave P2b): libtorrent saves
// the priorities of the files, so the torrent comes back wanting the file
// selected before and no other; the engine's own selection is not kept.
TEST_F(MultiFileTorrent, ResumeDataKeepsTheFilePrioritiesNotTheSelection) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.session.resume_data = true;

    TorrentId id;
    FileIndex e01 = -1;
    FileIndex subtitles = -1;
    FileIndex e02 = -1;
    FileIndex e03 = -1;
    {
        SeekServeEngine engine(config);
        CompletedFiles completed(engine);
        id = add(engine, *seeder);
        e01 = index_of(engine, id, kE01);
        subtitles = index_of(engine, id, kE01Subtitles);
        e02 = index_of(engine, id, kE02);
        e03 = index_of(engine, id, kE03);
        ASSERT_GE(e01, 0);
        ASSERT_TRUE(engine.select_file(id, e01));
        proxy.limit_download(0);
        ASSERT_TRUE(wait_for([&] { return completed.has(e01) && completed.has(subtitles); }))
            << engine.get_status_json(id);
        // The engine's destructor writes the last resume data.
    }

    std::vector<char> stored;
    {
        OfflineCacheManager reader(config.cache);
        stored = reader.load_resume_data(id);
    }
    ASSERT_FALSE(stored.empty());
    lt::error_code ec;
    auto params = lt::read_resume_data(stored, ec);
    ASSERT_FALSE(ec) << ec.message();
    ASSERT_EQ(params.file_priorities.size(), std::size(kPack));
    auto priority = [&](FileIndex fi) {
        return params.file_priorities[static_cast<std::size_t>(fi)];
    };
    EXPECT_EQ(priority(e01), lt::default_priority);
    EXPECT_EQ(priority(subtitles), lt::default_priority);
    EXPECT_EQ(priority(e02), lt::dont_download);
    EXPECT_EQ(priority(e03), lt::dont_download);

    SeekServeEngine restored(config);
    ASSERT_TRUE(wait_for([&] { return status_of(restored, id).value("has_metadata", false); }))
        << restored.get_status_json(id);
    auto status = status_of(restored, id);
    EXPECT_EQ(status.value("paused", false), true);
    EXPECT_TRUE(status["selected_file"].is_null()) << status.dump();

    // The files of the status go by those priorities, not by the selection:
    // paused and with no file selected, it still says what the torrent has.
    ASSERT_TRUE(wait_for([&] { return whole(wanted_file(status_of(restored, id), e01)); }))
        << restored.get_status_json(id);
    status = status_of(restored, id);
    EXPECT_EQ(bytes_of(wanted_file(status, e01)), size_of(kE01)) << status.dump();
    EXPECT_TRUE(whole(wanted_file(status, subtitles))) << status.dump();
    EXPECT_TRUE(wanted_file(status, e02).is_null()) << status.dump();
    EXPECT_TRUE(wanted_file(status, e03).is_null()) << status.dump();
}

// A file deleted behind the engine (the app frees space) is not whole any
// more, and the status says so: "complete" goes by the pieces libtorrent has
// now. "offline_ready", the older flag of the selected file, is the cache's
// note that the file completed once: nothing takes it back, and it still
// says ready.
TEST_F(MultiFileTorrent, AFileThatWentIsNotWholeAnyMore) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.session.resume_data = true;

    TorrentId id;
    FileIndex e01 = -1;
    {
        SeekServeEngine engine(config);
        CompletedFiles completed(engine);
        id = add(engine, *seeder);
        e01 = index_of(engine, id, kE01);
        ASSERT_GE(e01, 0);
        ASSERT_TRUE(engine.select_file(id, e01));
        proxy.limit_download(0);
        ASSERT_TRUE(wait_for([&] { return completed.has(e01); })) << engine.get_status_json(id);
        ASSERT_TRUE(whole(wanted_file(status_of(engine, id), e01))) << engine.get_status_json(id);
    }
    // Nobody to take it from again.
    seeder.reset();
    fs::remove(dir_ / "engine" / kFolder / kE01);

    SeekServeEngine restored(config);
    ASSERT_TRUE(wait_for([&] { return status_of(restored, id).value("has_metadata", false); }))
        << restored.get_status_json(id);
    ASSERT_TRUE(restored.select_file(id, e01));
    ASSERT_TRUE(restored.start_torrent(id));
    // libtorrent sees the file is gone and checks what is there.
    ASSERT_TRUE(wait_for([&] {
        const auto status = status_of(restored, id);
        const int state = status.value("state", 0);
        return state != static_cast<int>(lt::torrent_status::checking_files) &&
               state != static_cast<int>(lt::torrent_status::checking_resume_data) &&
               status.value("progress", 1.0) < 1.0;
    })) << restored.get_status_json(id);

    const auto status = status_of(restored, id);
    const auto video = wanted_file(status, e01);
    ASSERT_TRUE(video.is_object()) << status.dump();
    EXPECT_EQ(video["size"], size_of(kE01)) << status.dump();
    EXPECT_EQ(bytes_of(video), 0) << status.dump();
    EXPECT_FALSE(whole(video)) << status.dump();
    EXPECT_EQ(status["offline_ready"], true) << status.dump();
}

// App BUG-202: a file deleted while the engine has its torrent stays whole
// for libtorrent, which keeps the pieces it had in memory, and the app took
// the empty file for a finished download. Asked to check the torrent again,
// the engine finds the file gone and downloads it again. The check lets every
// peer go, and libtorrent takes one back only after min_reconnect_time: here
// a second, with the app's other choice (the seeder kept when a file is
// whole, app BUG-198), so the test waits for the check and not for that.
TEST_F(MultiFileTorrent, AFileDeletedWhileTheEngineRunsComesAgainAfterARecheck) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.session.close_redundant_connections = false;
    config.session.min_reconnect_time = std::chrono::seconds(1);
    SeekServeEngine engine(config);
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e03, 0);
    ASSERT_TRUE(engine.select_file(id, e03));
    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e03); })) << engine.get_status_json(id);

    // The queue moves on to another file of the pack, and the user deletes
    // the one that came: libtorrent still says it whole.
    proxy.limit_download(kTrickle);
    ASSERT_TRUE(engine.select_file(id, e01));
    fs::remove(dir_ / "engine" / kFolder / kE03);
    ASSERT_TRUE(engine.select_file(id, e03));
    ASSERT_TRUE(wait_for([&] { return whole(wanted_file(status_of(engine, id), e03)); }))
        << engine.get_status_json(id);

    ASSERT_TRUE(engine.recheck_torrent(id));
    ASSERT_TRUE(wait_for([&] {
        const auto status = status_of(engine, id);
        const int state = status.value("state", 0);
        return state != static_cast<int>(lt::torrent_status::checking_files) &&
               state != static_cast<int>(lt::torrent_status::checking_resume_data) &&
               !whole(wanted_file(status, e03));
    })) << engine.get_status_json(id);

    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return downloaded(kE03) == seeded(kE03); }))
        << engine.get_status_json(id);
    EXPECT_TRUE(wait_for([&] { return whole(wanted_file(status_of(engine, id), e03)); }))
        << engine.get_status_json(id);
}

// App BUG-202, the order of the owner's phone test (app P6-04): a file whose
// part of a shared piece went to its own file is deleted while the queue
// downloads another file, and checked again; that file comes, then the deleted
// one is wanted again. The check moves the deleted file to the part file,
// which holds only the other file's part of the shared piece: libtorrent's
// copy out of it reached the end of the part file, and the torrent went into
// error, paused, with no peer (seekserve's patch to libtorrent,
// patches/libtorrent). Not every run made that slot the last one, so the test
// failed about one run in two before the patch.
TEST_F(MultiFileTorrent, AfterARecheckTheDeletedFileComesAgainAfterTheNext) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.session.close_redundant_connections = false;
    config.session.min_reconnect_time = std::chrono::seconds(1);
    SeekServeEngine engine(config);
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e03, 0);
    ASSERT_TRUE(engine.select_file(id, e03));
    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e03); })) << engine.get_status_json(id);

    proxy.limit_download(kTrickle);
    ASSERT_TRUE(engine.select_file(id, e01));
    std::this_thread::sleep_for(std::chrono::seconds(1));
    fs::remove(dir_ / "engine" / kFolder / kE03);
    ASSERT_TRUE(engine.recheck_torrent(id));
    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e01); })) << engine.get_status_json(id);

    ASSERT_TRUE(engine.select_file(id, e03));
    EXPECT_TRUE(wait_for([&] { return downloaded(kE03) == seeded(kE03); }))
        << engine.get_status_json(id);
    EXPECT_TRUE(wait_for([&] { return whole(wanted_file(status_of(engine, id), e03)); }))
        << engine.get_status_json(id);
}

// libtorrent puts a torrent into error, and pauses it, when it cannot write a
// file: here a folder takes the file's place. Nothing said so, and the app saw
// a download with no data (app BUG-202, after the phone test P6-04; app
// DEC-323). The status says it under its own key: "error" already means a
// torrent the engine does not have.
TEST_F(MultiFileTorrent, TheStatusSaysLibtorrentsError) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));

    fs::create_directories(dir_ / "engine" / kFolder / kE03);
    const TorrentId id = add(engine, *seeder);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e03, 0);
    ASSERT_TRUE(engine.select_file(id, e03));
    ASSERT_TRUE(wait_for([&] { return status_of(engine, id).contains("torrent_error"); }))
        << engine.get_status_json(id);

    const auto status = status_of(engine, id);
    const auto& error = status["torrent_error"];
    EXPECT_FALSE(error.value("message", std::string()).empty()) << status.dump();
    EXPECT_EQ(error.value("file", -1), e03) << status.dump();
    EXPECT_TRUE(status.value("paused", false)) << status.dump();
    EXPECT_FALSE(status.contains("error")) << status.dump();
}

// A torrent in error stays in error through a plain resume: libtorrent wants
// clear_error first. The app's queue starts a download again after a stall,
// so starting it is trying again (app DEC-323).
TEST_F(MultiFileTorrent, StartingATorrentInErrorTriesAgain) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    auto seeder = start_seeder();
    // The recheck lets the seeder go; with the app's settings it comes back
    // after min_reconnect_time, a second here.
    auto config = engine_config(proxy.port());
    config.session.close_redundant_connections = false;
    config.session.min_reconnect_time = std::chrono::seconds(1);
    SeekServeEngine engine(config);

    fs::create_directories(dir_ / "engine" / kFolder / kE03);
    const TorrentId id = add(engine, *seeder);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e03, 0);
    ASSERT_TRUE(engine.select_file(id, e03));
    ASSERT_TRUE(wait_for([&] { return status_of(engine, id).contains("torrent_error"); }))
        << engine.get_status_json(id);

    fs::remove(dir_ / "engine" / kFolder / kE03);
    ASSERT_FALSE(fs::exists(dir_ / "engine" / kFolder / kE03));
    ASSERT_TRUE(engine.start_torrent(id));
    EXPECT_TRUE(wait_for([&] { return downloaded(kE03) == seeded(kE03); }))
        << engine.get_status_json(id);
    EXPECT_FALSE(status_of(engine, id).contains("torrent_error")) << engine.get_status_json(id);
}

// The same through the queue's own way in (resume_torrent, auto managed).
TEST_F(MultiFileTorrent, ResumingATorrentInErrorTriesAgain) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    auto seeder = start_seeder();
    // The recheck lets the seeder go; with the app's settings it comes back
    // after min_reconnect_time, a second here.
    auto config = engine_config(proxy.port());
    config.session.close_redundant_connections = false;
    config.session.min_reconnect_time = std::chrono::seconds(1);
    SeekServeEngine engine(config);

    fs::create_directories(dir_ / "engine" / kFolder / kE03);
    const TorrentId id = add(engine, *seeder);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e03, 0);
    ASSERT_TRUE(engine.select_file(id, e03));
    ASSERT_TRUE(wait_for([&] { return status_of(engine, id).contains("torrent_error"); }))
        << engine.get_status_json(id);

    fs::remove(dir_ / "engine" / kFolder / kE03);
    ASSERT_FALSE(fs::exists(dir_ / "engine" / kFolder / kE03));
    ASSERT_TRUE(engine.resume_torrent(id));
    EXPECT_TRUE(wait_for([&] { return downloaded(kE03) == seeded(kE03); }))
        << engine.get_status_json(id);
    EXPECT_FALSE(status_of(engine, id).contains("torrent_error")) << engine.get_status_json(id);
}

// A pack may want two files at once (app WORK-29, phase P4, step P4-03; app
// DEC-42): the one a player reads and the one that downloads behind it. Both
// come, each whole, the piece they share too, and nothing else does.
TEST_F(MultiFileTorrent, TheFileBehindThePlayerDownloadsToo) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex subtitles = index_of(engine, id, kE01Subtitles);
    const FileIndex e02 = index_of(engine, id, kE02);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e01, 0);
    ASSERT_GE(subtitles, 0);
    ASSERT_GE(e02, 0);
    ASSERT_GE(e03, 0);

    ASSERT_TRUE(engine.set_wanted_files(id, e02, e03));
    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e02) && completed.has(e03); }))
        << engine.get_status_json(id);
    // Finished, not seeding: the first episode is not wanted.
    ASSERT_TRUE(wait_for([&] { return finished(engine, id); })) << engine.get_status_json(id);

    const auto status = status_of(engine, id);
    // The file a player reads is the selected one, as select_file makes it.
    EXPECT_EQ(status["selected_file"], e02) << status.dump();
    EXPECT_EQ(role_of(wanted_file(status, e02)), "reader") << status.dump();
    EXPECT_EQ(role_of(wanted_file(status, e03)), "background") << status.dump();
    EXPECT_EQ(role_of(wanted_file(status, subtitles)), "") << status.dump();
    EXPECT_TRUE(whole(wanted_file(status, e02))) << status.dump();
    EXPECT_TRUE(whole(wanted_file(status, e03))) << status.dump();
    EXPECT_TRUE(wanted_file(status, e01).is_null()) << status.dump();
    EXPECT_TRUE(downloaded(kE02) == seeded(kE02));
    EXPECT_TRUE(downloaded(kE03) == seeded(kE03));
    EXPECT_FALSE(completed.has(e01));
    EXPECT_FALSE(downloaded(kE01) == seeded(kE01));
}

// The video first (app DEC-246): while the file a player reads is not whole,
// the one behind it gets what is left, which with one seeder is next to
// nothing; once the reader's file is whole it goes on by itself, with no
// other call.
TEST_F(MultiFileTorrent, ThePlayersFileComesFirst) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(256 * 1024);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e02, 0);

    // The small one in the player, the big one behind it.
    ASSERT_TRUE(engine.set_wanted_files(id, e01, e02));
    ASSERT_TRUE(wait_for([&] { return completed.has(e01); })) << engine.get_status_json(id);
    {
        const auto status = status_of(engine, id);
        EXPECT_LT(bytes_of(wanted_file(status, e02)), size_of(kE02) / 4) << status.dump();
        EXPECT_FALSE(whole(wanted_file(status, e02))) << status.dump();
        EXPECT_LT(status.value("progress", 1.0), 1.0) << status.dump();
    }

    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e02); })) << engine.get_status_json(id);
    ASSERT_TRUE(wait_for([&] { return finished(engine, id); })) << engine.get_status_json(id);
    EXPECT_TRUE(downloaded(kE02) == seeded(kE02));
}

// The player is not disturbed when the queue moves on: the file behind the
// reader changes, and the stream the player holds goes on to its last byte.
TEST_F(MultiFileTorrent, TheReaderKeepsItsStreamWhenTheFileBehindItChanges) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(256 * 1024);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    ASSERT_TRUE(engine.start_server());
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e02 = index_of(engine, id, kE02);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e02, 0);
    ASSERT_GE(e03, 0);

    ASSERT_TRUE(engine.set_wanted_files(id, e02, e01));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);

    std::string body;
    std::thread player([&] { body = http_get_body(url.value(), "bytes=0-"); });
    // Under way, and far from its end.
    const bool under_way = wait_for([&] {
        return bytes_of(wanted_file(status_of(engine, id), e02)) > size_of(kE02) / 10;
    });
    const bool early = bytes_of(wanted_file(status_of(engine, id), e02)) < size_of(kE02) / 2;
    const bool changed = static_cast<bool>(engine.set_wanted_files(id, e02, e03));
    proxy.limit_download(0);
    player.join();
    ASSERT_TRUE(under_way) << engine.get_status_json(id);
    ASSERT_TRUE(early) << "too fast to act in time";
    ASSERT_TRUE(changed);

    const std::string expected = seeded(kE02);
    EXPECT_EQ(body.size(), expected.size());
    EXPECT_TRUE(body == expected);

    ASSERT_TRUE(wait_for([&] { return completed.has(e03); })) << engine.get_status_json(id);
    const auto status = status_of(engine, id);
    EXPECT_EQ(status["selected_file"], e02) << status.dump();
    EXPECT_EQ(role_of(wanted_file(status, e03)), "background") << status.dump();
    EXPECT_TRUE(wanted_file(status, e01).is_null()) << status.dump();
    EXPECT_FALSE(completed.has(e01));
}

// The player closes: its file is not wanted any more, not even the pieces
// its deadlines were waiting for, nobody serves it, and the file behind it
// goes on to its end, the piece it shares with the reader's file included.
TEST_F(MultiFileTorrent, WhenThePlayerLeavesItsFileStops) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    // Deadlines far ahead of what the trickle brings: a hundred pieces wait
    // for theirs when the player leaves.
    config.scheduler.lookahead_pieces = 100;
    config.scheduler.deadline_budget = 120;
    SeekServeEngine engine(config);
    ASSERT_TRUE(engine.start_server());
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e02, 0);
    ASSERT_GE(e03, 0);

    ASSERT_TRUE(engine.set_wanted_files(id, e02, e03));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);
    ASSERT_TRUE(wait_for([&] { return status_of(engine, id).value("active_deadlines", 0) >= 90; }))
        << engine.get_status_json(id);

    ASSERT_TRUE(engine.set_wanted_files(id, -1, e03));
    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e03); })) << engine.get_status_json(id);
    ASSERT_TRUE(wait_for([&] { return finished(engine, id); })) << engine.get_status_json(id);
    // And it stays so: nothing of the reader's file comes any more.
    std::this_thread::sleep_for(std::chrono::seconds(2));

    const auto status = status_of(engine, id);
    EXPECT_TRUE(finished(engine, id)) << status.dump();
    EXPECT_EQ(status["selected_file"], e03) << status.dump();
    EXPECT_EQ(role_of(wanted_file(status, e03)), "background") << status.dump();
    EXPECT_TRUE(wanted_file(status, e02).is_null()) << status.dump();
    EXPECT_FALSE(status.contains("active_deadlines")) << status.dump();
    EXPECT_TRUE(downloaded(kE03) == seeded(kE03));
    EXPECT_FALSE(completed.has(e02));
    // Of the hundred pieces with a deadline, only what was on its way.
    EXPECT_LT(stretches_there(kE02, 100), 60);
    EXPECT_EQ(http_status(url.value(), "bytes=0-99"), 404);
}

// When the player leaves, what it asked for and has not come yet is
// cancelled (app BUG-201, DEC-330): libtorrent keeps the requests a deadline
// made when the deadline goes or the file's priority drops, and on the phone
// the file left went on coming for 5 to 10 seconds after the close (app
// P5-06, P5-09). Counted by the cancels the seeder gets for the pieces of the
// file left, not by the bytes that still come: the bytes already on their
// way come anyway, and how many depends on the speed.
TEST_F(MultiFileTorrent, WhenThePlayerLeavesWhatItAskedForIsCancelled) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    // Hold one real request at the seeder so it stays cancellable even at a
    // block boundary. libtorrent cannot cancel a block already being received.
    struct HoldBlock final : lt::peer_plugin {
        int first = 0;
        int last = 0;
        lt::peer_request block{};
        std::atomic<bool> armed{false};
        std::atomic<bool> held{false};
        std::atomic<bool> cancelled{false};

        bool on_request(const lt::peer_request& r) override {
            if (!armed || held || static_cast<int>(r.piece) < first ||
                static_cast<int>(r.piece) > last) return false;
            block = r;
            held = true;
            return true;
        }

        bool on_cancel(const lt::peer_request& r) override {
            if (!held || !(block == r)) return false;
            cancelled = true;
            return true;
        }
    };
    struct SeederExtension final : lt::torrent_plugin {
        std::shared_ptr<HoldBlock> probe = std::make_shared<HoldBlock>();
        std::shared_ptr<lt::peer_plugin> new_connection(const lt::peer_connection_handle&) override {
            return probe;
        }
    };
    auto extension = std::make_shared<SeederExtension>();
    auto torrents = seeder->get_torrents();
    ASSERT_EQ(torrents.size(), 1u);
    torrents.front().add_extension([extension](const lt::torrent_handle&, lt::client_data_t) {
        return extension;
    });
    auto config = engine_config(proxy.port());
    config.session.close_redundant_connections = false;
    // Deadlines far ahead of what the trickle brings, as in the test above.
    config.scheduler.lookahead_pieces = 100;
    config.scheduler.deadline_budget = 120;
    SeekServeEngine engine(config);
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e02, 0);
    ASSERT_GE(e03, 0);
    // The pieces of the reader's file alone, none shared with another file.
    auto const& files = ti_->layout();
    const int first = static_cast<int>(
        files.map_file(lt::file_index_t{e02}, 0, 1).piece) + 1;
    const int last = static_cast<int>(
        files.map_file(lt::file_index_t{e02}, files.file_size(lt::file_index_t{e02}) - 1, 1).piece) - 1;
    ASSERT_LT(first, last);

    ASSERT_TRUE(engine.set_wanted_files(id, e02, e03));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);
    ASSERT_TRUE(wait_for([&] { return status_of(engine, id).value("active_deadlines", 0) >= 90; }))
        << engine.get_status_json(id);

    // Ignore requests made before the reader has its deadlines. Check the
    // exact piece, offset and length on the wire when the reader leaves.
    auto& probe = *extension->probe;
    probe.first = first;
    probe.last = last;
    probe.armed = true;
    ASSERT_TRUE(wait_for([&] { return probe.held.load(); })) << engine.get_status_json(id);
    ASSERT_FALSE(probe.cancelled);

    ASSERT_TRUE(engine.set_wanted_files(id, -1, e03));
    EXPECT_TRUE(wait_for([&] { return probe.cancelled.load(); }, std::chrono::seconds(3)))
        << "missing cancel for piece " << static_cast<int>(probe.block.piece)
        << " start " << probe.block.start << " length " << probe.block.length
        << ' ' << engine.get_status_json(id);
}

// The player closes on the file the queue is downloading: the file goes on
// as a download, without the stream and without the deadlines. A piece that
// keeps its deadline is asked for before any other, so the file would still
// come in the order the player wanted; without it, the pieces that had one
// are the last (libtorrent leaves them at the lowest priority).
TEST_F(MultiFileTorrent, TheReadersFileGoesOnAsADownload) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    // Deadlines far ahead of what the trickle brings.
    config.scheduler.lookahead_pieces = 100;
    config.scheduler.deadline_budget = 120;
    SeekServeEngine engine(config);
    ASSERT_TRUE(engine.start_server());
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e02, 0);

    ASSERT_TRUE(engine.set_wanted_files(id, e02, -1));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);
    ASSERT_TRUE(wait_for([&] { return status_of(engine, id).value("active_deadlines", 0) >= 90; }))
        << engine.get_status_json(id);
    EXPECT_EQ(role_of(wanted_file(status_of(engine, id), e02)), "reader");

    ASSERT_TRUE(engine.set_wanted_files(id, -1, e02));
    {
        const auto status = status_of(engine, id);
        EXPECT_EQ(status["selected_file"], e02) << status.dump();
        EXPECT_EQ(role_of(wanted_file(status, e02)), "background") << status.dump();
        EXPECT_FALSE(status.contains("active_deadlines")) << status.dump();
        EXPECT_EQ(http_status(url.value(), "bytes=0-99"), 404);
    }

    // Half of the file later, the hundred pieces that had a deadline are not
    // the ones that came: with the deadlines left there 99 or 100 of them are.
    // Without, the pieces come in a run from a place at random, and as many
    // as 78 of the hundred were seen in it.
    proxy.limit_download(512 * 1024);
    ASSERT_TRUE(wait_for([&] {
        return bytes_of(wanted_file(status_of(engine, id), e02)) >= size_of(kE02) / 2;
    })) << engine.get_status_json(id);
    EXPECT_LT(stretches_there(kE02, 100), 95) << engine.get_status_json(id);

    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e02); })) << engine.get_status_json(id);
    EXPECT_TRUE(downloaded(kE02) == seeded(kE02));
}

// select_file still means this file and no other: after it, neither of the
// two files wanted before is.
TEST_F(MultiFileTorrent, SelectingAFileStillMeansOnlyThatFile) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e02 = index_of(engine, id, kE02);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e02, 0);
    ASSERT_GE(e03, 0);

    ASSERT_TRUE(engine.set_wanted_files(id, e02, e03));
    ASSERT_TRUE(wait_for([&] {
        const auto status = status_of(engine, id);
        return role_of(wanted_file(status, e02)) == "reader" &&
               role_of(wanted_file(status, e03)) == "background";
    })) << engine.get_status_json(id);

    ASSERT_TRUE(engine.select_file(id, e01));
    proxy.limit_download(0);
    ASSERT_TRUE(wait_for([&] { return completed.has(e01); })) << engine.get_status_json(id);
    ASSERT_TRUE(wait_for([&] { return finished(engine, id); })) << engine.get_status_json(id);

    const auto status = status_of(engine, id);
    EXPECT_EQ(status["selected_file"], e01) << status.dump();
    EXPECT_EQ(role_of(wanted_file(status, e01)), "reader") << status.dump();
    EXPECT_EQ(status["files"].size(), 2u) << status.dump();
    EXPECT_TRUE(wanted_file(status, e02).is_null()) << status.dump();
    EXPECT_TRUE(wanted_file(status, e03).is_null()) << status.dump();
    EXPECT_FALSE(completed.has(e02));
    EXPECT_FALSE(completed.has(e03));
}

// A file that is not there, or a torrent that is not, or one whose files are
// not known yet, is an error that changes nothing: what was wanted stays
// wanted and the player keeps its stream.
TEST_F(MultiFileTorrent, WantedFilesThatAreNotThereChangeNothing) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    const FileIndex e03 = index_of(engine, id, kE03);
    ASSERT_GE(e02, 0);
    ASSERT_GE(e03, 0);
    ASSERT_TRUE(engine.set_wanted_files(id, e02, e03));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);

    auto no_such_torrent = engine.set_wanted_files(std::string(40, 'f'), 0, -1);
    ASSERT_FALSE(no_such_torrent);
    EXPECT_EQ(no_such_torrent.error(), make_error_code(errc::torrent_not_found));

    // A magnet nobody answers: its files are never known.
    auto bare = engine.add_torrent("magnet:?xt=urn:btih:" + std::string(40, 'a'));
    ASSERT_TRUE(bare);
    auto no_files_yet = engine.set_wanted_files(bare.value(), 0, -1);
    ASSERT_FALSE(no_files_yet);
    EXPECT_EQ(no_files_yet.error(), make_error_code(errc::metadata_not_ready));

    for (const auto& [reader, background] :
         {std::pair<FileIndex, FileIndex>{e02, 99}, {99, e03}, {-2, e03}, {e02, -2}}) {
        auto no_such_file = engine.set_wanted_files(id, reader, background);
        ASSERT_FALSE(no_such_file) << reader << ", " << background;
        EXPECT_EQ(no_such_file.error(), make_error_code(errc::file_not_found));
    }

    const auto status = status_of(engine, id);
    EXPECT_EQ(status["selected_file"], e02) << status.dump();
    ASSERT_TRUE(wait_for([&] {
        const auto now = status_of(engine, id);
        return role_of(wanted_file(now, e02)) == "reader" &&
               role_of(wanted_file(now, e03)) == "background";
    })) << engine.get_status_json(id);
    proxy.limit_download(0);
    EXPECT_EQ(http_status(url.value(), "bytes=0-99"), 206);
}

// No player survives a restart (resume data, app WORK-29 wave P2b): the file
// one was reading ahead of a download is not wanted when the torrent comes
// back, so it cannot download by itself when the queue starts the torrent
// again; the file that downloaded behind it still is.
TEST_F(MultiFileTorrent, ARestartLeavesThePlayersFileOff) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.session.resume_data = true;

    TorrentId id;
    FileIndex e01 = -1;
    FileIndex subtitles = -1;
    FileIndex e02 = -1;
    FileIndex e03 = -1;
    {
        SeekServeEngine engine(config);
        id = add(engine, *seeder);
        e01 = index_of(engine, id, kE01);
        subtitles = index_of(engine, id, kE01Subtitles);
        e02 = index_of(engine, id, kE02);
        e03 = index_of(engine, id, kE03);
        ASSERT_GE(e02, 0);
        ASSERT_GE(e03, 0);
        ASSERT_TRUE(engine.set_wanted_files(id, e02, e03));
        // Known to libtorrent, which is what the resume data keeps.
        ASSERT_TRUE(wait_for([&] {
            const auto status = status_of(engine, id);
            return status.contains("files") && status["files"].size() == 3 &&
                   role_of(wanted_file(status, e02)) == "reader";
        })) << engine.get_status_json(id);
        // The engine's destructor writes the last resume data.
    }

    std::vector<char> stored;
    {
        OfflineCacheManager reader(config.cache);
        stored = reader.load_resume_data(id);
    }
    ASSERT_FALSE(stored.empty());
    lt::error_code ec;
    auto params = lt::read_resume_data(stored, ec);
    ASSERT_FALSE(ec) << ec.message();
    ASSERT_EQ(params.file_priorities.size(), std::size(kPack));
    // On disk the reader's file is ahead of the other.
    EXPECT_EQ(params.file_priorities[static_cast<std::size_t>(e02)], lt::top_priority);
    EXPECT_EQ(params.file_priorities[static_cast<std::size_t>(e03)], lt::default_priority);

    SeekServeEngine restored(config);
    ASSERT_TRUE(wait_for([&] { return status_of(restored, id).value("has_metadata", false); }))
        << restored.get_status_json(id);
    const auto status = status_of(restored, id);
    EXPECT_EQ(status.value("paused", false), true) << status.dump();
    EXPECT_TRUE(status["selected_file"].is_null()) << status.dump();
    ASSERT_TRUE(status.contains("files")) << status.dump();
    EXPECT_TRUE(wanted_file(status, e03).is_object()) << status.dump();
    EXPECT_TRUE(wanted_file(status, subtitles).is_object()) << status.dump();
    EXPECT_TRUE(wanted_file(status, e02).is_null()) << status.dump();
    EXPECT_TRUE(wanted_file(status, e01).is_null()) << status.dump();
    // Whose file it was is the engine's own note, gone with the restart.
    EXPECT_EQ(role_of(wanted_file(status, e03)), "") << status.dump();
}

// Asking for the status of a torrent at the moment it is removed is an
// answer, never an exception (app BUG-199): the status call checked the
// handle and then asked libtorrent, which throws once the torrent is gone,
// and nothing between there and the app's service catches it. The moment is
// short: this goes round many times, with several askers.
TEST_F(MultiFileTorrent, TheStatusOfATorrentBeingRemovedIsAnAnswer) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    SeekServeEngine engine(engine_config(proxy.port()));
    // Nobody to ask for it: the torrent only has to be there.
    const auto& v1 = ti_->info_hashes().v1;
    const TorrentId id = lt::aux::to_hex({v1.data(), static_cast<std::ptrdiff_t>(v1.size())});
    const std::string uri = "magnet:?xt=urn:btih:" + id;

    std::atomic<bool> stop{false};
    std::atomic<int> thrown{0};
    std::atomic<long> asked{0};
    std::vector<std::thread> askers;
    for (int i = 0; i < 4; ++i) {
        askers.emplace_back([&] {
            while (!stop) {
                try {
                    engine.get_status_json(id);
                } catch (const std::exception&) {
                    ++thrown;
                }
                ++asked;
            }
        });
    }

    int added = 0;
    for (int round = 0; round < 400; ++round) {
        auto result = engine.add_torrent(uri);
        if (!result || result.value() != id) break;
        ++added;
        engine.remove_torrent(id, false);
    }
    stop = true;
    for (auto& asker : askers) asker.join();

    EXPECT_EQ(added, 400);
    EXPECT_GT(asked.load(), 400);
    EXPECT_EQ(thrown.load(), 0);
}

// The same for the files of a torrent that is being removed: choosing them
// asks libtorrent several things, any of which throws once the torrent is
// gone. An error then, as for a torrent that is not there.
TEST_F(MultiFileTorrent, ChoosingTheFilesOfATorrentBeingRemovedIsAnError) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    SeekServeEngine engine(engine_config(proxy.port()));
    // From a .torrent file: its files are known as soon as it is added, and
    // nobody is asked for anything.
    const auto path = (dir_ / "pack.torrent").string();
    std::ofstream(path, std::ios::binary)
        .write(torrent_file_.data(), static_cast<std::streamsize>(torrent_file_.size()));
    const auto& v1 = ti_->info_hashes().v1;
    const TorrentId id = lt::aux::to_hex({v1.data(), static_cast<std::ptrdiff_t>(v1.size())});

    std::atomic<bool> stop{false};
    std::atomic<int> thrown{0};
    std::atomic<long> chosen{0};
    std::vector<std::thread> choosers;
    for (int i = 0; i < 4; ++i) {
        choosers.emplace_back([&, i] {
            while (!stop) {
                try {
                    if (i % 2 == 0) {
                        if (engine.set_wanted_files(id, 2, 0)) ++chosen;
                    } else {
                        if (engine.select_file(id, 0)) ++chosen;
                    }
                } catch (const std::exception&) {
                    ++thrown;
                }
            }
        });
    }

    int rounds = 0;
    for (; rounds < 150; ++rounds) {
        auto result = engine.add_torrent(path);
        if (!result || result.value() != id) break;
        // Its files are there and somebody chose among them.
        const long before = chosen;
        if (!wait_for([&] { return chosen > before; })) break;
        engine.remove_torrent(id, false);
    }
    stop = true;
    for (auto& chooser : choosers) chooser.join();

    EXPECT_EQ(rounds, 150);
    EXPECT_EQ(thrown.load(), 0);
}

}  // namespace
// The start and the end of the next episode's file come while another file
// of the pack plays, and only them (app BUG-231, DEC-678): at the next
// episode a TV reads both before it plays. The reader's files set again, as
// the end of a start with priority or the queue do, keep them coming.
TEST_F(MultiFileTorrent, TheNextFilesStartAndEndComeWhileAnotherPlays) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.scheduler.startup_focus_bytes = 2 * kPiece;
    SeekServeEngine engine(config);
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e02 = index_of(engine, id, kE02);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e02, 0);
    ASSERT_TRUE(engine.select_file(id, e01));
    ASSERT_TRUE(engine.fetch_ends_ahead(id, e02));
    ASSERT_TRUE(engine.set_wanted_files(id, e01, -1));
    proxy.limit_download(0);

    // The status says which file comes ahead and how many of its pieces are
    // missing. libtorrent keeps the pieces of a file it does not download in
    // its part file, and moves them into the file when the file is wanted.
    ASSERT_TRUE(wait_for([&] {
        const auto status = status_of(engine, id);
        return status.value("ends_ahead_file", -1) == e02 &&
               status.value("ends_ahead_left", -1) == 0;
    })) << engine.get_status_json(id);

    // The next episode starts with the download all but stopped: its start
    // and its end are there already.
    proxy.limit_download(1);
    ASSERT_TRUE(engine.select_file(id, e02));
    auto url = engine.get_stream_url(id, e02);
    ASSERT_TRUE(url);
    const std::string theirs = seeded(kE02);
    const std::size_t ends = 2 * kPiece;
    const std::size_t last = theirs.size() - ends;
    EXPECT_EQ(http_get_body(url.value(), "bytes=0-" + std::to_string(ends - 1)),
              theirs.substr(0, ends));
    EXPECT_EQ(http_get_body(url.value(), "bytes=" + std::to_string(last) + "-" +
                                             std::to_string(theirs.size() - 1)),
              theirs.substr(last));
}

TEST_F(MultiFileTorrent, TheEndsOfAFileThatIsNotThereAreRefused) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    auto seeder = start_seeder();
    SeekServeEngine engine(engine_config(proxy.port()));
    ASSERT_TRUE(engine.start_server());

    const TorrentId id = add(engine, *seeder);
    EXPECT_EQ(engine.fetch_ends_ahead(id, 99).error(), make_error_code(errc::file_not_found));
    EXPECT_EQ(engine.fetch_ends_ahead("0000000000000000000000000000000000000000", 0).error(),
              make_error_code(errc::torrent_not_found));
}


// Who could send a file not whole yet (app BUG-784, DEC-809): the app stops
// waiting for a subtitle file no connected peer has.
TEST_F(MultiFileTorrent, TheStatusSaysWhoHoldsAFileNotWhole) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(kTrickle);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    // fetch_ends_ahead asks for the first and last of these bytes.
    config.scheduler.startup_focus_bytes = 2 * kPiece;
    SeekServeEngine engine(config);
    CompletedFiles completed(engine);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e02 = index_of(engine, id, kE02);
    const FileIndex subtitles = index_of(engine, id, kE01Subtitles);
    ASSERT_GE(e02, 0);
    ASSERT_GE(subtitles, 0);
    ASSERT_TRUE(engine.select_file(id, e02));
    // Asked first, as the app asks for the subtitle it waits for as soon as
    // the file is chosen (app DEC-810).
    ASSERT_TRUE(engine.fetch_ends_ahead(id, subtitles));
    ASSERT_TRUE(wait_for([&] { return bytes_of(wanted_file(status_of(engine, id), e02)) > 0; }))
        << engine.get_status_json(id);

    // The seeder has every piece the video still misses.
    {
        const auto status = status_of(engine, id);
        const auto video = wanted_file(status, e02);
        ASSERT_FALSE(whole(video)) << status.dump();
        EXPECT_EQ(video.value("holders", -1), 1) << status.dump();
        // The bytes of the pieces it is in: at least the file's, and at least
        // what of the file is there (app DEC-811).
        EXPECT_GE(video.value("span_size", std::int64_t{-1}), size_of(kE02)) << status.dump();
        EXPECT_GE(video.value("span_downloaded", std::int64_t{-1}), bytes_of(video)) << status.dump();
        EXPECT_LE(video.value("span_downloaded", std::int64_t{-1}), video.value("span_size", std::int64_t{-1}))
            << status.dump();
    }

    // A whole file needs nobody: no holders.
    ASSERT_TRUE(wait_for([&] { return whole(wanted_file(status_of(engine, id), subtitles)); }))
        << engine.get_status_json(id);
    EXPECT_FALSE(wanted_file(status_of(engine, id), subtitles).contains("holders"))
        << engine.get_status_json(id);
    EXPECT_FALSE(wanted_file(status_of(engine, id), subtitles).contains("span_size"))
        << engine.get_status_json(id);
}


// A subtitle file asked ahead gets a deadline on its pieces, so libtorrent
// asks several peers for it at once (app DEC-811); a video asked ahead, the
// next episode, does not.
TEST_F(MultiFileTorrent, ASubtitleAskedAheadHasADeadline) {
    LoopbackSocks5 proxy;
    ASSERT_NE(proxy.port(), 0);
    proxy.limit_download(0);
    auto seeder = start_seeder();
    auto config = engine_config(proxy.port());
    config.scheduler.startup_focus_bytes = 2 * kPiece;
    SeekServeEngine engine(config);

    const TorrentId id = add(engine, *seeder);
    const FileIndex e01 = index_of(engine, id, kE01);
    const FileIndex e02 = index_of(engine, id, kE02);
    const FileIndex subtitles = index_of(engine, id, kE01Subtitles);
    ASSERT_GE(e01, 0);
    ASSERT_GE(e02, 0);
    ASSERT_GE(subtitles, 0);
    ASSERT_TRUE(engine.select_file(id, e01));

    ASSERT_TRUE(engine.fetch_ends_ahead(id, e02));
    EXPECT_EQ(status_of(engine, id).value("ends_ahead_urgent", true), false)
        << engine.get_status_json(id);

    ASSERT_TRUE(engine.fetch_ends_ahead(id, subtitles));
    const auto status = status_of(engine, id);
    EXPECT_EQ(status.value("ends_ahead_file", -1), subtitles) << status.dump();
    EXPECT_EQ(status.value("ends_ahead_urgent", false), true) << status.dump();
}

}  // namespace seekserve
