#include "seekserve/streaming_scheduler.hpp"

#include <algorithm>
#include <cmath>
#include "seekserve/logger.hpp"

namespace seekserve {

namespace {

// How much later each of the pieces a leading passenger waits for is due.
constexpr std::chrono::milliseconds kBetweenPassengerPieces{50};

// The piece the player is at and the one after it, however big they are.
constexpr int kFewestUrgentPieces = 2;

}  // namespace

StreamingScheduler::StreamingScheduler(SchedulerConfig config,
                                       PieceAvailabilityIndex& avail,
                                       ByteRangeMapper& mapper)
    : config_(config)
    , avail_(avail)
    , mapper_(mapper)
    , seek_boost_start_(std::chrono::steady_clock::now())
{
    playhead_piece_ = mapper_.first_piece();
}

bool StreamingScheduler::on_range_request(const ByteRange& range, lt::torrent_handle& handle) {
    std::lock_guard lock(mu_);

    auto span = mapper_.map(range);
    auto new_playhead = span.first;

    // Detect seek: playhead jumped by more than hot_window_pieces
    auto distance = std::abs(new_playhead - playhead_piece_);
    const bool jumped = distance > config_.hot_window_pieces;
    const bool new_place = jumped || !requested_;
    requested_ = true;
    if (jumped) {
        logger::debug("StreamingScheduler: seek detected, {} → {} (distance={})",
                      playhead_piece_, new_playhead, distance);

        // Clear existing deadlines and activate seek boost
        handle.clear_piece_deadlines();
        release_deadlines_from(handle, deadlines_.first);
        seek_boosting_ = true;
        seek_boost_start_ = std::chrono::steady_clock::now();
    }

    playhead_piece_ = new_playhead;
    // The player leads now: what was urgent for the passenger alone is older
    // than its deadlines, and would go first.
    end_lead(handle);
    set_deadlines(handle);
    return new_place;
}

std::vector<PieceIndex> StreamingScheduler::on_listener_need(const ByteRange& range,
                                                             lt::torrent_handle& handle) {
    std::lock_guard lock(mu_);
    if (config_.listener_need_pieces <= 0) return {};
    auto from = std::max(mapper_.map(range).first, mapper_.first_piece());
    if (!requested_) {
        passenger_from_ = from;
        passenger_at_ = std::chrono::steady_clock::now();
        return lead_with_passenger(handle);
    }
    auto pieces = listener_need_pieces(from, mapper_.end_piece(), deadlines_,
                                       config_.listener_need_pieces, avail_);
    const auto deadline_ms = static_cast<int>(config_.listener_need_deadline.count());
    for (auto p : pieces) handle.set_piece_deadline(lt::piece_index_t{p}, deadline_ms);
    return pieces;
}

void StreamingScheduler::on_piece_complete(PieceIndex piece) {
    std::lock_guard lock(mu_);
    if (piece >= playhead_piece_) {
        if (active_deadlines_ > 0) --active_deadlines_;
    }
}

void StreamingScheduler::tick(lt::torrent_handle& handle, const lt::torrent_status& status) {
    std::lock_guard lock(mu_);

    // Expire seek boost
    if (seek_boosting_) {
        auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - seek_boost_start_).count();
        if (elapsed >= config_.seek_boost_duration_ms) {
            logger::debug("StreamingScheduler: seek boost expired");
            seek_boosting_ = false;
        }
    }

    // Detect stall: playhead piece not complete
    if (!avail_.is_complete(playhead_piece_)) {
        ++stall_count_;
    } else {
        stall_count_ = 0;
    }

    evaluate_mode_switch(status);
    download_rate_ = status.download_rate;
    if (passenger_leads(handle)) {
        lead_with_passenger(handle);
    } else {
        set_deadlines(handle);
    }
}

StreamMode StreamingScheduler::current_mode() const {
    std::lock_guard lock(mu_);
    return mode_;
}

PieceIndex StreamingScheduler::playhead_piece() const {
    std::lock_guard lock(mu_);
    return playhead_piece_;
}

int StreamingScheduler::active_deadlines() const {
    std::lock_guard lock(mu_);
    return active_deadlines_;
}

bool StreamingScheduler::is_seek_boosting() const {
    std::lock_guard lock(mu_);
    return seek_boosting_;
}

