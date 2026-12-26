#include <gtest/gtest.h>
#include <thread>
#include <chrono>

#include <cstring>
#include <filesystem>
#include <string>

#include <libtorrent/download_priority.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_status.hpp>

#include "seekserve/streaming_scheduler.hpp"
#include "seekserve/piece_availability.hpp"
#include "seekserve/byte_range_mapper.hpp"
#include "seekserve/config.hpp"

using namespace seekserve;

// Shared libtorrent session and torrent handle for all scheduler tests.
// A real session is needed because set_piece_deadline() requires a valid handle.
class StreamingSchedulerTest : public ::testing::Test {
protected:
    static constexpr int kPieceLength = 256 * 1024;               // 256 KB
    static constexpr std::int64_t kFileSize = 10 * 1024 * 1024;   // 10 MB → 40 pieces

    static std::shared_ptr<const lt::torrent_info> s_ti;
    static std::unique_ptr<lt::session> s_session;
    static lt::torrent_handle s_handle;

    static void SetUpTestSuite() {
        std::vector<lt::create_file_entry> files;
        files.emplace_back("test.mp4", kFileSize);

        lt::create_torrent ct(std::move(files), kPieceLength, lt::create_torrent::v1_only);
        int np = ct.num_pieces();
        lt::sha1_hash dummy;
        std::memset(dummy.data(), 0x42, dummy.size());
        for (int i = 0; i < np; ++i) {
            ct.set_hash(lt::piece_index_t{i}, dummy);
        }

        auto buf = ct.generate_buf();
        auto atp = lt::load_torrent_buffer(buf);
        s_ti = atp.ti;
        ASSERT_TRUE(s_ti) << "Failed to create torrent_info";

        lt::settings_pack sp;
        sp.set_int(lt::settings_pack::alert_mask, 0);
        sp.set_bool(lt::settings_pack::enable_dht, false);
        sp.set_bool(lt::settings_pack::enable_lsd, false);
        sp.set_bool(lt::settings_pack::enable_natpmp, false);
        sp.set_bool(lt::settings_pack::enable_upnp, false);
        s_session = std::make_unique<lt::session>(sp);

        atp.save_path = (std::filesystem::temp_directory_path() / "seekserve_test").string();
        s_handle = s_session->add_torrent(atp);
    }

    static void TearDownTestSuite() {
        if (s_session) {
            s_session->remove_torrent(s_handle);
            s_session.reset();
        }
        s_ti.reset();
    }

    // The pieces of the next four seconds, at least 1 MB of them.
    static SchedulerConfig urgent_for_four_seconds() {
        SchedulerConfig cfg;
        cfg.hot_window_pieces = 5;
        cfg.lookahead_pieces = 20;
        cfg.seek_boost_pieces = 0;
        cfg.stall_count_threshold = 100;  // the mode stays as it starts
        cfg.urgent_horizon = std::chrono::seconds(4);
        cfg.urgent_floor_bytes = 1024 * 1024;
        return cfg;
    }

    // libtorrent sets a file's priority on its disk thread.
    static bool comes_to(lt::file_index_t file, lt::download_priority_t priority) {
        for (int i = 0; i < 200 && s_handle.file_priority(file) != priority; ++i) {
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
        return s_handle.file_priority(file) == priority;
    }

    static void tick_at(StreamingScheduler& sched, int bytes_per_second) {
        lt::torrent_status status{};
        status.download_rate = bytes_per_second;
        sched.tick(s_handle, status);
    }

    void SetUp() override {
        int np = s_ti->num_pieces();
        int last = static_cast<int>(
            kFileSize - static_cast<std::int64_t>(np - 1) * kPieceLength);
        avail_ = std::make_unique<PieceAvailabilityIndex>(np, kPieceLength, last);
        mapper_ = std::make_unique<ByteRangeMapper>(s_ti->layout(), 0);
    }

    StreamingScheduler make_scheduler(SchedulerConfig cfg = {}) {
        return StreamingScheduler(cfg, *avail_, *mapper_);
    }

    static PieceIndex piece_for_byte(std::int64_t byte_offset) {
        return static_cast<PieceIndex>(byte_offset / kPieceLength);
    }

    std::unique_ptr<PieceAvailabilityIndex> avail_;
    std::unique_ptr<ByteRangeMapper> mapper_;
};

std::shared_ptr<const lt::torrent_info> StreamingSchedulerTest::s_ti;
std::unique_ptr<lt::session> StreamingSchedulerTest::s_session;
lt::torrent_handle StreamingSchedulerTest::s_handle;

// ─── Initial state ──────────────────────────────────────────────────────────

TEST_F(StreamingSchedulerTest, InitialState) {
    auto sched = make_scheduler();

    EXPECT_EQ(sched.current_mode(), StreamMode::StreamingFirst);
    EXPECT_EQ(sched.playhead_piece(), mapper_->first_piece());
    EXPECT_EQ(sched.active_deadlines(), 0);
    EXPECT_FALSE(sched.is_seek_boosting());
    EXPECT_EQ(sched.stall_count(), 0);
}

// ─── Playhead tracking ─────────────────────────────────────────────────────

TEST_F(StreamingSchedulerTest, PlayheadTracksRangeRequest) {
    auto sched = make_scheduler();

    // Request at byte 1 MB → piece 4
    ByteRange range{1024 * 1024, 1024 * 1024 + 1000};
    sched.on_range_request(range, s_handle);

    EXPECT_EQ(sched.playhead_piece(), piece_for_byte(1024 * 1024));
}

TEST_F(StreamingSchedulerTest, PlayheadUpdatesOnSubsequentRequests) {
    auto sched = make_scheduler();

    sched.on_range_request(ByteRange{0, 1000}, s_handle);
    EXPECT_EQ(sched.playhead_piece(), 0);

    // Move to byte 512 KB → piece 2
    sched.on_range_request(ByteRange{512 * 1024, 512 * 1024 + 1000}, s_handle);
    EXPECT_EQ(sched.playhead_piece(), 2);
}

// ─── Seek detection ─────────────────────────────────────────────────────────

// A new place to read from: the first request, then a jump far away; a
// request near the playhead is the same place (app BUG-228, DEC-656).
TEST_F(StreamingSchedulerTest, TheFirstRequestAndAFarJumpAreANewPlace) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    auto sched = make_scheduler(cfg);

