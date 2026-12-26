// Loopback-only Android test driver. The client always uses the supplied ABI.
// The private seed and the bandwidth gate live in this executable, never the SDK.
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_status.hpp>
#include <nlohmann/json.hpp>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <memory>
#include <string>
#include <thread>
#include <vector>
#include <time.h>
#include <poll.h>

#include "seekserve_c.h"
#include "../integration/loopback_socks5.hpp"

namespace {
using namespace std::chrono_literals;
using json = nlohmann::json;
namespace fs = std::filesystem;
using Engine = std::unique_ptr<SeekServeEngine, decltype(&ss_engine_destroy)>;

long long now_ns() {
    timespec t{};
    clock_gettime(CLOCK_BOOTTIME, &t);
    return t.tv_sec * 1000000000LL + t.tv_nsec;
}

struct Socket {
    int fd = -1;
    ~Socket() { if (fd >= 0) ::close(fd); }
};

// Test-only rendezvous. Opening a connection stands for the user tap.
// Return the real, selected stream URL before allowing Flutter to issue HEAD.
std::uint16_t listen_for_tap(Socket& server) {
    server.fd = ::socket(AF_INET, SOCK_STREAM, 0);
    if (server.fd < 0) return 0;
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof(addr);
    auto* p = reinterpret_cast<sockaddr*>(&addr);
    const auto ok = ::bind(server.fd, p, len) == 0 &&
        ::getsockname(server.fd, p, &len) == 0 && ::listen(server.fd, 1) == 0;
    return ok ? ntohs(addr.sin_port) : 0;
}

Engine create(const fs::path& dir, int proxy) {
    json cfg = {{"save_path", dir.string()}, {"cache_db_path", (dir / "lab.db").string()},
        {"stream_port", 0}, {"auth_token", "lab"}, {"enable_webtorrent", false}, {"extra_trackers", json::array()},
        {"log_level", "warn"}, {"proxy_enabled", true}, {"proxy_hostname", "127.0.0.1"},
        {"proxy_port", proxy}, {"startup_focus_bytes", 1048576}, {"urgent_horizon_ms", 3000},
        {"urgent_floor_bytes", 524288}, {"close_redundant_connections", false}};
    return Engine(ss_engine_create(cfg.dump().c_str()), ss_engine_destroy);
}

std::string select(SeekServeEngine* e, const char* id) {
    for (int i = 0; i < 1000; ++i) {
        if (ss_select_file(e, id, 0) == SS_OK) {
            char* url = nullptr;
            if (ss_get_stream_url(e, id, 0, &url) != SS_OK || !url) break;
            std::string result(url);
            ss_free_string(url);
            return result;
        }
        std::this_thread::sleep_for(1ms);
    }
    return {};
}

int warm(bool ui) {
    auto engine = create(fs::current_path(), 1);
    if (!engine || ss_start_server(engine.get(), 0, nullptr) != SS_OK) return 1;
    std::vector<std::string> ids;
    for (auto path : {"fast.mp4.torrent", "tail.mp4.torrent", "film.mkv.torrent", "ui.mkv.torrent"}) {
        if (ui != (path[0]=='u')) continue;
        char id[128];
        if (ss_add_torrent(engine.get(), path, id, sizeof id) != SS_OK) return 2;
        for (int attempt = 0;; ++attempt) {
            char* status = nullptr;
            if (ss_get_status(engine.get(), id, &status) != SS_OK || !status) return 3;
            const auto response = json::parse(status);
            ss_free_string(status);
            if (response.value("progress", 0.0) == 1.0) break;
            if (attempt >= 500) return 4;
            std::this_thread::sleep_for(20ms);
        }
        auto url = select(engine.get(), id);
        if (url.empty()) return 5;
        ids.emplace_back(id);
        std::printf("FILM %s %s\n", path, url.c_str());
    }
    std::puts("READY");
    std::fflush(stdout);
    // Timing runs close stdin without sending anything. A separate diagnostic
    // run requests counters by chart index. Never export URLs or full status.
    for (int c; (c = std::getchar()) != EOF;) {
        if (c < '0' || static_cast<std::size_t>(c - '0') >= ids.size()) return 6;
        char* status = nullptr;
        if (ss_get_status(engine.get(), ids[c - '0'].c_str(), &status) != SS_OK || !status) return 7;
        const auto report = json::parse(status);
        ss_free_string(status);
        json counters;
        counters["ns"] = now_ns();
        for (auto key : {"range_requests", "disk_reads", "piece_reads", "read_timeouts"}) {
            if (!report.contains(key) || !report[key].is_number_integer()) return 8;
            counters[key] = report[key];
        }
        std::puts(counters.dump().c_str());
        std::fflush(stdout);
    }
    return 0;
}

bool prepare(SeekServeEngine* e, const char* id) {
    for (int i = 0; ss_set_wanted_files(e, id, -1, -1) != SS_OK; ++i) {
        if (i >= 1500) return false;
        std::this_thread::sleep_for(2ms);
    }
    if (ss_fetch_ends_ahead(e, id, 0) != SS_OK) return false;
    for (int i = 0; i < 1000; ++i) {
        char* status = nullptr;
        if (ss_get_status(e, id, &status) != SS_OK || !status) return false;
        const auto response = json::parse(status);
        ss_free_string(status);
        if (response.value("ends_ahead_left", -1) == 0 &&
            response.value("ends_ahead_file", -1) == 0) return true;
        std::this_thread::sleep_for(20ms);
    }
    return false;
}

int stream(const std::string& filename, int cap, bool prepared) {
    if (filename != "fast.mp4" && filename != "tail.mp4" && filename != "film.mkv") return 6;
    if (cap < 1) return 7;
    const auto path = filename + ".torrent";
    std::string hash;
    if (!(std::ifstream(filename + ".hash") >> hash) || hash.size() != 40) return 8;
    lt::settings_pack settings;
    settings.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
    for (auto flag : {lt::settings_pack::enable_dht, lt::settings_pack::enable_lsd,
                      lt::settings_pack::enable_natpmp, lt::settings_pack::enable_upnp})
        settings.set_bool(flag, false);
    lt::session seed(lt::session_params{settings});
    auto atp = lt::load_torrent_file(path);
    atp.save_path = fs::current_path().string();
    atp.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    auto h = seed.add_torrent(std::move(atp));
    for (int i = 0; h.status().state != lt::torrent_status::seeding; ++i) {
        if (i > 500) return 9;
        std::this_thread::sleep_for(20ms);
    }
    seekserve::test::LoopbackSocks5 proxy;
    if (!proxy.port() || !seed.listen_port()) return 10;
    proxy.limit_download(cap);
    char dir[] = "cold-XXXXXX";
    if (!mkdtemp(dir)) return 11;
    struct Cleanup {
        fs::path path;
        ~Cleanup() { std::error_code ec; fs::remove_all(path, ec); }
    } cleanup{dir};
    Socket listener;
    const auto port = listen_for_tap(listener);
    auto engine = create(fs::absolute(dir), proxy.port());
    if (!port || !engine || ss_start_server(engine.get(), 0, nullptr) != SS_OK) return 12;
    const auto magnet = "magnet:?xt=urn:btih:" + hash + "&x.pe=127.0.0.1:" + std::to_string(seed.listen_port());
    char id[128];
    long long added = 0, ready = 0;
    auto add = [&] {
        added = now_ns();
        return ss_add_torrent_with_file(engine.get(), magnet.c_str(), path.c_str(), id, sizeof id) == SS_OK;
    };
    if (prepared) {
        if (!add() || !prepare(engine.get(), id)) return 17;
        ready = now_ns();
    }
    std::printf("FILM %s http://127.0.0.1:%u/select\nREADY\n",path.c_str(),unsigned(port));
    std::fflush(stdout);
    pollfd fds[] = {{listener.fd, POLLIN, 0}, {STDIN_FILENO, POLLIN, 0}};
    if (::poll(fds, 2, 60000) <= 0 || !(fds[0].revents & POLLIN)) return 13;
    Socket client{::accept(listener.fd, nullptr, nullptr)};
    if (client.fd < 0) return 18;
    const auto tap = now_ns();
    if (!prepared && !add()) return 14;
    const auto selected = select(engine.get(), id);
    if (selected.rfind("http://127.0.0.1:", 0) != 0 ||
        selected.find("/stream/" + hash + "/0?token=lab") == std::string::npos) return 15;
    if (prepared)
        std::printf("ADD %lld READY %lld TAP %lld SELECTED %lld\n", added, ready, tap, now_ns());
    else
        std::printf("ADD %lld SELECTED %lld\n", added, now_ns());
    std::fflush(stdout);
    // EOF delimits the short, loopback-only URL. No URL is synthesized by the client.
    for (std::size_t done = 0; done < selected.size();) {
        const auto n = ::send(client.fd, selected.data()+done, selected.size()-done, MSG_NOSIGNAL);
        if (n <= 0) return 19;
        done += std::size_t(n);
    }
    ::shutdown(client.fd, SHUT_WR);
    (void)std::getchar();
    return 0;
}
}  // namespace

int main(int argc, char** argv) {
    if (argc == 1) return warm(false);
    if (argc == 2 && std::string(argv[1]) == "ui") return warm(true);
    if (argc == 3 || (argc == 4 && std::string(argv[3]) == "prepared"))
        return stream(argv[1], std::atoi(argv[2]), argc == 4);
    return 16;
}
