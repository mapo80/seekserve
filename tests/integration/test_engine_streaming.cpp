// The engine routes each stream request to its own torrent's scheduler (app
// BUG-83), and serves a file to one other device through a share (app
// WORK-37). Offline: torrents without trackers whose data is already in the
// save path, the session behind a proxy on a closed port (no DHT); shares are
// opened on 127.0.0.1.

#include <gtest/gtest.h>

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>
#include <thread>
#include <vector>

#include <libtorrent/create_torrent.hpp>
#include <nlohmann/json.hpp>

#include "seekserve/engine.hpp"
#include "seekserve/mkv_structure.hpp"
#include "seekserve/mkv_subtitle_source.hpp"
#include "seekserve/subtitle_track.hpp"

namespace seekserve {
namespace {

namespace fs = std::filesystem;
using json = nlohmann::json;

constexpr int kPiece = 16 * 1024;
constexpr int kPieces = 16;
constexpr int kSize = kPiece * kPieces;

template <typename Pred>
bool wait_for(Pred done, std::chrono::seconds limit = std::chrono::seconds(10)) {
    auto until = std::chrono::steady_clock::now() + limit;
    while (std::chrono::steady_clock::now() < until) {
        if (done()) return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
    }
    return done();
}

// Writes `name` into dir/engine and a .torrent for it; returns its path.
std::string make_torrent(const fs::path& dir, const std::string& name, int seed) {
    std::vector<char> data(kSize);
    for (int i = 0; i < kSize; ++i) data[i] = static_cast<char>(i * 31 + seed);
    std::ofstream((dir / "engine" / name).string(), std::ios::binary).write(data.data(), kSize);
    lt::create_torrent ct(lt::list_files((dir / "engine" / name).string()), kPiece);
    lt::set_piece_hashes(ct, (dir / "engine").string());
    auto buf = ct.generate_buf();
    auto path = (dir / (name + ".torrent")).string();
    std::ofstream(path, std::ios::binary)
        .write(buf.data(), static_cast<std::streamsize>(buf.size()));
    return path;
}

// GET with a Range on a stream URL (http://127.0.0.1:PORT/...); whole reply.
std::string http_get(const std::string& url, const std::string& range) {
    auto rest = url.substr(std::string("http://127.0.0.1:").size());
    auto slash = rest.find('/');
    int port = std::stoi(rest.substr(0, slash));
    auto path = rest.substr(slash);
    int fd = ::socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(static_cast<std::uint16_t>(port));
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0) {
        ::close(fd);
        return "";
    }
    std::string req = "GET " + path + " HTTP/1.1\r\nHost: 127.0.0.1\r\nRange: " + range +
                      "\r\nConnection: close\r\n\r\n";
    ::send(fd, req.data(), req.size(), 0);
    std::string out;
    char buf[65536];
    ssize_t n;
    while ((n = ::recv(fd, buf, sizeof(buf), 0)) > 0) out.append(buf, static_cast<std::size_t>(n));
    ::close(fd);
    return out;
}

// A request to the control API; the whole reply.
std::string ask_api(std::uint16_t port, const std::string& method, const std::string& path,
                    const std::string& body = "") {
    int fd = ::socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    timeval tv{10, 0};
    ::setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    std::string out;
    if (::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == 0) {
        const std::string req = method + " " + path + " HTTP/1.1\r\nHost: 127.0.0.1\r\n" +
                                "Authorization: Bearer tok\r\nContent-Length: " +
                                std::to_string(body.size()) + "\r\n\r\n" + body;
        ::send(fd, req.data(), req.size(), 0);
        char buf[4096];
        ssize_t n;
        while ((n = ::recv(fd, buf, sizeof(buf), 0)) > 0) {
            out.append(buf, static_cast<std::size_t>(n));
        }
    }
    ::close(fd);
    return out;
}

int answer_code(const std::string& reply) {
    return reply.size() < 12 ? 0 : std::stoi(reply.substr(9, 3));
}

json answer_json(const std::string& reply) {
    const auto at = reply.find("\r\n\r\n");
    return at == std::string::npos ? json() : json::parse(reply.substr(at + 4), nullptr, false);
}

bool is_complete(SeekServeEngine& engine, const std::string& id) {
    auto j = json::parse(engine.get_status_json(id));
    return j.value("has_metadata", false) && j.value("progress", 0.0) >= 1.0;
}

// The bytes of the file make_torrent wrote with `seed`, from the stream.
void expect_stream(SeekServeEngine& engine, const std::string& id, int seed) {
    auto url = engine.get_stream_url(id, 0);
    ASSERT_TRUE(url);
    const auto reply = http_get(url.value(), "bytes=0-" + std::to_string(kSize - 1));
    ASSERT_EQ(answer_code(reply), 206) << reply.substr(0, 200);
    const auto body = reply.substr(reply.find("\r\n\r\n") + 4);
    ASSERT_EQ(body.size(), static_cast<std::size_t>(kSize));
    for (int i = 0; i < kSize; ++i) ASSERT_EQ(body[i], static_cast<char>(i * 31 + seed)) << i;
}

int playhead(SeekServeEngine& engine, const std::string& id) {
    auto j = json::parse(engine.get_status_json(id));
    return j.contains("playhead_piece") ? j["playhead_piece"].get<int>() : -1;
}

class EngineStreamingTest : public ::testing::Test {
protected:
    void SetUp() override {
        dir_ = fs::temp_directory_path() /
               ("seekserve_test_engine_streaming_" + std::to_string(::getpid()));
        fs::remove_all(dir_);
        fs::create_directories(dir_ / "engine");

        config_.session.save_path = (dir_ / "engine").string();
        config_.session.enable_webtorrent = false;
        config_.session.proxy.enabled = true;  // DHT off; peers only via a closed port
        config_.session.proxy.hostname = "127.0.0.1";
        config_.session.proxy.port = 1;
        config_.cache.db_path = (dir_ / "cache.db").string();
        config_.auth_token = "tok";
    }