    EXPECT_TRUE(sched.on_range_request(ByteRange{0, 100}, s_handle));
    EXPECT_FALSE(sched.on_range_request(ByteRange{512 * 1024, 512 * 1024 + 100}, s_handle));
    EXPECT_TRUE(sched.on_range_request(ByteRange{8 * 1024 * 1024, 8 * 1024 * 1024 + 100},
                                       s_handle));
}


TEST_F(StreamingSchedulerTest, SmallMoveNoSeekBoost) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_FALSE(sched.is_seek_boosting());

    // Move forward by 2 pieces (< hot_window=5) → no seek
    std::int64_t offset = 2LL * kPieceLength;
    sched.on_range_request(ByteRange{offset, offset + 100}, s_handle);
    EXPECT_FALSE(sched.is_seek_boosting());
}

TEST_F(StreamingSchedulerTest, LargeForwardJumpTriggersSeekBoost) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);

    // Jump forward by 20 pieces (> hot_window=5) → seek boost
    std::int64_t offset = 20LL * kPieceLength;
    sched.on_range_request(ByteRange{offset, offset + 100}, s_handle);
    EXPECT_TRUE(sched.is_seek_boosting());
}

TEST_F(StreamingSchedulerTest, BackwardSeekTriggersBoost) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    auto sched = make_scheduler(cfg);

    // Start at piece 20
    std::int64_t start = 20LL * kPieceLength;
    sched.on_range_request(ByteRange{start, start + 100}, s_handle);

    // Jump back to piece 0 (distance 20 > 5) → seek boost
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_TRUE(sched.is_seek_boosting());
}

TEST_F(StreamingSchedulerTest, SeekBoostExpires) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    cfg.seek_boost_duration_ms = 10;  // very short for testing
    auto sched = make_scheduler(cfg);

    // Trigger seek boost
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    std::int64_t far = 20LL * kPieceLength;
    sched.on_range_request(ByteRange{far, far + 100}, s_handle);
    EXPECT_TRUE(sched.is_seek_boosting());

    // Wait for boost to expire
    std::this_thread::sleep_for(std::chrono::milliseconds(20));

    lt::torrent_status status{};
    status.download_rate = 1'000'000;
    sched.tick(s_handle, status);

    EXPECT_FALSE(sched.is_seek_boosting());
}

// ─── Deadlines ──────────────────────────────────────────────────────────────

TEST_F(StreamingSchedulerTest, OnRangeRequestSetsDeadlines) {
    auto sched = make_scheduler();

    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_GT(sched.active_deadlines(), 0);
}

TEST_F(StreamingSchedulerTest, DeadlinesRespectBudget) {
    SchedulerConfig cfg;
    cfg.deadline_budget = 5;
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_LE(sched.active_deadlines(), cfg.deadline_budget);
}

TEST_F(StreamingSchedulerTest, NoPendingDeadlinesWhenAllComplete) {
    auto sched = make_scheduler();

    int np = s_ti->num_pieces();
    for (int i = 0; i < np; ++i) {
        avail_->mark_complete(i);
    }

    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_EQ(sched.active_deadlines(), 0);
}

