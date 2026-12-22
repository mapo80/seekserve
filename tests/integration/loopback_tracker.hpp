#pragma once

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <atomic>
#include <cstdint>
#include <string>
#include <thread>
#include <utility>

namespace seekserve {
namespace test {

// An HTTP tracker on 127.0.0.1 for the tests: the same answer to every
// request, and how many it got.
class LoopbackTracker {
public:
    // `response` is the whole HTTP response.
    explicit LoopbackTracker(std::string response) : response_(std::move(response)) {
        listener_ = ::socket(AF_INET, SOCK_STREAM, 0);
        sockaddr_in addr{};
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        socklen_t size = sizeof(addr);
        if (::bind(listener_, reinterpret_cast<sockaddr*>(&addr), size) != 0 ||
            ::listen(listener_, SOMAXCONN) != 0 ||
            ::getsockname(listener_, reinterpret_cast<sockaddr*>(&addr), &size) != 0) {
            return;
        }
        port_ = ntohs(addr.sin_port);
        thread_ = std::thread([this] { serve(); });
    }

    ~LoopbackTracker() {
        stopping_ = true;
        // Wakes the accept.
        const int fd = ::socket(AF_INET, SOCK_STREAM, 0);
        sockaddr_in addr{};
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        addr.sin_port = htons(static_cast<std::uint16_t>(port_));
        ::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr));
        ::close(fd);
        if (thread_.joinable()) thread_.join();
        ::close(listener_);
    }

    LoopbackTracker(const LoopbackTracker&) = delete;
    LoopbackTracker& operator=(const LoopbackTracker&) = delete;

    int port() const { return port_; }
    int requests() const { return requests_; }

    // It closes without a word: never heard.
    static std::string silence() { return {}; }

    // It cannot answer now.
    static std::string busy() {
        return "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    }

    // It refuses, and says to come back in `minutes`.
    static std::string refuses_for(int minutes) {
        return ok("d14:failure reason4:busy8:retry ini" + std::to_string(minutes) + "ee");
    }

    // No peers; to be asked again after `interval` seconds, or by hand after
    // `least`.
    static std::string nobody(int interval, int least) {
        return ok("d8:intervali" + std::to_string(interval) + "e12:min intervali" +
                  std::to_string(least) + "e5:peers0:e");
    }

private:
    static std::string ok(const std::string& body) {
        return "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " +
               std::to_string(body.size()) + "\r\nConnection: close\r\n\r\n" + body;
    }

    void serve() {
        while (true) {
            const int fd = ::accept(listener_, nullptr, nullptr);
            if (stopping_ || fd < 0) {
                if (fd >= 0) ::close(fd);
                return;
            }
            std::string request;
            char buf[2048];
            while (request.find("\r\n\r\n") == std::string::npos) {
                const auto n = ::recv(fd, buf, sizeof(buf), 0);
                if (n <= 0) break;
                request.append(buf, static_cast<std::size_t>(n));
            }
            if (request.rfind("GET /announce", 0) == 0) {
                ++requests_;
                ::send(fd, response_.data(), response_.size(), 0);
            }
            ::close(fd);
        }
    }

    const std::string response_;
    int listener_ = -1;
    int port_ = 0;
    std::atomic<int> requests_{0};
    std::atomic<bool> stopping_{false};
    std::thread thread_;
};

}  // namespace test
}  // namespace seekserve
