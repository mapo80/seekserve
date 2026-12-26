// A SOCKS5 proxy for tests that connects only to this machine (any 127.x.x.x
// is 127.0.0.1, so two seeders here can be two addresses): an engine reaches
// a seeder on this machine through it, as it reaches peers through Tor in the
// app, so nothing leaves the machine.

#pragma once

#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstddef>
#include <cstring>
#include <deque>
#include <map>
#include <mutex>
#include <thread>
#include <vector>

namespace seekserve {
namespace test {

#ifdef MSG_NOSIGNAL
constexpr int kSendFlags = MSG_NOSIGNAL;
#else
constexpr int kSendFlags = 0;
#endif

inline bool send_all(int fd, const unsigned char* data, std::size_t size) {
    while (size > 0) {
        auto n = ::send(fd, data, size, kSendFlags);
        if (n <= 0) return false;
        data += n;
        size -= static_cast<std::size_t>(n);
    }
    return true;
}

inline bool recv_all(int fd, unsigned char* data, std::size_t size) {
    while (size > 0) {
        auto n = ::recv(fd, data, size, 0);
        if (n <= 0) return false;
        data += n;
        size -= static_cast<std::size_t>(n);
    }
    return true;
}

// CONNECT with an IPv4 address, no authentication; anything else is refused,
// UDP ASSOCIATE included.
class LoopbackSocks5 {
public:
    LoopbackSocks5() {
        listen_fd_ = ::socket(AF_INET, SOCK_STREAM, 0);
        sockaddr_in addr{};
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        socklen_t len = sizeof(addr);
        if (::bind(listen_fd_, reinterpret_cast<sockaddr*>(&addr), len) == 0
            && ::listen(listen_fd_, 16) == 0
            && ::getsockname(listen_fd_, reinterpret_cast<sockaddr*>(&addr), &len) == 0) {
            port_ = ntohs(addr.sin_port);
        }
        accept_thread_ = std::thread([this] { accept_loop(); });
    }

    ~LoopbackSocks5() {
        {
            std::lock_guard lock(mu_);
            stopping_ = true;
        }
        changed_.notify_all();
        accept_thread_.join();
        {
            std::lock_guard lock(mu_);
            for (int fd : fds_) ::shutdown(fd, SHUT_RDWR);
        }
        for (auto& t : threads_) t.join();
        for (int fd : fds_) ::close(fd);
        ::close(listen_fd_);
    }

    int port() const { return port_; }

    // Slows down what each connection carries back to the one that opened
    // it (the pieces a seeder sends), so a test can act while a download is
    // under way; 0, the default, is no limit.
    void limit_download(int bytes_per_second) {
        {
            std::lock_guard lock(mu_);
            download_limit_ = bytes_per_second;
        }
        changed_.notify_all();
    }

    // Add delay to the client-to-seeder path without serializing packets
    // or stopping the seeder's response. Set before opening a connection.
    void delay_requests(std::chrono::milliseconds delay) { delay_ms_ = static_cast<int>(delay.count()); }

    // A repeatable outage on existing connections. Acknowledge it only
    // after a packet actually reached the gate, before forwarding it.
    void suspend_download(bool suspend) { grant_download(suspend ? 0 : -1); }
    // A fixed allowance makes the bound independent of how fast the HTTP
    // client wakes up to consume its response. A partial packet stays held.
    void grant_download(int bytes) {
        {
            std::lock_guard lock(mu_);
            remaining_ = bytes;
            ++gate_;
        }
        changed_.notify_all();
    }
    bool download_blocked() const { return blocked_.load() > 0; }

    // The same for the connections to one seeder's port alone.
    void limit_download_from(int port, int bytes_per_second) {
        {
            std::lock_guard lock(mu_);
            limits_[port] = bytes_per_second;
        }
        changed_.notify_all();
    }

private:
    struct Pacing {
        std::chrono::steady_clock::time_point deadline{};
        int rate = 0;
        std::uint64_t gate = 0;
    };