// Slow peers complete none of thirty urgent pieces, and the one the player
// waits for is not even asked while their queues are full of the others (app
// BUG-897). Pieces of 256 KB here.
TEST_F(StreamingSchedulerTest, OnlyWhatTheDownloadBringsSoonIsUrgent) {
    auto sched = make_scheduler(urgent_for_four_seconds());
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_EQ(sched.active_deadlines(), 4) << "no speed yet: the floor";

    tick_at(sched, 100'000);
    EXPECT_EQ(sched.active_deadlines(), 4) << "0.4 MB: the floor";
    tick_at(sched, 512 * 1024);
    EXPECT_EQ(sched.active_deadlines(), 8) << "2 MB";
    tick_at(sched, 50'000'000);
    EXPECT_EQ(sched.active_deadlines(), 25) << "as many as without the limit";
}

TEST_F(StreamingSchedulerTest, ThePieceAfterThePlayersIsAlwaysUrgent) {
    auto cfg = urgent_for_four_seconds();
    cfg.urgent_floor_bytes = 1;
    auto sched = make_scheduler(cfg);
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_EQ(sched.active_deadlines(), 2);
}

TEST_F(StreamingSchedulerTest, WithNoHorizonTheUrgentPiecesAreAsBefore) {
    auto cfg = urgent_for_four_seconds();
    cfg.urgent_horizon = std::chrono::milliseconds(0);
    auto sched = make_scheduler(cfg);
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    tick_at(sched, 100'000);
    EXPECT_EQ(sched.active_deadlines(), 25);
}

// libtorrent keeps a deadline until it is taken away: older than the new
// ones, it would go first.
TEST_F(StreamingSchedulerTest, APieceThatLeavesTheWindowIsUrgentNoMore) {
    auto sched = make_scheduler(urgent_for_four_seconds());
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    tick_at(sched, 50'000'000);
    ASSERT_EQ(s_handle.piece_priority(lt::piece_index_t{24}), lt::top_priority);

    tick_at(sched, 100'000);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{3}), lt::top_priority);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{4}), lt::default_priority);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{24}), lt::default_priority);
}

// With a file behind it the player's has a higher priority: a piece put back
// at the default one would come after the rest of the film.
TEST_F(StreamingSchedulerTest, APieceThatLeavesTheWindowKeepsTheFilesPriority) {
    const lt::file_index_t file{0};
    s_handle.file_priority(file, lt::download_priority_t{6});
    ASSERT_TRUE(comes_to(file, lt::download_priority_t{6}));
    auto sched = make_scheduler(urgent_for_four_seconds());
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    tick_at(sched, 50'000'000);

    tick_at(sched, 100'000);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{24}), lt::download_priority_t{6});

    s_handle.file_priority(file, lt::default_priority);
    ASSERT_TRUE(comes_to(file, lt::default_priority));
}

// Two readers a few pieces apart: the window follows the last one, and the
// other still waits for its piece.
TEST_F(StreamingSchedulerTest, APieceJustBehindThePlayheadStaysUrgent) {
    auto sched = make_scheduler(urgent_for_four_seconds());
    sched.on_range_request(ByteRange{10 * kPieceLength, 10 * kPieceLength + 100}, s_handle);
    sched.on_range_request(ByteRange{13 * kPieceLength, 13 * kPieceLength + 100}, s_handle);
    tick_at(sched, 100'000);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{10}), lt::top_priority);

    sched.on_range_request(ByteRange{30 * kPieceLength, 30 * kPieceLength + 100}, s_handle);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{10}), lt::default_priority)
        << "nobody reads there after a jump";
}

// The deadlines go all at once at a jump, and leave the low priority.
TEST_F(StreamingSchedulerTest, ThePiecesLeftBehindByAJumpAreDownloadedAsTheOthers) {
    auto sched = make_scheduler(urgent_for_four_seconds());
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    sched.on_range_request(ByteRange{20 * kPieceLength, 20 * kPieceLength + 100}, s_handle);

    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{2}), lt::default_priority);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{20}), lt::top_priority);
}

// Prefetching the lookahead when libtorrent has no time-critical piece
// cancels every outstanding request: it waits until the hot window needs a
// piece, unless earlier deadlines are still pending.
TEST_F(StreamingSchedulerTest, LookaheadWaitsWhileTheHotWindowIsDownloaded) {
    auto sched = make_scheduler();
    for (int i = 0; i < 5; ++i) avail_->mark_complete(i);

    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_EQ(sched.active_deadlines(), 0);
}

TEST_F(StreamingSchedulerTest, LookaheadFollowsWhenTheHotWindowNeedsAPiece) {
    auto sched = make_scheduler();
    for (int i = 0; i < 4; ++i) avail_->mark_complete(i);

    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_GT(sched.active_deadlines(), 1);
}

TEST_F(StreamingSchedulerTest, PendingDeadlinesKeepTheLookaheadGoing) {
    auto sched = make_scheduler();
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    ASSERT_GT(sched.active_deadlines(), 5);

    for (int i = 0; i < 5; ++i) {
        avail_->mark_complete(i);
        sched.on_piece_complete(i);
    }
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_GT(sched.active_deadlines(), 0);
}

