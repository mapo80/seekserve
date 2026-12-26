#pragma once

// Only compiled into the opt-in delayed-write tests. Hold one write after
// it entered libtorrent's store buffer and before the OS call.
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
        fail_ = false;
        after_flush_ = false;
        saw_flush_ = false;
    }

    ~PendingWrite() { release(); }
    PendingWrite(const PendingWrite&) = delete;
    PendingWrite& operator=(const PendingWrite&) = delete;

    // Returns true only for the write that should fail with ENOSPC.
    static bool before_write(int piece, int offset) {
        if (offset != 0) return false;
        std::unique_lock lock(mu_);
        if (piece != piece_) return false;
        blocked_ = true;
        changed_.wait_for(lock, std::chrono::seconds(20), [piece] { return piece != piece_; });
        blocked_ = false;
        return fail_;
    }

    static void flush_queued() {
        std::lock_guard lock(mu_);
        if (!after_flush_ || !blocked_) return;
        saw_flush_ = true;
        unblock();
    }

    bool blocked() const {
        std::lock_guard lock(mu_);
        return blocked_;
    }

    bool saw_flush() const {
        std::lock_guard lock(mu_);
        return saw_flush_;
    }

    void release() {
        std::lock_guard lock(mu_);
        unblock();
    }

    bool fail_with_no_space() {
        std::lock_guard lock(mu_);
        if (!blocked_) return false;
        fail_ = true;
        unblock();
        return true;
    }

    void release_after_flush() {
        std::lock_guard lock(mu_);
        after_flush_ = true;
    }

private:
    static void unblock() {
        piece_ = -1;
        changed_.notify_all();
    }

    inline static std::mutex mu_;
    inline static std::condition_variable changed_;
    inline static int piece_ = -1;
    inline static bool blocked_ = false;
    inline static bool fail_ = false;
    inline static bool after_flush_ = false;
    inline static bool saw_flush_ = false;
};

}  // namespace seekserve::test
