#pragma once

// A bare HTTP client of the stream server on loopback, for the integration
// tests: one GET with a Range on a connection of its own.

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cstdint>
#include <cstdlib>
#include <string>

namespace seekserve::test {

// GET with a Range on a stream URL (http://127.0.0.1:PORT/...); the whole
// answer, status line and headers first.
inline std::string http_get(const std::string& url, const std::string& range) {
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

inline std::string http_get_body(const std::string& url, const std::string& range) {
    auto out = http_get(url, range);
    auto body = out.find("\r\n\r\n");
    return body == std::string::npos ? "" : out.substr(body + 4);
}

// The status code of the answer ("HTTP/1.1 206 ..."), or 0.
inline int http_status(const std::string& url, const std::string& range) {
    auto out = http_get(url, range);
    return out.size() >= 12 ? std::atoi(out.c_str() + 9) : 0;
}

}  // namespace seekserve::test