int StreamingScheduler::stall_count() const {
    std::lock_guard lock(mu_);
    return stall_count_;
}

bool StreamingScheduler::passenger_leads(lt::torrent_handle& h) {
    if (!passenger_from_) return false;
    if (std::chrono::steady_clock::now() - passenger_at_ < config_.listener_lead) return true;
    end_lead(h);
    return false;
}

void StreamingScheduler::end_lead(lt::torrent_handle& h) {
    release(h, passenger_pieces_);
    passenger_pieces_.clear();
    passenger_from_.reset();
}

std::vector<PieceIndex> StreamingScheduler::lead_with_passenger(lt::torrent_handle& h) {
    const auto pieces = listener_need_pieces(*passenger_from_, mapper_.end_piece(), PieceWindow{},
                                             config_.listener_need_pieces, avail_);
    const auto still = [&](PieceIndex p) {
        return std::find(pieces.begin(), pieces.end(), p) != pieces.end();
    };
    std::vector<PieceIndex> left;
    for (PieceIndex p = deadlines_.first; p < deadlines_.end; ++p) {
        if (!still(p)) left.push_back(p);
    }
    deadlines_ = PieceWindow{};
    if (startup_index_) {
        if (!still(*startup_index_)) left.push_back(*startup_index_);
        startup_index_.reset();
    }
    for (const auto p : passenger_pieces_) {
        if (!still(p)) left.push_back(p);
    }
    release(h, left);
    // One after the other, in the film's order.
    auto deadline = config_.listener_need_deadline;
    for (const auto p : pieces) {
        h.set_piece_deadline(lt::piece_index_t{p}, static_cast<int>(deadline.count()));
        deadline += kBetweenPassengerPieces;
    }
    passenger_pieces_ = pieces;
    active_deadlines_ = static_cast<int>(pieces.size());
    return pieces;
}

// libtorrent leaves the low priority on a piece that lost its deadline: it
// gets its file's again, higher than the others' with a file behind it. A
// piece shared with the next file, asked ahead (`ends_ahead`), loses that
// until it is asked again.
void StreamingScheduler::release(lt::torrent_handle& h, const std::vector<PieceIndex>& pieces) {
    // Asked once, and only when needed: libtorrent's thread answers it.
    std::optional<lt::download_priority_t> priority;
    for (const auto p : pieces) {
        if (avail_.is_complete(p)) continue;
        if (!priority) priority = h.file_priority(lt::file_index_t{mapper_.file_index()});
        h.reset_piece_deadline(lt::piece_index_t{p});
        h.piece_priority(lt::piece_index_t{p}, *priority);
    }
}

void StreamingScheduler::release_deadlines_from(lt::torrent_handle& h, PieceIndex first) {
    std::vector<PieceIndex> left;
    for (PieceIndex p = std::max(first, deadlines_.first); p < deadlines_.end; ++p) {
        left.push_back(p);
    }
    release(h, left);
    deadlines_.end = std::max(deadlines_.first, std::min(first, deadlines_.end));
}

// libtorrent asks for no more urgent blocks while every peer has two seconds
// of them queued: from slow peers thirty pieces at once complete none (app
// BUG-897). A download that is fast needs them all.
int StreamingScheduler::urgent_pieces() const {
    if (config_.urgent_horizon.count() <= 0) return config_.deadline_budget;
    // int64_t and the count's type are not the same on every platform.
    const std::int64_t soon = download_rate_ * config_.urgent_horizon.count() / 1000;
    const auto pieces = std::max(soon, config_.urgent_floor_bytes) / mapper_.piece_length();
    return static_cast<int>(std::clamp<std::int64_t>(
        pieces, kFewestUrgentPieces, std::max(kFewestUrgentPieces, config_.deadline_budget)));
}