    // Charge before sending. With a sleep after each packet, scheduler
    // jitter accumulates and the measured rate can be far below the cap.
    bool wait_to_send(Pacing& pacing, int port, int bytes) {
        using namespace std::chrono;
        std::unique_lock lock(mu_);
        auto allowed = [&] { return remaining_ < 0 || remaining_ >= bytes; };
        auto rate = [&] {
            auto it = limits_.find(port);
            return it == limits_.end() ? download_limit_ : it->second;
        };
        while (!stopping_) {
            if (!allowed()) {
                ++blocked_;
                changed_.wait(lock, [&] { return stopping_ || allowed(); });
                --blocked_;
                continue;
            }

            const auto now = steady_clock::now();
            Pacing next{now, rate(), gate_};
            if (next.rate > 0) {
                auto delay = [&](int n) {
                    return ceil<steady_clock::duration>(
                        nanoseconds((1'000'000'000LL * n + next.rate - 1) / next.rate));
                };
                // Compensate for short scheduler delays, up to 8 KiB.
                // Discard credit on idle gaps, stops and rate changes.
                if (pacing.rate == next.rate && pacing.gate == next.gate &&
                    now - pacing.deadline < milliseconds(50)) {
                    next.deadline = std::max(pacing.deadline, now - delay(8192));
                }
                next.deadline += delay(bytes);
                if (next.deadline > now && changed_.wait_until(lock, next.deadline, [&] {
                    return stopping_ || gate_ != next.gate || rate() != next.rate || !allowed();
                })) continue;
            }
            if (remaining_ >= 0) remaining_ -= bytes;
            pacing = next;
            return true;
        }
        return false;
    }

    void track(int fd) {
        std::lock_guard lock(mu_);
        fds_.push_back(fd);
    }

    void accept_loop() {
        while (!stopping_) {
            pollfd p{listen_fd_, POLLIN, 0};
            if (::poll(&p, 1, 100) <= 0) continue;
            int client = ::accept(listen_fd_, nullptr, nullptr);
            if (client < 0) continue;
            track(client);
            std::lock_guard lock(mu_);
            threads_.emplace_back([this, client] { serve(client); });
        }
    }

    static void reply(int fd, unsigned char code) {
        const unsigned char r[] = {5, code, 0, 1, 0, 0, 0, 0, 0, 0};
        send_all(fd, r, sizeof(r));
    }

    // Both legs are shut down when either ends: a half-open leg would keep
    // the seeder's connection from 127.0.0.1 alive, and it would refuse the
    // engine's next one as a duplicate peer.
    void serve(int client) {
        int upstream = -1;
        relay(client, upstream);
        ::shutdown(client, SHUT_RDWR);
        if (upstream >= 0) ::shutdown(upstream, SHUT_RDWR);
    }

    void relay(int client, int& upstream) {
        unsigned char buf[512];
        if (!recv_all(client, buf, 2) || buf[0] != 5 || !recv_all(client, buf + 2, buf[1])) return;
        const unsigned char no_auth[] = {5, 0};
        if (!send_all(client, no_auth, sizeof(no_auth))) return;

        // VER CMD RSV ATYP, then an IPv4 address and a port.
        if (!recv_all(client, buf, 4)) return;
        if (buf[1] != 1) return reply(client, 7);  // command not supported
        if (buf[3] != 1) return reply(client, 8);  // address type not supported
        if (!recv_all(client, buf + 4, 6)) return;
        sockaddr_in target{};
        target.sin_family = AF_INET;
        std::memcpy(&target.sin_addr, buf + 4, 4);
        std::memcpy(&target.sin_port, buf + 8, 2);
        if ((ntohl(target.sin_addr.s_addr) >> 24) != 127) return reply(client, 2);  // not allowed
        target.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        const int port = ntohs(target.sin_port);

        upstream = ::socket(AF_INET, SOCK_STREAM, 0);
        track(upstream);
        if (::connect(upstream, reinterpret_cast<sockaddr*>(&target), sizeof(target)) != 0) {
            return reply(client, 5);  // connection refused
        }
        reply(client, 0);

        using namespace std::chrono;
        struct Packet {
            steady_clock::time_point due;
            std::vector<unsigned char> data;
        };
        Pacing pacing;
        std::deque<Packet> requests;
        const auto delay = milliseconds(delay_ms_.load());
        pollfd p[2] = {{client, POLLIN, 0}, {upstream, POLLIN, 0}};
        while (!stopping_) {
            int wait_ms = 100;
            while (!requests.empty()) {
                const auto& packet = requests.front();
                const auto left = ceil<milliseconds>(packet.due - steady_clock::now()).count();
                if (left > 0) {
                    if (left < wait_ms) wait_ms = static_cast<int>(left);
                    break;
                }
                if (!send_all(upstream, packet.data.data(), packet.data.size())) return;
                requests.pop_front();
            }
            // Bound queued data to 128 packets of at most 512 bytes.
            p[0].fd = requests.size() < 128 ? client : -1;
            if (::poll(p, 2, wait_ms) <= 0) continue;
            for (int i = 0; i < 2; ++i) {
                if (!(p[i].revents & (POLLIN | POLLHUP | POLLERR))) continue;
                auto n = ::recv(p[i].fd, buf, sizeof(buf), 0);
                if (i == 0 && n > 0 && delay.count() > 0) {
                    requests.push_back({steady_clock::now() + delay, {buf, buf + n}});
                    continue;
                }
                if (n <= 0 || (i == 1 && !wait_to_send(pacing, port, static_cast<int>(n)))) return;
                if (!send_all(i == 1 ? client : upstream, buf, static_cast<std::size_t>(n))) return;
            }
        }
    }

    int listen_fd_ = -1;
    int port_ = 0;
    std::atomic<bool> stopping_{false};
    std::atomic<int> blocked_{0};
    std::atomic<int> delay_ms_{0};
    std::thread accept_thread_;
    std::mutex mu_;
    std::condition_variable changed_;
    int remaining_ = -1;
    int download_limit_ = 0;
    std::uint64_t gate_ = 0;
    std::vector<int> fds_;
    std::map<int, int> limits_;
    std::vector<std::thread> threads_;
};

}  // namespace test
}  // namespace seekserve