TEST_F(StreamingSchedulerTest, OnPieceCompleteDecrementsActiveDeadlines) {
    auto sched = make_scheduler();

    sched.on_range_request(ByteRange{0, 100}, s_handle);
    int before = sched.active_deadlines();
    ASSERT_GT(before, 0);

    PieceIndex playhead = sched.playhead_piece();
    sched.on_piece_complete(playhead);

    EXPECT_EQ(sched.active_deadlines(), before - 1);
}

TEST_F(StreamingSchedulerTest, OnPieceCompleteBeforePlayheadNoEffect) {
    auto sched = make_scheduler();

    // Move playhead to piece 10
    std::int64_t offset = 10LL * kPieceLength;
    sched.on_range_request(ByteRange{offset, offset + 100}, s_handle);
    int deadlines = sched.active_deadlines();

    // Complete a piece before playhead → no change
    sched.on_piece_complete(0);
    EXPECT_EQ(sched.active_deadlines(), deadlines);
}

TEST_F(StreamingSchedulerTest, DeadlinesNearEndOfFile) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 10;
    cfg.lookahead_pieces = 20;
    auto sched = make_scheduler(cfg);

    // Place playhead at last 2 pieces
    int np = s_ti->num_pieces();
    std::int64_t offset = static_cast<std::int64_t>(np - 2) * kPieceLength;
    sched.on_range_request(ByteRange{offset, offset + 100}, s_handle);

    // Deadlines can't exceed remaining incomplete pieces
    EXPECT_LE(sched.active_deadlines(), 2);
}

// ─── Stall detection ────────────────────────────────────────────────────────

TEST_F(StreamingSchedulerTest, StallIncreasesWhenPlayheadIncomplete) {
    auto sched = make_scheduler();
    sched.on_range_request(ByteRange{0, 100}, s_handle);

    lt::torrent_status status{};
    status.download_rate = 1'000'000;

    sched.tick(s_handle, status);
    EXPECT_EQ(sched.stall_count(), 1);

    sched.tick(s_handle, status);
    EXPECT_EQ(sched.stall_count(), 2);
}

TEST_F(StreamingSchedulerTest, StallResetsWhenPlayheadComplete) {
    auto sched = make_scheduler();
    sched.on_range_request(ByteRange{0, 100}, s_handle);

    lt::torrent_status status{};
    status.download_rate = 1'000'000;

    sched.tick(s_handle, status);
    sched.tick(s_handle, status);
    EXPECT_EQ(sched.stall_count(), 2);

    avail_->mark_complete(sched.playhead_piece());
    sched.tick(s_handle, status);
    EXPECT_EQ(sched.stall_count(), 0);
}

// ─── Mode switching ─────────────────────────────────────────────────────────

TEST_F(StreamingSchedulerTest, StreamingFirstToDownloadAssist) {
    SchedulerConfig cfg;
    cfg.stall_count_threshold = 3;
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_EQ(sched.current_mode(), StreamMode::StreamingFirst);

    lt::torrent_status status{};
    status.download_rate = 1'000'000;

    for (int i = 0; i < cfg.stall_count_threshold; ++i) {
        sched.tick(s_handle, status);
    }

    EXPECT_EQ(sched.current_mode(), StreamMode::DownloadAssist);
}

TEST_F(StreamingSchedulerTest, DownloadAssistToDownloadFirst) {
    SchedulerConfig cfg;
    cfg.stall_count_threshold = 2;
    cfg.min_sustained_rate = 500'000;
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);

    lt::torrent_status status{};
    status.download_rate = 100'000;  // below min_sustained_rate

    // Reach DownloadAssist
    for (int i = 0; i < cfg.stall_count_threshold; ++i) {
        sched.tick(s_handle, status);
    }
    ASSERT_EQ(sched.current_mode(), StreamMode::DownloadAssist);

    // Mode switch resets stall_count. Need 2× threshold more ticks.
    for (int i = 0; i < cfg.stall_count_threshold * 2; ++i) {
        sched.tick(s_handle, status);
    }

    EXPECT_EQ(sched.current_mode(), StreamMode::DownloadFirst);
}