void StreamingScheduler::set_deadlines(lt::torrent_handle& h) {
    auto file_first = mapper_.first_piece();
    auto file_end = mapper_.end_piece();  // exclusive

    // Determine effective hot window size (expand during seek boost)
    int hot_size = config_.hot_window_pieces;
    int lookahead_size = config_.lookahead_pieces;

    if (seek_boosting_) {
        hot_size += config_.seek_boost_pieces;
    }

    // Mode-dependent adjustments
    switch (mode_) {
        case StreamMode::StreamingFirst:
            break;
        case StreamMode::DownloadAssist:
            lookahead_size *= 2;
            break;
        case StreamMode::DownloadFirst:
            hot_size = std::max(3, hot_size / 2);
            lookahead_size = hot_size;
            break;
    }

    int deadline_count = 0;
    const int budget = urgent_pieces();
    PieceIndex last_with_deadline = playhead_piece_ - 1;

    // FFmpeg opens the head, then seeks to the moov box in a tail-indexed
    // MP4. Put its last piece between the head (100 ms) and piece two
    // (150 ms). A new playhead takes precedence over this speculation.
    if (startup_index_) {
        if (avail_.is_complete(*startup_index_) || playhead_piece_ != file_first || budget < 2) {
            release(h, {*startup_index_});
            startup_index_.reset();
        } else {
            h.set_piece_deadline(lt::piece_index_t{*startup_index_}, 125);
            ++deadline_count;
        }
    }

    // Hot window: short deadlines (100ms base, +50ms per piece from playhead)
    for (int i = 0; i < hot_size && deadline_count < budget; ++i) {
        PieceIndex p = playhead_piece_ + i;
        if (p < file_first || p >= file_end || p == startup_index_) continue;
        if (avail_.is_complete(p)) continue;

        int deadline_ms = 100 + i * 50;
        h.set_piece_deadline(lt::piece_index_t{p}, deadline_ms);
        ++deadline_count;
        last_with_deadline = p;
    }

    // Lookahead: longer deadlines (2000ms base, +200ms per piece beyond hot).
    // Only while the hot window needs pieces, a seek boost runs or earlier
    // deadlines are still pending: when libtorrent has no time-critical
    // piece, a new deadline cancels every outstanding request on every peer
    // (torrent::set_piece_deadline). As the playhead follows the reader,
    // prefetching a far piece each time it moves on would keep dropping the
    // pipelines of a swarm that is ahead of playback.
    const bool extend = deadline_count > 0 || seek_boosting_ || active_deadlines_ > 0;
    for (int i = 0; extend && i < lookahead_size && deadline_count < budget; ++i) {
        PieceIndex p = playhead_piece_ + hot_size + i;
        if (p < file_first || p >= file_end || p == startup_index_) continue;
        if (avail_.is_complete(p)) continue;

        int deadline_ms = 2000 + i * 200;
        h.set_piece_deadline(lt::piece_index_t{p}, deadline_ms);
        ++deadline_count;
        last_with_deadline = p;
    }

    // The pieces behind the playhead keep theirs until a jump: another reader
    // may wait for one, a few pieces back.
    const PieceIndex end = last_with_deadline + 1;
    release_deadlines_from(h, end);
    PieceIndex first = playhead_piece_;
    if (deadlines_.first < deadlines_.end) first = std::min(first, deadlines_.first);
    while (first < playhead_piece_ && avail_.is_complete(first)) ++first;
    active_deadlines_ = deadline_count;
    deadlines_ = PieceWindow{first, end};
}

void StreamingScheduler::evaluate_mode_switch(const lt::torrent_status& status) {
    auto prev_mode = mode_;

    // Check contiguous buffer from playhead
    auto span = mapper_.map(ByteRange{0, 0});
    auto contig = avail_.contiguous_bytes_from(playhead_piece_, span.first_offset);

    switch (mode_) {
        case StreamMode::StreamingFirst:
            if (stall_count_ >= config_.stall_count_threshold) {
                mode_ = StreamMode::DownloadAssist;
            }
            break;

        case StreamMode::DownloadAssist:
            if (status.download_rate < config_.min_sustained_rate
                && stall_count_ >= config_.stall_count_threshold * 2) {
                mode_ = StreamMode::DownloadFirst;
            }
            if (contig >= config_.min_contiguous_bytes && stall_count_ == 0) {
                mode_ = StreamMode::StreamingFirst;
            }
            break;

        case StreamMode::DownloadFirst:
            if (contig >= config_.min_contiguous_bytes) {
                mode_ = StreamMode::DownloadAssist;
            }
            break;
    }

    if (mode_ != prev_mode) {
        logger::info("StreamingScheduler: mode {} → {}",
                     static_cast<int>(prev_mode), static_cast<int>(mode_));
        stall_count_ = 0;
    }
}

} // namespace seekserve
