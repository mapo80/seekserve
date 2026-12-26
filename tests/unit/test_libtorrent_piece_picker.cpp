// Piece counts around the final write (app BUG-899) and file priorities (patch 0014).

#include <gtest/gtest.h>

#include <libtorrent/aux_/piece_picker.hpp>
#include <libtorrent/aux_/torrent_peer.hpp>
#include <libtorrent/bitfield.hpp>
#include <libtorrent/download_priority.hpp>
#include <libtorrent/performance_counters.hpp>
#include <libtorrent/socket.hpp>
#include <libtorrent/units.hpp>

#include <vector>

namespace {

constexpr int kBlock = 16 * 1024;
constexpr int kBlocks = 2;
constexpr int kPieces = 3;

// A piece whose hash is right before its last block is on disk: libtorrent has
// it already, and its file is chosen or left at that moment.
class LibtorrentPiecePicker : public ::testing::Test {
protected:
    static constexpr lt::piece_index_t kBetween{1};

    void SetUp() override { picker_.inc_refcount_all(&peer_); }

    void choose(lt::piece_index_t piece, bool wanted) {
        picker_.set_piece_priority(piece, wanted ? lt::default_priority : lt::dont_download);
    }

    void ask_and_write(lt::piece_index_t piece) {
        for (int b = 0; b < kBlocks; ++b) {
            picker_.mark_as_downloading({piece, b}, &peer_);
            picker_.mark_as_writing({piece, b}, &peer_);
        }
    }

    // The hash comes before the last block is written.
    void pass_before_the_last_write(lt::piece_index_t piece) {
        ask_and_write(piece);
        picker_.mark_as_finished({piece, 0}, &peer_);
        picker_.piece_passed(piece);
        ASSERT_TRUE(picker_.have_piece(piece));
        ASSERT_FALSE(picker_.is_finished());
    }

    void last_write(lt::piece_index_t piece) {
        picker_.mark_as_finished({piece, kBlocks - 1}, &peer_);
    }

    void bring(lt::piece_index_t piece) {
        ask_and_write(piece);
        picker_.piece_passed(piece);
        for (int b = 0; b < kBlocks; ++b) picker_.mark_as_finished({piece, b}, &peer_);
    }

    // Three pieces fit in the requested contiguous read. The picker may
    // expand to whole pieces, but their order must respect file priorities.
    std::vector<lt::piece_block> contiguous(int requested) {
        lt::typed_bitfield<lt::piece_index_t> have(kPieces, true);
        std::vector<lt::piece_block> picked;
        lt::counters counters;
        picker_.pick_pieces(have, picked, requested, kPieces * kBlocks, nullptr,
                            lt::aux::piece_picker::rarest_first, {}, 1, counters);
        return picked;
    }

    lt::aux::ipv4_peer peer_{lt::tcp::endpoint{}, false, {}};
    lt::aux::piece_picker picker_{std::int64_t{kPieces} * kBlocks * kBlock, kBlocks * kBlock};
};

// Left out at that moment, it took another wanted piece out of the count: the
// torrent was finished with that one still to come.
TEST_F(LibtorrentPiecePicker, APieceLeftOutBeforeItsLastWriteDoesNotFinishTheOthers) {
    choose(lt::piece_index_t{2}, false);
    pass_before_the_last_write(kBetween);

    choose(kBetween, false);
    EXPECT_FALSE(picker_.is_finished());
    last_write(kBetween);
    EXPECT_FALSE(picker_.is_finished());

    bring(lt::piece_index_t{0});
    EXPECT_TRUE(picker_.is_finished());
}

// Wanted again at that moment, it asked for one piece more than there are: the
// torrent never finished.
TEST_F(LibtorrentPiecePicker, APieceWantedBeforeItsLastWriteLetsTheTorrentFinish) {
    choose(lt::piece_index_t{2}, false);
    ask_and_write(kBetween);
    choose(kBetween, false);
    picker_.mark_as_finished({kBetween, 0}, &peer_);
    picker_.piece_passed(kBetween);

    choose(kBetween, true);
    last_write(kBetween);

    bring(lt::piece_index_t{0});
    EXPECT_TRUE(picker_.is_finished());
}

// Patch 0014. A contiguous run at the edge of a reader's file must not
// enqueue the following episode ahead of another piece of the reader.
TEST_F(LibtorrentPiecePicker, AContiguousReadStopsAtBothPriorityBoundaries) {
    picker_.set_piece_priority(kBetween, lt::top_priority);
    const auto picked = contiguous(1);
    ASSERT_EQ(picked.size(), kBlocks);
    for (const auto& block : picked) EXPECT_EQ(block.piece_index, kBetween);
}

TEST_F(LibtorrentPiecePicker, AReadFillsFromTheOtherHighPriorityPieceFirst) {
    picker_.set_piece_priority(lt::piece_index_t{0}, lt::top_priority);
    picker_.set_piece_priority(lt::piece_index_t{2}, lt::top_priority);
    const auto picked = contiguous(2 * kBlocks);
    ASSERT_EQ(picked.size(), 2 * kBlocks);
    for (const auto& block : picked) EXPECT_NE(block.piece_index, kBetween);
    EXPECT_NE(picked.front().piece_index, picked.back().piece_index);
}

TEST_F(LibtorrentPiecePicker, EqualPriorityPiecesStayContiguous) {
    const auto picked = contiguous(1);
    ASSERT_EQ(picked.size(), kPieces * kBlocks);
    for (int i = 0; i < kPieces * kBlocks; ++i) {
        EXPECT_EQ(picked[i].piece_index, lt::piece_index_t{i / kBlocks});
        EXPECT_EQ(picked[i].block_index, i % kBlocks);
    }
}

TEST_F(LibtorrentPiecePicker, TheBackgroundCanFillAnOtherwiseShortRead) {
    picker_.set_piece_priority(kBetween, lt::top_priority);
    const auto picked = contiguous(kPieces * kBlocks);
    ASSERT_EQ(picked.size(), kPieces * kBlocks);
    for (int i = 0; i < kBlocks; ++i) EXPECT_EQ(picked[i].piece_index, kBetween);
    for (int i = kBlocks; i < kPieces * kBlocks; ++i) EXPECT_NE(picked[i].piece_index, kBetween);
}

}  // namespace