TEST_F(StreamingSchedulerTest, DownloadAssistBackToStreamingFirst) {
    SchedulerConfig cfg;
    cfg.stall_count_threshold = 2;
    cfg.min_contiguous_bytes = 2 * kPieceLength;  // 2 pieces worth
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);

    lt::torrent_status status{};
    status.download_rate = 1'000'000;

    // Get to DownloadAssist
    for (int i = 0; i < cfg.stall_count_threshold; ++i) {
        sched.tick(s_handle, status);
    }
    ASSERT_EQ(sched.current_mode(), StreamMode::DownloadAssist);

    // Mark contiguous pieces from playhead to satisfy min_contiguous_bytes
    PieceIndex playhead = sched.playhead_piece();
    int needed = static_cast<int>(cfg.min_contiguous_bytes / kPieceLength) + 1;
    for (int i = 0; i < needed; ++i) {
        avail_->mark_complete(playhead + i);
    }

    // Tick: playhead complete → stall resets, contiguous >= threshold → StreamingFirst
    sched.tick(s_handle, status);
    EXPECT_EQ(sched.current_mode(), StreamMode::StreamingFirst);
}

TEST_F(StreamingSchedulerTest, DownloadFirstToDownloadAssist) {
    SchedulerConfig cfg;
    cfg.stall_count_threshold = 2;
    cfg.min_sustained_rate = 500'000;
    cfg.min_contiguous_bytes = 2 * kPieceLength;
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);

    lt::torrent_status status{};
    status.download_rate = 100'000;  // low rate

    // StreamingFirst → DownloadAssist
    for (int i = 0; i < cfg.stall_count_threshold; ++i) {
        sched.tick(s_handle, status);
    }
    ASSERT_EQ(sched.current_mode(), StreamMode::DownloadAssist);

    // DownloadAssist → DownloadFirst
    for (int i = 0; i < cfg.stall_count_threshold * 2; ++i) {
        sched.tick(s_handle, status);
    }
    ASSERT_EQ(sched.current_mode(), StreamMode::DownloadFirst);

    // Mark contiguous pieces to satisfy threshold
    PieceIndex playhead = sched.playhead_piece();
    int needed = static_cast<int>(cfg.min_contiguous_bytes / kPieceLength) + 1;
    for (int i = 0; i < needed; ++i) {
        avail_->mark_complete(playhead + i);
    }

    sched.tick(s_handle, status);
    EXPECT_EQ(sched.current_mode(), StreamMode::DownloadAssist);
}

// ─── Edge cases ─────────────────────────────────────────────────────────────

TEST_F(StreamingSchedulerTest, MultipleSeeksResetBoost) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    cfg.seek_boost_duration_ms = 5000;  // long so it doesn't expire
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);
    std::int64_t far1 = 20LL * kPieceLength;
    sched.on_range_request(ByteRange{far1, far1 + 100}, s_handle);
    EXPECT_TRUE(sched.is_seek_boosting());
    EXPECT_EQ(sched.playhead_piece(), piece_for_byte(far1));

    // Second seek back to beginning — still boosting
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_TRUE(sched.is_seek_boosting());
    EXPECT_EQ(sched.playhead_piece(), 0);
}

TEST_F(StreamingSchedulerTest, ModeSwitchResetsStallCount) {
    SchedulerConfig cfg;
    cfg.stall_count_threshold = 3;
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);

    lt::torrent_status status{};
    status.download_rate = 1'000'000;

    // Build stalls to trigger mode switch
    for (int i = 0; i < cfg.stall_count_threshold; ++i) {
        sched.tick(s_handle, status);
    }
    ASSERT_EQ(sched.current_mode(), StreamMode::DownloadAssist);

    // Stall count should have been reset on mode switch
    // The tick that caused the switch incremented stall first, then switched and reset.
    // Next tick: stall starts fresh at 0, then increments to 1.
    sched.tick(s_handle, status);
    EXPECT_EQ(sched.stall_count(), 1);
}

// ═══════════════════════════════════════════════════════════════════════════
// Sintel fixture tests — real torrent, file 8 (sintel-2048-stereo_512kb.mp4)
// ═══════════════════════════════════════════════════════════════════════════

class StreamingSchedulerSintelTest : public ::testing::Test {
protected:
    static constexpr FileIndex kFileIdx = 8;
    static constexpr std::int64_t kExpectedFileSize = 77410288;   // 73.8 MB
    static constexpr PieceIndex kExpectedFirstPiece = 1253;
    static constexpr PieceIndex kExpectedEndPiece = 1328;         // 75 pieces

    static std::shared_ptr<const lt::torrent_info> s_ti;
    static std::unique_ptr<lt::session> s_session;
    static lt::torrent_handle s_handle;

