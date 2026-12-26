#pragma once

#include <mutex>
#include <optional>
#include <chrono>
#include <vector>

#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_status.hpp>

#include "seekserve/types.hpp"
#include "seekserve/config.hpp"
#include "seekserve/piece_availability.hpp"
#include "seekserve/byte_range_mapper.hpp"
#include "seekserve/listener_need.hpp"

namespace seekserve {

class StreamingScheduler {
public:
    StreamingScheduler(SchedulerConfig config,
                       PieceAvailabilityIndex& avail,
                       ByteRangeMapper& mapper);

    // Called on each HTTP Range request. Maps bytes → pieces and sets deadlines.
    // True for a new place to read from: the first request, or a jump
    // farther than the hot window (app BUG-228, DEC-656).
    bool on_range_request(const ByteRange& range, lt::torrent_handle& handle);

    // A passenger read with need=1 found nothing at `range` (app BUG-831,
    // DEC-1080): its first `listener_need_pieces` missing pieces, outside the
    // player's deadlines, get `listener_need_deadline`. The player's position,
    // its new place and its seek boost stay as they are. The pieces asked.
    // While no reader ever came the passenger leads (app BUG-895): its pieces
    // are the only ones with a deadline, for `listener_lead` after its last
    // read. libtorrent serves deadlines by age and in parallel: with a window
    // of 25 renewed at each tick, slow peers complete none of them, and a
    // passenger's own pieces past the window, older, go before its first.
    std::vector<PieceIndex> on_listener_need(const ByteRange& range, lt::torrent_handle& handle);

    // Called when a piece finishes downloading.
    void on_piece_complete(PieceIndex piece);

    // Periodic evaluation (1s). Updates mode, detects stalls, adjusts deadlines.
    void tick(lt::torrent_handle& handle, const lt::torrent_status& status);

    StreamMode current_mode() const;

    // Accessors for testing / observability
    PieceIndex playhead_piece() const;
    int active_deadlines() const;
    bool is_seek_boosting() const;
    int stall_count() const;

private:
    // The engine primes deadlines before publishing a new reader.
    friend class SeekServeEngine;
    void set_deadlines(lt::torrent_handle& h);
    int urgent_pieces() const;
    bool passenger_leads(lt::torrent_handle& h);
    void end_lead(lt::torrent_handle& h);
    std::vector<PieceIndex> lead_with_passenger(lt::torrent_handle& h);
    void release(lt::torrent_handle& h, const std::vector<PieceIndex>& pieces);
    void release_deadlines_from(lt::torrent_handle& h, PieceIndex first);
    void evaluate_mode_switch(const lt::torrent_status& status);

    SchedulerConfig config_;
    PieceAvailabilityIndex& avail_;
    ByteRangeMapper& mapper_;

    StreamMode mode_ = StreamMode::StreamingFirst;
    PieceIndex playhead_piece_{0};
    int active_deadlines_{0};
    // The pieces set_deadlines went over since the last jump, but for those
    // it released: every missing one there has a deadline of the player's.
    PieceWindow deadlines_;
    // One non-contiguous deadline during MP4 startup. It counts against
    // the same budget as the contiguous window.
    std::optional<PieceIndex> startup_index_;
    // Bytes a second of the download at the last tick; 0 before it.
    std::int64_t download_rate_{0};

    // Seek boost state
    bool seek_boosting_{false};
    std::chrono::steady_clock::time_point seek_boost_start_;
    // Whether a range request came already: the first one is a new place.
    bool requested_ = false;

    // Where the passenger that leads read last, and when; none without it.
    std::optional<PieceIndex> passenger_from_;
    std::chrono::steady_clock::time_point passenger_at_{};
    // The pieces that have a deadline for it.
    std::vector<PieceIndex> passenger_pieces_;

    int stall_count_{0};
    mutable std::mutex mu_;
};

} // namespace seekserve
