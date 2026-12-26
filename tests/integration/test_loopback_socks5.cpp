// Exercise the traffic shaper with a TCP source on loopback. A paused
// seeder, a late consumer or a slow hash check cannot affect this clock.
#include <gtest/gtest.h>

#include <array>
#include <chrono>
#include <cstdint>
#include <thread>

#include "loopback_socks5.hpp"

namespace seekserve {
namespace {

using namespace std::chrono_literals;

class LoopbackSocks5 : public ::testing::Test {
protected:
    void SetUp() override {
        listener_ = ::socket(AF_INET, SOCK_STREAM, 0);
        ASSERT_GE(listener_, 0);
        sockaddr_in local{};
        local.sin_family = AF_INET;
        local.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        socklen_t len = sizeof(local);
        ASSERT_EQ(::bind(listener_, reinterpret_cast<sockaddr*>(&local), len), 0);
        ASSERT_EQ(::listen(listener_, 1), 0);
        ASSERT_EQ(::getsockname(listener_, reinterpret_cast<sockaddr*>(&local), &len), 0);
        port_ = ntohs(local.sin_port);

        client_ = ::socket(AF_INET, SOCK_STREAM, 0);
        ASSERT_GE(client_, 0);
        const timeval timeout{3, 0};
        ASSERT_EQ(::setsockopt(client_, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)), 0);
        local.sin_port = htons(static_cast<std::uint16_t>(proxy_.port()));
        ASSERT_EQ(::connect(client_, reinterpret_cast<sockaddr*>(&local), len), 0);
        const unsigned char greeting[] = {5, 1, 0};
        unsigned char reply[10]{};
        ASSERT_TRUE(test::send_all(client_, greeting, sizeof(greeting)));
        ASSERT_TRUE(test::recv_all(client_, reply, 2));
        ASSERT_EQ(reply[1], 0);
        const unsigned char connect[] = {5, 1, 0, 1, 127, 0, 0, 1,
            static_cast<unsigned char>(port_ >> 8), static_cast<unsigned char>(port_)};
        ASSERT_TRUE(test::send_all(client_, connect, sizeof(connect)));
        ASSERT_TRUE(test::recv_all(client_, reply, 10));
        ASSERT_EQ(reply[1], 0);
        source_ = ::accept(listener_, nullptr, nullptr);
        ASSERT_GE(source_, 0);
        for (std::size_t i = 0; i < packet_.size(); ++i)
            packet_[i] = static_cast<unsigned char>(i * 13);
    }

    void TearDown() override {
        for (int fd : {client_, source_, listener_}) {
            if (fd >= 0) ::close(fd);
        }
    }

    bool send_packet() {
        return test::send_all(source_, packet_.data(), packet_.size());
    }

    bool receive_packet() {
        std::array<unsigned char, 1024> body{};
        return test::recv_all(client_, body.data(), body.size()) && body == packet_;
    }

    bool quiet_for(std::chrono::milliseconds duration) {
        pollfd p{client_, POLLIN, 0};
        return ::poll(&p, 1, static_cast<int>(duration.count())) == 0;
    }

    using Clock = std::chrono::steady_clock;
    test::LoopbackSocks5 proxy_;
    int port_ = 0;
    int listener_ = -1;
    int client_ = -1;
    int source_ = -1;
    std::array<unsigned char, 1024> packet_{};
};

TEST_F(LoopbackSocks5, AStoppedTransferAccumulatesNoCredit) {
    proxy_.limit_download(8 * 1024); // 125 ms per packet
    ASSERT_TRUE(send_packet());
    ASSERT_TRUE(receive_packet());
    proxy_.suspend_download(true);
    ASSERT_TRUE(send_packet());
    ASSERT_TRUE(send_packet());
    const auto limit = Clock::now() + 2s;
    while (!proxy_.download_blocked() && Clock::now() < limit)
        std::this_thread::sleep_for(2ms);
    ASSERT_TRUE(proxy_.download_blocked());
    ASSERT_TRUE(quiet_for(250ms));
    const auto first = Clock::now();
    proxy_.grant_download(1024);
    ASSERT_TRUE(receive_packet());
    EXPECT_GE(Clock::now() - first, 124ms);
    ASSERT_TRUE(quiet_for(200ms));
    ASSERT_TRUE(proxy_.download_blocked());
    const auto second = Clock::now();
    proxy_.suspend_download(false);
    ASSERT_TRUE(receive_packet());
    EXPECT_GE(Clock::now() - second, 124ms);
}

TEST_F(LoopbackSocks5, TheNewCapAppliesToAnOutstandingPacket) {
    proxy_.limit_download(1); // The old wait would last for minutes.
    ASSERT_TRUE(send_packet());
    EXPECT_TRUE(quiet_for(100ms));
    const auto start = Clock::now();
    proxy_.limit_download(8 * 1024);
    ASSERT_TRUE(receive_packet());
    EXPECT_GE(Clock::now() - start, 124ms);
}

TEST_F(LoopbackSocks5, ALongIdleGapCannotBankAPortOverride) {
    proxy_.limit_download(1);
    proxy_.limit_download_from(port_, 8 * 1024);
    ASSERT_TRUE(send_packet());
    ASSERT_TRUE(receive_packet());
    std::this_thread::sleep_for(250ms);
    const auto start = Clock::now();
    ASSERT_TRUE(send_packet());
    ASSERT_TRUE(receive_packet());
    EXPECT_GE(Clock::now() - start, 124ms);
}

}  // namespace
}  // namespace seekserve