    static void SetUpTestSuite() {
        std::string torrent_path = std::string(SEEKSERVE_FIXTURE_DIR)
                                   + "/Sintel_archive.torrent";
        auto atp = lt::load_torrent_file(torrent_path);
        s_ti = atp.ti;
        ASSERT_TRUE(s_ti) << "Failed to load " << torrent_path;

        lt::settings_pack sp;
        sp.set_int(lt::settings_pack::alert_mask, 0);
        sp.set_bool(lt::settings_pack::enable_dht, false);
        sp.set_bool(lt::settings_pack::enable_lsd, false);
        sp.set_bool(lt::settings_pack::enable_natpmp, false);
        sp.set_bool(lt::settings_pack::enable_upnp, false);
        // The archive fixture includes trackers and web seeds. Keep its
        // network traffic on the closed loopback proxy used by the C API tests.
        sp.set_int(lt::settings_pack::proxy_type, lt::settings_pack::socks5);
        sp.set_str(lt::settings_pack::proxy_hostname, "127.0.0.1");
        sp.set_int(lt::settings_pack::proxy_port, 1);
        s_session = std::make_unique<lt::session>(sp);

        atp.save_path = (std::filesystem::temp_directory_path() / "seekserve_test_sintel").string();
        s_handle = s_session->add_torrent(atp);
    }

    static void TearDownTestSuite() {
        if (s_session) {
            s_session->remove_torrent(s_handle);
            s_session.reset();
        }
        s_ti.reset();
    }

    void SetUp() override {
        int np = s_ti->num_pieces();
        int pl = s_ti->piece_length();
        int last = static_cast<int>(
            s_ti->total_size() - static_cast<std::int64_t>(np - 1) * pl);
        avail_ = std::make_unique<PieceAvailabilityIndex>(np, pl, last);
        mapper_ = std::make_unique<ByteRangeMapper>(s_ti->layout(), kFileIdx);
    }

    StreamingScheduler make_scheduler(SchedulerConfig cfg = {}) {
        return StreamingScheduler(cfg, *avail_, *mapper_);
    }

    std::unique_ptr<PieceAvailabilityIndex> avail_;
    std::unique_ptr<ByteRangeMapper> mapper_;
};

std::shared_ptr<const lt::torrent_info> StreamingSchedulerSintelTest::s_ti;
std::unique_ptr<lt::session> StreamingSchedulerSintelTest::s_session;
lt::torrent_handle StreamingSchedulerSintelTest::s_handle;

TEST_F(StreamingSchedulerSintelTest, FixtureSanity) {
    // Verify the torrent fixture matches expectations
    EXPECT_EQ(mapper_->file_size(), kExpectedFileSize);
    EXPECT_EQ(mapper_->first_piece(), kExpectedFirstPiece);
    EXPECT_EQ(mapper_->end_piece(), kExpectedEndPiece);
}

TEST_F(StreamingSchedulerSintelTest, InitialPlayheadAtFileStart) {
    auto sched = make_scheduler();

    // Playhead must start at the first piece of file 8, not piece 0
    EXPECT_EQ(sched.playhead_piece(), kExpectedFirstPiece);
    EXPECT_EQ(sched.current_mode(), StreamMode::StreamingFirst);
}

TEST_F(StreamingSchedulerSintelTest, PlayheadMapsToCorrectPiece) {
    auto sched = make_scheduler();

    // Request at byte 1 MB into the file
    ByteRange range{1024 * 1024, 1024 * 1024 + 1000};
    sched.on_range_request(range, s_handle);

    // Playhead should be within the file's piece range
    PieceIndex ph = sched.playhead_piece();
    EXPECT_GE(ph, kExpectedFirstPiece);
    EXPECT_LT(ph, kExpectedEndPiece);
}

TEST_F(StreamingSchedulerSintelTest, SeekAcrossFileTriggersBoost) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    auto sched = make_scheduler(cfg);

    // Start at beginning of file
    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_FALSE(sched.is_seek_boosting());

    // Seek to ~50 MB into the file (well beyond hot window)
    std::int64_t far = 50LL * 1024 * 1024;
    sched.on_range_request(ByteRange{far, far + 100}, s_handle);
    EXPECT_TRUE(sched.is_seek_boosting());

    PieceIndex ph = sched.playhead_piece();
    EXPECT_GE(ph, kExpectedFirstPiece);
    EXPECT_LT(ph, kExpectedEndPiece);
}

TEST_F(StreamingSchedulerSintelTest, DeadlinesStayWithinFilePieceRange) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    cfg.lookahead_pieces = 20;
    cfg.deadline_budget = 30;
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);

    // With 75 pieces in file and budget=30, we should get up to 25 deadlines
    // (hot=5 + lookahead=20)
    int d = sched.active_deadlines();
    EXPECT_GT(d, 0);
    EXPECT_LE(d, cfg.deadline_budget);
}

TEST_F(StreamingSchedulerSintelTest, NearEndOfFileClampsDeadlines) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 10;
    cfg.lookahead_pieces = 50;
    cfg.deadline_budget = 60;
    auto sched = make_scheduler(cfg);

    // Seek close to end of file — only a few pieces left
    std::int64_t near_end = kExpectedFileSize - 500'000;  // ~500 KB from end
    sched.on_range_request(ByteRange{near_end, near_end + 100}, s_handle);

    // Should have at most 1-2 deadlines (near end of file)
    EXPECT_LE(sched.active_deadlines(), 3);
}

