#pragma once

// Only compiled into the opt-in pending-write probe. Hold one mapped
// write after it entered libtorrent's store buffer and before the OS call.
#include <chrono>
#include <condition_variable>
#include <mutex>

namespace seekserve::test {

class PendingWrite {
public:
    explicit PendingWrite(int piece) {
        std::lock_guard lock(mu_);
        piece_ = piece;
        blocked_ = false;
    }

    ~PendingWrite() { release(); }
    PendingWrite(const PendingWrite&) = delete;
    PendingWrite& operator=(const PendingWrite&) = delete;

    static void before_write(int piece, int offset) {
        if (offset != 0) return;
        std::unique_lock lock(mu_);
        if (piece != piece_) return;
        blocked_ = true;
        changed_.wait_for(lock, std::chrono::seconds(20), [piece] { return piece != piece_; });
        blocked_ = false;
    }

    bool blocked() const {
        std::lock_guard lock(mu_);
        return blocked_;
    }

    void release() {
        std::lock_guard lock(mu_);
        piece_ = -1;
        changed_.notify_all();
    }

private:
    inline static std::mutex mu_;
    inline static std::condition_variable changed_;
    inline static int piece_ = -1;
    inline static bool blocked_ = false;
};

}  // namespace seekserve::test
