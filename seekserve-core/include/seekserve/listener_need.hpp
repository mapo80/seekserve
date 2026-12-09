#pragma once

#include <vector>

#include "seekserve/piece_availability.hpp"
#include "seekserve/types.hpp"

namespace seekserve {

// The pieces the player's deadlines are on: [first, end).
struct PieceWindow {
    PieceIndex first = 0;
    PieceIndex end = 0;

    bool holds(PieceIndex piece) const { return piece >= first && piece < end; }
};

// The pieces a passenger waits for while the film waits for it (app BUG-831,
// DEC-1080): the first `limit` missing pieces from `from` up to `file_end`
// (exclusive). The player's are left out, as a new deadline would replace
// theirs. The limit counts pieces from the byte asked, not the pieces of one
// read: a passenger reads 32 kB at a time.
std::vector<PieceIndex> listener_need_pieces(PieceIndex from, PieceIndex file_end,
                                             PieceWindow player, int limit,
                                             const PieceAvailabilityIndex& avail);

} // namespace seekserve