TEST_F(StreamingSchedulerSintelTest, AllFilePiecesCompleteNoDeadlines) {
    auto sched = make_scheduler();

    // Mark only file 8's pieces complete (not all torrent pieces)
    for (PieceIndex p = kExpectedFirstPiece; p < kExpectedEndPiece; ++p) {
        avail_->mark_complete(p);
    }

    sched.on_range_request(ByteRange{0, 100}, s_handle);
    EXPECT_EQ(sched.active_deadlines(), 0);
}

TEST_F(StreamingSchedulerSintelTest, ModeTransitionWithContiguousBuffer) {
    SchedulerConfig cfg;
    cfg.stall_count_threshold = 2;
    // 10 pieces (~10 MB) of contiguous buffer to switch back
    cfg.min_contiguous_bytes = 10LL * s_ti->piece_length();
    auto sched = make_scheduler(cfg);

    sched.on_range_request(ByteRange{0, 100}, s_handle);

    lt::torrent_status status{};
    status.download_rate = 1'000'000;

    // Drive to DownloadAssist
    for (int i = 0; i < cfg.stall_count_threshold; ++i) {
        sched.tick(s_handle, status);
    }
    ASSERT_EQ(sched.current_mode(), StreamMode::DownloadAssist);

    // Mark 12 contiguous pieces from playhead (more than 10 needed)
    PieceIndex ph = sched.playhead_piece();
    for (int i = 0; i < 12; ++i) {
        avail_->mark_complete(ph + i);
    }

    // Tick: playhead complete → stall=0, contiguous >= threshold → back to StreamingFirst
    sched.tick(s_handle, status);
    EXPECT_EQ(sched.current_mode(), StreamMode::StreamingFirst);
}

TEST_F(StreamingSchedulerSintelTest, SimulateVlcAccessPattern) {
    // VLC typical pattern: request byte 0, then EOF probe, then seek to moov atom
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    auto sched = make_scheduler(cfg);

    // 1) Initial request at byte 0
    sched.on_range_request(ByteRange{0, 65535}, s_handle);
    EXPECT_EQ(sched.playhead_piece(), kExpectedFirstPiece);
    EXPECT_FALSE(sched.is_seek_boosting());

    // 2) EOF probe — last byte of file
    sched.on_range_request(ByteRange{kExpectedFileSize - 1, kExpectedFileSize - 1}, s_handle);
    // Jump from first to last piece → seek boost
    EXPECT_TRUE(sched.is_seek_boosting());
    EXPECT_EQ(sched.playhead_piece(), kExpectedEndPiece - 1);

    // 3) Seek to moov atom (~505 KB into file, similar to real VLC behavior)
    sched.on_range_request(ByteRange{505725, 505725 + 65535}, s_handle);
    // This is back near the beginning, another large jump → boost stays on
    EXPECT_TRUE(sched.is_seek_boosting());

    PieceIndex ph = sched.playhead_piece();
    EXPECT_GE(ph, kExpectedFirstPiece);
    EXPECT_LT(ph, kExpectedEndPiece);
    EXPECT_GT(sched.active_deadlines(), 0);
}

// ─── A passenger the film waits for (app BUG-831, DEC-1080) ─────────────────

TEST_F(StreamingSchedulerTest, APassengerNeedAsksNothingWhileOff) {
    auto sched = make_scheduler();

    EXPECT_TRUE(sched.on_listener_need(ByteRange{30 * kPieceLength, 30 * kPieceLength + 100},
                                       s_handle)
                    .empty());
}

TEST_F(StreamingSchedulerTest, APassengerNeedAsksItsPiecesAndLeavesThePlayerAlone) {
    SchedulerConfig cfg;
    cfg.listener_need_pieces = 2;
    cfg.listener_need_deadline = std::chrono::milliseconds(300);
    auto sched = make_scheduler(cfg);

    EXPECT_EQ(sched.on_listener_need(ByteRange{30 * kPieceLength + 10, 30 * kPieceLength + 100},
                                     s_handle),
              (std::vector<PieceIndex>{30, 31}));
    EXPECT_EQ(sched.playhead_piece(), mapper_->first_piece());
    EXPECT_FALSE(sched.is_seek_boosting());
    // The player's first request is still its first: a new place.
    EXPECT_TRUE(sched.on_range_request(ByteRange{0, 100}, s_handle));
    EXPECT_EQ(sched.playhead_piece(), 0);
}