    void TearDown() override {
        std::error_code ec;
        fs::remove_all(dir_, ec);
    }

    fs::path dir_;
    SeekServeEngine::Config config_;
};

// Opens connections to a port of this device, one after the other, until it
// goes: what a player does while the app closes.
class Knocker {
public:
    explicit Knocker(std::uint16_t port) {
        for (int i = 0; i < 4; ++i) {
            threads_.emplace_back([this, port] {
                while (!done_.load()) {
                    int fd = ::socket(AF_INET, SOCK_STREAM, 0);
                    sockaddr_in addr{};
                    addr.sin_family = AF_INET;
                    addr.sin_port = htons(port);
                    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
                    if (::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == 0) {
                        std::this_thread::sleep_for(std::chrono::milliseconds(2));
                    }
                    ::close(fd);
                }
            });
        }
    }
    ~Knocker() {
        done_.store(true);
        for (auto& t : threads_) t.join();
    }

private:
    std::atomic<bool> done_{false};
    std::vector<std::thread> threads_;
};

// A port nobody listens on.
std::uint16_t free_port() {
    int fd = ::socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof(addr);
    ::bind(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
    ::getsockname(fd, reinterpret_cast<sockaddr*>(&addr), &len);
    ::close(fd);
    return ntohs(addr.sin_port);
}

// A connection taken while the servers stop has a socket of the engine's
// io_context, which goes with the engine: its thread has to end first.
TEST_F(EngineStreamingTest, ItCanGoWhileAPlayerConnects) {
    for (int round = 0; round < 10; ++round) {
        config_.server.stream_port = free_port();
        SeekServeEngine engine(config_);
        ASSERT_TRUE(engine.start_server(0));
        Knocker player(config_.server.stream_port);
        std::this_thread::sleep_for(std::chrono::milliseconds(20 + round));
        engine.stop_server();
    }
}

TEST_F(EngineStreamingTest, ItCanGoWhileTheControlApiIsAsked) {
    for (int round = 0; round < 10; ++round) {
        SeekServeEngine engine(config_);
        auto port = engine.start_server(0);
        ASSERT_TRUE(port);
        Knocker client(port.value());
        std::this_thread::sleep_for(std::chrono::milliseconds(20 + round));
        engine.stop_server();
    }
}

// The io_context was never restarted: after a stop the ports were open and
// nobody answered. The stream chosen before has to come back too.
TEST_F(EngineStreamingTest, TheServersStartAgainAfterAStop) {
    auto torrent = make_torrent(dir_, "a.mkv", 7);
    SeekServeEngine engine(config_);
    ASSERT_TRUE(engine.start_server(0));
    auto id = engine.add_torrent(torrent);
    ASSERT_TRUE(id);
    ASSERT_TRUE(wait_for([&] { return is_complete(engine, id.value()); }));
    ASSERT_TRUE(engine.select_file(id.value(), 0));
    expect_stream(engine, id.value(), 7);

    for (int round = 0; round < 3; ++round) {
        engine.stop_server();
        auto port = engine.start_server(0);
        ASSERT_TRUE(port);
        EXPECT_EQ(answer_code(ask_api(port.value(), "GET", "/api/torrents")), 200);
        expect_stream(engine, id.value(), 7);
    }
}

TEST_F(EngineStreamingTest, AFileChosenBeforeTheServersStartIsServed) {
    auto torrent = make_torrent(dir_, "a.mkv", 7);
    SeekServeEngine engine(config_);
    auto id = engine.add_torrent(torrent);
    ASSERT_TRUE(id);
    ASSERT_TRUE(wait_for([&] { return is_complete(engine, id.value()); }));
    ASSERT_TRUE(engine.select_file(id.value(), 0));
    ASSERT_TRUE(engine.start_server(0));
    expect_stream(engine, id.value(), 7);
}

// JSON that is no object threw on the connection's thread, which ended the
// process.
TEST_F(EngineStreamingTest, TheControlApiRefusesABodyItCannotUse) {
    SeekServeEngine engine(config_);
    auto port = engine.start_server(0);
    ASSERT_TRUE(port);
    for (const char* body : {"[]", "5", "null", "\"x\"", "{\"uri\":5}", "{\"uri\":null}", "{}",
                             "{\"uri\":\"magnet:\",\"save_path\":[]}", "{", ""}) {
        EXPECT_EQ(answer_code(ask_api(port.value(), "POST", "/api/torrents", body)), 400) << body;
    }
    EXPECT_EQ(answer_code(ask_api(port.value(), "GET", "/api/torrents")), 200);
}

// It used to act on the session alone: a torrent added there was forgotten
// at the next start, a file chosen there had no stream, and one removed there
// came back.
TEST_F(EngineStreamingTest, TheControlApiDoesWhatTheEngineDoes) {
    auto torrent = make_torrent(dir_, "a.mkv", 7);
    SeekServeEngine engine(config_);
    auto started = engine.start_server(0);
    ASSERT_TRUE(started);
    const auto port = started.value();

    auto reply = ask_api(port, "POST", "/api/torrents", json{{"uri", torrent}}.dump());
    ASSERT_EQ(answer_code(reply), 201) << reply;
    const auto id = answer_json(reply)["torrent_id"].get<std::string>();
    EXPECT_EQ(engine.list_torrents(), std::vector<TorrentId>{id});
    ASSERT_TRUE(wait_for([&] { return is_complete(engine, id); }));

    const auto path = "/api/torrents/" + id;
    ASSERT_EQ(answer_code(ask_api(port, "POST", path + "/files/0/select")), 200);
    expect_stream(engine, id, 7);

    EXPECT_EQ(answer_code(ask_api(port, "POST", path + "/pause")), 200);
    EXPECT_TRUE(wait_for([&] {
        return answer_json(ask_api(port, "GET", path + "/status")).value("paused", false);
    }));
    EXPECT_EQ(answer_code(ask_api(port, "POST", path + "/resume")), 200);

    EXPECT_EQ(answer_code(ask_api(port, "DELETE", path)), 200);
    EXPECT_TRUE(engine.list_torrents().empty());
}

// The request stops the servers from its own thread.
TEST_F(EngineStreamingTest, TheControlApiStopsTheServers) {
    for (int round = 0; round < 5; ++round) {
        SeekServeEngine engine(config_);
        auto port = engine.start_server(0);
        ASSERT_TRUE(port);
        const auto before = std::chrono::steady_clock::now();
        EXPECT_EQ(answer_code(ask_api(port.value(), "POST", "/api/server/stop")), 200);
        // Every other round the engine goes while that is still going on.
        if (round % 2 == 0) {
            ASSERT_TRUE(wait_for([&] {
                return ask_api(port.value(), "GET", "/api/torrents").empty();
            }));
            auto again = engine.start_server(0);
            ASSERT_TRUE(again) << again.error().message();
            EXPECT_EQ(answer_code(ask_api(again.value(), "GET", "/api/torrents")), 200);
        }
        engine.stop_server();
        EXPECT_LT(std::chrono::steady_clock::now() - before, std::chrono::seconds(5));
    }
}

// The callback used to capture the scheduler of the last select_file of any
// torrent: a download selected after the stream took its seeks.
TEST_F(EngineStreamingTest, RangeRequestMovesOnlyItsTorrentsScheduler) {
    auto t1 = make_torrent(dir_, "a.mkv", 7);
    auto t2 = make_torrent(dir_, "b.mkv", 11);

    SeekServeEngine engine(config_);
    ASSERT_TRUE(engine.start_server(0));

    auto id1 = engine.add_torrent(t1);
    auto id2 = engine.add_torrent(t2);
    ASSERT_TRUE(id1);
    ASSERT_TRUE(id2);
    auto complete = [&](const std::string& id) {
        auto j = json::parse(engine.get_status_json(id));
        return j.value("has_metadata", false) && j.value("progress", 0.0) >= 1.0;
    };
    ASSERT_TRUE(wait_for([&] { return complete(id1.value()) && complete(id2.value()); }))
        << engine.get_status_json(id1.value());

    ASSERT_TRUE(engine.select_file(id1.value(), 0));
    ASSERT_TRUE(engine.select_file(id2.value(), 0));
    ASSERT_EQ(playhead(engine, id1.value()), 0);
    ASSERT_EQ(playhead(engine, id2.value()), 0);

    auto url = engine.get_stream_url(id1.value(), 0);
    ASSERT_TRUE(url);
    auto reply = http_get(url.value(), "bytes=" + std::to_string(10 * kPiece) + "-");
    ASSERT_NE(reply.find("206"), std::string::npos) << reply.substr(0, 200);

    EXPECT_GE(playhead(engine, id1.value()), 10) << "the stream's own scheduler did not move";
    EXPECT_EQ(playhead(engine, id2.value()), 0) << "another torrent's scheduler took the request";

    // Selecting the file again replaces the scheduler: requests go to the new one.
    ASSERT_TRUE(engine.select_file(id1.value(), 0));
    reply = http_get(engine.get_stream_url(id1.value(), 0).value(),
                     "bytes=" + std::to_string(5 * kPiece) + "-");
    ASSERT_NE(reply.find("206"), std::string::npos);
    EXPECT_GE(playhead(engine, id1.value()), 5);

    engine.stop_server();
}

// A share for a device of the home network (app WORK-37, DEC-613): its own
// server, port and token, and a URL that does not carry the torrent's id
// (its info hash, which tells anyone what the video is).
class EngineShareTest : public EngineStreamingTest {
protected:
    // An engine with one complete torrent whose file a player reads.
    void SetUp() override {
        EngineStreamingTest::SetUp();
        auto t = make_torrent(dir_, "a.mkv", 7);
        engine_ = std::make_unique<SeekServeEngine>(config_);
        ASSERT_TRUE(engine_->start_server(0));
        auto id = engine_->add_torrent(t);
        ASSERT_TRUE(id);
        id_ = id.value();
        ASSERT_TRUE(wait_for([&] {
            auto j = json::parse(engine_->get_status_json(id_));
            return j.value("has_metadata", false) && j.value("progress", 0.0) >= 1.0;
        })) << engine_->get_status_json(id_);
        ASSERT_TRUE(engine_->select_file(id_, 0));
    }

    void TearDown() override {
        engine_.reset();
        EngineStreamingTest::TearDown();
    }

    static std::string with_token(const std::string& url, const std::string& token) {
        return url.substr(0, url.find("token=") + 6) + token;
    }

    static std::string path_of(const std::string& url) {
        auto rest = url.substr(std::string("http://127.0.0.1:").size());
        return rest.substr(rest.find('/'));
    }

    static std::string with_path(const std::string& url, const std::string& path) {
        auto rest = url.substr(std::string("http://127.0.0.1:").size());
        return "http://127.0.0.1:" + rest.substr(0, rest.find('/')) + path;
    }

    std::unique_ptr<SeekServeEngine> engine_;
    std::string id_;
};

TEST_F(EngineShareTest, AShareServesTheFileWithoutTheTorrentsId) {
    auto share = engine_->open_share(id_, 0, "127.0.0.1", "127.0.0.1");
    ASSERT_TRUE(share) << share.error().message();
    const auto& url = share.value().url;
    auto stream_url = engine_->get_stream_url(id_, 0).value();

    EXPECT_EQ(url.find(id_), std::string::npos) << url;
    EXPECT_EQ(url.rfind("http://127.0.0.1:", 0), 0u) << url;
    EXPECT_NE(url.substr(0, url.find('/', 7)), stream_url.substr(0, stream_url.find('/', 7)))
        << "the share has a server of its own";
    EXPECT_EQ(url.find("token=tok&"), std::string::npos);
    EXPECT_NE(url.substr(url.find("token=")), "token=tok");
    EXPECT_FALSE(share.value().id.empty());

    auto reply = http_get(url, "bytes=" + std::to_string(10 * kPiece) + "-");
    ASSERT_NE(reply.find("206"), std::string::npos) << reply.substr(0, 200);
    auto body = reply.substr(reply.find("\r\n\r\n") + 4);
    ASSERT_EQ(static_cast<int>(body.size()), 6 * kPiece);
    for (int i = 0; i < 6 * kPiece; ++i) {
        ASSERT_EQ(body[i], static_cast<char>((10 * kPiece + i) * 31 + 7)) << "byte " << i;
    }
    EXPECT_GE(playhead(*engine_, id_), 10) << "the share's reads did not move the scheduler";
}

TEST_F(EngineShareTest, EachServerTakesOnlyItsOwnToken) {
    auto share = engine_->open_share(id_, 0, "127.0.0.1", "127.0.0.1");
    ASSERT_TRUE(share);
    const auto& url = share.value().url;
    auto stream_url = engine_->get_stream_url(id_, 0).value();
    auto share_token = url.substr(url.find("token=") + 6);

    EXPECT_NE(http_get(with_token(url, "tok"), "bytes=0-").find("403"), std::string::npos);
    EXPECT_NE(http_get(with_token(stream_url, share_token), "bytes=0-").find("403"),
              std::string::npos);
    // The engine's own path does not lead to the file through the share.
    auto through_share = with_path(url, path_of(with_token(stream_url, share_token)));
    EXPECT_NE(http_get(through_share, "bytes=0-").find("404"), std::string::npos);
}

TEST_F(EngineShareTest, AShareServesNoOtherAddress) {
    auto share = engine_->open_share(id_, 0, "127.0.0.1", "192.0.2.1");
    ASSERT_TRUE(share);
    EXPECT_EQ(http_get(share.value().url, "bytes=0-"), "");
}

TEST_F(EngineShareTest, AClosedShareAnswersNoMore) {
    auto share = engine_->open_share(id_, 0, "127.0.0.1", "127.0.0.1");
    ASSERT_TRUE(share);
    ASSERT_NE(http_get(share.value().url, "bytes=0-").find("206"), std::string::npos);

    ASSERT_TRUE(engine_->close_share(share.value().id));
    EXPECT_EQ(http_get(share.value().url, "bytes=0-"), "");
    EXPECT_EQ(engine_->close_share(share.value().id).error(),
              make_error_code(errc::file_not_found));
}

// The share borrows the stream of the player's file: closing it leaves that
// stream to the player, which goes on reading (app WORK-37, the phone taking
// the film back from the TV).
TEST_F(EngineShareTest, ClosingAShareLeavesThePlayersStream) {
    auto share = engine_->open_share(id_, 0, "127.0.0.1", "127.0.0.1");
    ASSERT_TRUE(share);
    ASSERT_NE(http_get(share.value().url, "bytes=0-").find("206"), std::string::npos);
    ASSERT_TRUE(engine_->close_share(share.value().id));

    auto reply = http_get(engine_->get_stream_url(id_, 0).value(),
                          "bytes=" + std::to_string(3 * kPiece) + "-");
    ASSERT_NE(reply.find("206"), std::string::npos) << reply.substr(0, 200);
    // The headers go out before the first read: a cancelled stream would
    // answer 206 and send no body.
    auto body = reply.substr(reply.find("\r\n\r\n") + 4);
    ASSERT_EQ(static_cast<int>(body.size()), 13 * kPiece);
    EXPECT_EQ(body[0], static_cast<char>(3 * kPiece * 31 + 7));
}

TEST_F(EngineShareTest, StoppingTheServersClosesTheShares) {
    auto share = engine_->open_share(id_, 0, "127.0.0.1", "127.0.0.1");
    ASSERT_TRUE(share);
    engine_->stop_server();
    EXPECT_EQ(http_get(share.value().url, "bytes=0-"), "");
}

// Selecting the file again gives it a new stream: the share follows it, and
// the device keeps the URL it was given.
TEST_F(EngineShareTest, AShareFollowsItsFileWhenItIsSelectedAgain) {
    auto share = engine_->open_share(id_, 0, "127.0.0.1", "127.0.0.1");
    ASSERT_TRUE(share);
    ASSERT_TRUE(engine_->select_file(id_, 0));
    auto reply = http_get(share.value().url, "bytes=" + std::to_string(5 * kPiece) + "-");
    ASSERT_NE(reply.find("206"), std::string::npos) << reply.substr(0, 200);
    // The headers go out before the first read: a share left with the old,
    // cancelled stream would answer 206 and send no body.
    auto body = reply.substr(reply.find("\r\n\r\n") + 4);
    ASSERT_EQ(static_cast<int>(body.size()), 11 * kPiece);
    EXPECT_EQ(body[0], static_cast<char>(5 * kPiece * 31 + 7));
    EXPECT_GE(playhead(*engine_, id_), 5);
}

TEST_F(EngineShareTest, AShareNeedsAFileAPlayerReadsAndTwoAddresses) {
    EXPECT_EQ(engine_->open_share("0123456789abcdef", 0, "127.0.0.1", "127.0.0.1").error(),
              make_error_code(errc::torrent_not_found));
    EXPECT_EQ(engine_->open_share(id_, 1, "127.0.0.1", "127.0.0.1").error(),
              make_error_code(errc::file_not_found));
    // Never every network of the device at once, nor any client.
    EXPECT_EQ(engine_->open_share(id_, 0, "0.0.0.0", "127.0.0.1").error(),
              make_error_code(errc::invalid_argument));
    EXPECT_EQ(engine_->open_share(id_, 0, "::", "127.0.0.1").error(),
              make_error_code(errc::invalid_argument));
    EXPECT_EQ(engine_->open_share(id_, 0, "127.0.0.1", "0.0.0.0").error(),
              make_error_code(errc::invalid_argument));
    EXPECT_EQ(engine_->open_share(id_, 0, "not an address", "127.0.0.1").error(),
              make_error_code(errc::invalid_argument));
    EXPECT_EQ(engine_->open_share(id_, 0, "127.0.0.1", "").error(),
              make_error_code(errc::invalid_argument));

    engine_->stop_server();
    EXPECT_EQ(engine_->open_share(id_, 0, "127.0.0.1", "127.0.0.1").error(),
              make_error_code(errc::session_not_started));
}

// Subtitles put into the shared file (app WORK-37 step 7, DEC-618).
std::shared_ptr<const SubtitleTrack> two_lines() {
    SubtitleTrack t;
    t.language = "ita";
    t.cues = {{500, 2000, "Riga uno"}, {4500, 6000, "Riga due"}};
    return std::make_shared<const SubtitleTrack>(checked_subtitle_track(t).value());
}

// A file that is no Matroska is served as it is, and the share says why,
// asked before any request when its bytes are there (app WORK-37 step 7d3);
// it keeps its subtitles when the file is selected again.
TEST_F(EngineShareTest, AShareWithSubtitlesOfAFileThatIsNoMatroskaServesItAsItIs) {
    auto share = engine_->open_share(id_, 0, "127.0.0.1", "127.0.0.1", two_lines());
    ASSERT_TRUE(share) << share.error().message();
    const auto& id = share.value().id;
    EXPECT_EQ(engine_->share_subtitles(id).value().state, SubtitleShareState::unsupported)
        << "the torrent is complete: known before any request";

    auto check = [&] {
        auto reply = http_get(share.value().url, "bytes=" + std::to_string(10 * kPiece) + "-");
        ASSERT_NE(reply.find("206"), std::string::npos) << reply.substr(0, 200);
        auto body = reply.substr(reply.find("\r\n\r\n") + 4);
        ASSERT_EQ(static_cast<int>(body.size()), 6 * kPiece);
        EXPECT_EQ(body[0], static_cast<char>(10 * kPiece * 31 + 7));
    };
    check();
    auto subtitles = engine_->share_subtitles(id);
    ASSERT_TRUE(subtitles);
    EXPECT_EQ(subtitles.value().state, SubtitleShareState::unsupported);
    EXPECT_EQ(subtitles.value().reason, "neither a Matroska nor an MP4 file");

    ASSERT_TRUE(engine_->select_file(id_, 0));
    EXPECT_EQ(engine_->share_subtitles(id).value().state, SubtitleShareState::unsupported)
        << "the new stream is wrapped again, and tried at once";
    check();
}

TEST_F(EngineShareTest, OnlyAShareWithSubtitlesHasTheirState) {
    auto share = engine_->open_share(id_, 0, "127.0.0.1", "127.0.0.1");
    ASSERT_TRUE(share);
    EXPECT_EQ(engine_->share_subtitles(share.value().id).error(),
              make_error_code(errc::invalid_argument));
    EXPECT_EQ(engine_->share_subtitles("nobody").error(), make_error_code(errc::file_not_found));
}

// A share of a file that is no torrent's (app WORK-37, DEC-627): a download
// already complete, served from disk, with the engine holding no torrent at
// all (as in the app's DoH mode, with the proxy closed). Only a file inside
// the save path is served.
class EngineFileShareTest : public EngineStreamingTest {
protected:
    void SetUp() override {
        EngineStreamingTest::SetUp();
        fs::create_directories(dir_ / "engine" / "Film (2024)");
        film_ = (dir_ / "engine" / "Film (2024)" / "film.mkv").string();
        std::vector<char> data(kSize);
        for (int i = 0; i < kSize; ++i) data[i] = static_cast<char>(i * 17 + 3);
        std::ofstream(film_, std::ios::binary).write(data.data(), kSize);
        engine_ = std::make_unique<SeekServeEngine>(config_);
        ASSERT_TRUE(engine_->start_server(0));
    }

    void TearDown() override {
        engine_.reset();
        EngineStreamingTest::TearDown();
    }

    std::unique_ptr<SeekServeEngine> engine_;
    std::string film_;
};

TEST_F(EngineFileShareTest, AFileShareServesAFileWithoutAnyTorrent) {
    ASSERT_TRUE(engine_->list_torrents().empty());
    auto share = engine_->open_file_share(film_, "127.0.0.1", "127.0.0.1");
    ASSERT_TRUE(share) << share.error().message();
    const auto& url = share.value().url;
    EXPECT_EQ(url.find("film"), std::string::npos) << url;
    EXPECT_EQ(url.find("Film"), std::string::npos) << url;

    auto reply = http_get(url, "bytes=" + std::to_string(3 * kPiece) + "-");
    ASSERT_NE(reply.find("206"), std::string::npos) << reply.substr(0, 200);
    EXPECT_NE(reply.find("video/x-matroska"), std::string::npos) << reply.substr(0, 300);
    auto body = reply.substr(reply.find("\r\n\r\n") + 4);
    ASSERT_EQ(static_cast<int>(body.size()), kSize - 3 * kPiece);
    for (int i = 0; i < kSize - 3 * kPiece; ++i) {
        ASSERT_EQ(body[i], static_cast<char>((3 * kPiece + i) * 17 + 3)) << "byte " << i;
    }
    EXPECT_TRUE(engine_->list_torrents().empty());

    ASSERT_TRUE(engine_->close_share(share.value().id));
    EXPECT_EQ(http_get(url, "bytes=0-"), "");
}

TEST_F(EngineFileShareTest, AFileShareTakesOnlyAFileInsideTheSavePath) {
    auto outside = (dir_ / "outside.mkv").string();
    std::ofstream(outside, std::ios::binary) << "not a download";
    auto link = (dir_ / "engine" / "link.mkv").string();
    fs::create_symlink(outside, link);
    auto invalid = make_error_code(errc::invalid_argument);

    EXPECT_EQ(engine_->open_file_share(outside, "127.0.0.1", "127.0.0.1").error(), invalid);
    EXPECT_EQ(engine_->open_file_share((dir_ / "engine" / ".." / "outside.mkv").string(),
                                       "127.0.0.1", "127.0.0.1").error(), invalid);
    EXPECT_EQ(engine_->open_file_share(link, "127.0.0.1", "127.0.0.1").error(), invalid)
        << "a link that leads out of the save path";
    EXPECT_EQ(engine_->open_file_share((dir_ / "engine" / "Film (2024)").string(),
                                       "127.0.0.1", "127.0.0.1").error(), invalid)
        << "a folder";
    EXPECT_EQ(engine_->open_file_share("relative/film.mkv", "127.0.0.1", "127.0.0.1").error(),
              invalid);
    EXPECT_EQ(engine_->open_file_share((dir_ / "engine" / "missing.mkv").string(),
                                       "127.0.0.1", "127.0.0.1").error(),
              make_error_code(errc::file_not_found));
    EXPECT_EQ(engine_->open_file_share(film_, "0.0.0.0", "127.0.0.1").error(), invalid);
    EXPECT_EQ(engine_->open_file_share(film_, "127.0.0.1", "192.0.2.1.5").error(), invalid);
}

// A film on disk served with the subtitle track inside: the TV gets a
// Matroska file with one more track, the default one.
TEST_F(EngineFileShareTest, AFileShareWithSubtitlesServesTheFilmWithTheirTrack) {
    auto film = (dir_ / "engine" / "Film (2024)" / "sintel.mkv").string();
    fs::copy_file(std::string(SEEKSERVE_FIXTURE_DIR) + "/subtitles_base.mkv", film);
    auto share = engine_->open_file_share(film, "127.0.0.1", "127.0.0.1", two_lines());
    ASSERT_TRUE(share) << share.error().message();

    auto reply = http_get(share.value().url, "bytes=0-");
    ASSERT_NE(reply.find("206"), std::string::npos) << reply.substr(0, 200);
    auto text = reply.substr(reply.find("\r\n\r\n") + 4);
    std::vector<std::uint8_t> body(text.begin(), text.end());
    EXPECT_GT(body.size(), fs::file_size(film));
    MkvRead read = [&](std::int64_t offset, std::int64_t len) -> Result<std::vector<std::uint8_t>> {
        auto end = std::min<std::int64_t>(offset + len, static_cast<std::int64_t>(body.size()));
        return std::vector<std::uint8_t>(body.begin() + offset, body.begin() + end);
    };
    std::string why;
    auto structure = read_mkv_structure(read, static_cast<std::int64_t>(body.size()), why);
    ASSERT_TRUE(structure) << why;
    const auto& tracks = structure.value().tracks;
    std::string all(tracks.begin(), tracks.end());
    EXPECT_NE(all.find("S_TEXT/UTF8"), std::string::npos);
    EXPECT_NE(text.find("Riga due"), std::string::npos);

    auto subtitles = engine_->share_subtitles(share.value().id);
    ASSERT_TRUE(subtitles);
    EXPECT_EQ(subtitles.value().state, SubtitleShareState::ready);
    EXPECT_TRUE(subtitles.value().reason.empty());
}

// An MP4 on disk served with the subtitles: the TV gets a Matroska file
// made from it, and the server says so whatever the file's name (app
// WORK-37 step 7d).
TEST_F(EngineFileShareTest, AnMp4ShareWithSubtitlesServesAMatroskaFile) {
    auto film = (dir_ / "engine" / "Film (2024)" / "clip.mp4").string();
    fs::copy_file(std::string(SEEKSERVE_FIXTURE_DIR) + "/mp4_avc_aac.mp4", film);
    auto share = engine_->open_file_share(film, "127.0.0.1", "127.0.0.1", two_lines());
    ASSERT_TRUE(share) << share.error().message();
    EXPECT_EQ(engine_->share_subtitles(share.value().id).value().state, SubtitleShareState::ready)
        << "known before the TV asks: the app tells it the type";

    auto reply = http_get(share.value().url, "bytes=0-");
    ASSERT_NE(reply.find("206"), std::string::npos) << reply.substr(0, 200);
    auto headers = reply.substr(0, reply.find("\r\n\r\n"));
    EXPECT_NE(headers.find("video/x-matroska"), std::string::npos) << headers;
    auto text = reply.substr(reply.find("\r\n\r\n") + 4);
    std::vector<std::uint8_t> body(text.begin(), text.end());
    MkvRead read = [&](std::int64_t offset, std::int64_t len) -> Result<std::vector<std::uint8_t>> {
        auto end = std::min<std::int64_t>(offset + len, static_cast<std::int64_t>(body.size()));
        return std::vector<std::uint8_t>(body.begin() + offset, body.begin() + end);
    };
    std::string why;
    auto structure = read_mkv_structure(read, static_cast<std::int64_t>(body.size()), why);
    ASSERT_TRUE(structure) << why;
    std::string tracks(structure.value().tracks.begin(), structure.value().tracks.end());
    EXPECT_NE(tracks.find("V_MPEG4/ISO/AVC"), std::string::npos);
    EXPECT_NE(tracks.find("A_AAC"), std::string::npos);
    EXPECT_NE(tracks.find("S_TEXT/UTF8"), std::string::npos);
    EXPECT_NE(text.find("Riga due"), std::string::npos);

    auto subtitles = engine_->share_subtitles(share.value().id);
    ASSERT_TRUE(subtitles);
    EXPECT_EQ(subtitles.value().state, SubtitleShareState::ready);
}

TEST_F(EngineFileShareTest, AFileShareServesNoOtherAddressAndEndsWithTheServers) {
    auto stranger = engine_->open_file_share(film_, "127.0.0.1", "192.0.2.1");
    ASSERT_TRUE(stranger);
    EXPECT_EQ(http_get(stranger.value().url, "bytes=0-"), "");

    auto share = engine_->open_file_share(film_, "127.0.0.1", "127.0.0.1");
    ASSERT_TRUE(share);
    engine_->stop_server();
    EXPECT_EQ(http_get(share.value().url, "bytes=0-"), "");
    EXPECT_EQ(engine_->open_file_share(film_, "127.0.0.1", "127.0.0.1").error(),
              make_error_code(errc::session_not_started));
}

}  // namespace
}  // namespace seekserve
