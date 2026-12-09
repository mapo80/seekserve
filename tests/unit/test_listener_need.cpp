#include <gtest/gtest.h>

#include <vector>

#include "seekserve/listener_need.hpp"

using namespace seekserve;

// While the film waits for a passenger, the passenger's missing pieces are
// asked (app BUG-831, DEC-1080): which ones.
namespace {

constexpr int kPieces = 20;
constexpr int kPieceLength = 16384;
const PieceWindow kNoPlayer{0, 0};

PieceAvailabilityIndex avail() { return PieceAvailabilityIndex(kPieces, kPieceLength, kPieceLength); }

}  // namespace

TEST(ListenerNeedTest, TheFirstMissingPiecesFromTheByteAsked) {
    auto pieces = avail();

    EXPECT_EQ(listener_need_pieces(5, kPieces, kNoPlayer, 2, pieces),
              (std::vector<PieceIndex>{5, 6}));
}

TEST(ListenerNeedTest, ThePiecesHereAreLeftOut) {
    auto pieces = avail();
    pieces.mark_complete(5);
    pieces.mark_complete(6);
    pieces.mark_complete(8);

    EXPECT_EQ(listener_need_pieces(5, kPieces, kNoPlayer, 2, pieces),
              (std::vector<PieceIndex>{7, 9}));
}

TEST(ListenerNeedTest, ThePlayersPiecesAreLeftOut) {
    auto pieces = avail();

    EXPECT_EQ(listener_need_pieces(5, kPieces, PieceWindow{6, 9}, 2, pieces),
              (std::vector<PieceIndex>{5, 9}));
}

TEST(ListenerNeedTest, NeverPastTheEndOfTheFile) {
    auto pieces = avail();

    EXPECT_EQ(listener_need_pieces(17, 19, kNoPlayer, 5, pieces),
              (std::vector<PieceIndex>{17, 18}));
}

TEST(ListenerNeedTest, NoLimitOrNothingMissingAsksNothing) {
    auto pieces = avail();
    EXPECT_TRUE(listener_need_pieces(5, kPieces, kNoPlayer, 0, pieces).empty());

    for (int p = 0; p < kPieces; ++p) pieces.mark_complete(p);
    EXPECT_TRUE(listener_need_pieces(5, kPieces, kNoPlayer, 2, pieces).empty());
}