// Nobody watches (app BUG-895): only what the passenger waits for is urgent,
// not the window a player would have, over which slow peers complete nothing.
TEST_F(StreamingSchedulerTest, WithNoPlayerThePassengersPiecesAreTheOnlyUrgentOnes) {
    SchedulerConfig cfg;
    cfg.listener_need_pieces = 2;
    auto sched = make_scheduler(cfg);
    lt::torrent_status status{};
    status.download_rate = 1'000'000;
    sched.tick(s_handle, status);
    ASSERT_GT(sched.active_deadlines(), 2);

    EXPECT_EQ(sched.on_listener_need(ByteRange{0, 100}, s_handle),
              (std::vector<PieceIndex>{0, 1}));
    EXPECT_EQ(sched.active_deadlines(), 2);
    sched.tick(s_handle, status);
    EXPECT_EQ(sched.active_deadlines(), 2) << "the tick brought the window back";
    // A piece with a deadline has the top priority, and libtorrent leaves the
    // lowest on one that lost it: the others are the download's again.
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{0}), lt::top_priority);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{5}), lt::default_priority);

    // The film goes on: the next two, from where the passenger is.
    avail_->mark_complete(0);
    sched.on_piece_complete(0);
    EXPECT_EQ(sched.on_listener_need(ByteRange{kPieceLength, kPieceLength + 100}, s_handle),
              (std::vector<PieceIndex>{1, 2}));
    // The end of the file, read before the rest: those of before go.
    EXPECT_EQ(sched.on_listener_need(ByteRange{30 * kPieceLength, 30 * kPieceLength + 100},
                                     s_handle),
              (std::vector<PieceIndex>{30, 31}));
    EXPECT_EQ(sched.active_deadlines(), 2);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{1}), lt::default_priority);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{30}), lt::top_priority);
}

TEST_F(StreamingSchedulerTest, APlayerThatComesTakesTheLead) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    cfg.lookahead_pieces = 20;
    cfg.listener_need_pieces = 2;
    auto sched = make_scheduler(cfg);
    sched.on_listener_need(ByteRange{30 * kPieceLength, 30 * kPieceLength + 100}, s_handle);

    EXPECT_TRUE(sched.on_range_request(ByteRange{0, 100}, s_handle)) << "its first: a new place";
    EXPECT_EQ(sched.active_deadlines(), 25);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{30}), lt::default_priority)
        << "older than the player's, it would go first";
    EXPECT_EQ(sched.on_listener_need(ByteRange{0, 100}, s_handle),
              (std::vector<PieceIndex>{25, 26}));
    lt::torrent_status status{};
    status.download_rate = 1'000'000;
    sched.tick(s_handle, status);
    EXPECT_EQ(sched.active_deadlines(), 25);
}

// A passenger that went, or that has all it needs for now, leads no more.
TEST_F(StreamingSchedulerTest, APassengerThatAsksNoMoreGivesTheWindowBack) {
    SchedulerConfig cfg;
    cfg.listener_need_pieces = 2;
    cfg.listener_lead = std::chrono::milliseconds(30);
    auto sched = make_scheduler(cfg);
    sched.on_listener_need(ByteRange{30 * kPieceLength, 30 * kPieceLength + 100}, s_handle);
    lt::torrent_status status{};
    status.download_rate = 1'000'000;
    sched.tick(s_handle, status);
    ASSERT_EQ(sched.active_deadlines(), 2);

    std::this_thread::sleep_for(std::chrono::milliseconds(60));
    sched.tick(s_handle, status);
    EXPECT_GT(sched.active_deadlines(), 2);
    EXPECT_EQ(s_handle.piece_priority(lt::piece_index_t{30}), lt::default_priority);
}

TEST_F(StreamingSchedulerTest, APassengerNeedLeavesOutThePlayersDeadlines) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 5;
    cfg.lookahead_pieces = 20;
    cfg.listener_need_pieces = 2;
    auto sched = make_scheduler(cfg);
    sched.on_range_request(ByteRange{0, 100}, s_handle);  // deadlines on 0..24

    EXPECT_EQ(sched.on_listener_need(ByteRange{3 * kPieceLength, 3 * kPieceLength + 100},
                                     s_handle),
              (std::vector<PieceIndex>{25, 26}));
}

// libtorrent's deadlines go at a jump of the player (and at the engine's ask
// first): each read of the passenger asks again.
TEST_F(StreamingSchedulerTest, APassengerNeedAsksAgainAtEachRead) {
    SchedulerConfig cfg;
    cfg.hot_window_pieces = 3;
    cfg.lookahead_pieces = 2;
    cfg.seek_boost_pieces = 0;
    cfg.listener_need_pieces = 2;
    auto sched = make_scheduler(cfg);
    const ByteRange passenger{30 * kPieceLength, 30 * kPieceLength + 100};
    sched.on_range_request(ByteRange{0, 100}, s_handle);

    EXPECT_EQ(sched.on_listener_need(passenger, s_handle), (std::vector<PieceIndex>{30, 31}));
    sched.on_range_request(ByteRange{10 * kPieceLength, 10 * kPieceLength + 100}, s_handle);
    EXPECT_EQ(sched.on_listener_need(passenger, s_handle), (std::vector<PieceIndex>{30, 31}));
}
