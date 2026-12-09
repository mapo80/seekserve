#include "seekserve/listener_need.hpp"

namespace seekserve {

std::vector<PieceIndex> listener_need_pieces(PieceIndex from, PieceIndex file_end,
                                             PieceWindow player, int limit,
                                             const PieceAvailabilityIndex& avail) {
    std::vector<PieceIndex> pieces;
    for (PieceIndex p = from; p < file_end && static_cast<int>(pieces.size()) < limit; ++p) {
        if (player.holds(p) || avail.is_complete(p)) continue;
        pieces.push_back(p);
    }
    return pieces;
}

} // namespace seekserve
