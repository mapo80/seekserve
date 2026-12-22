#pragma once

#include <vector>

#include <libtorrent/announce_entry.hpp>

namespace seekserve {

// What to do with a tracker when the client asks for all of them again (app
// BUG-900). libtorrent waits longer after each failure, 17, 55, 117 seconds
// and so on: through Tor the first announces often fail while the circuits
// are being built, and nobody has said to wait that long.
enum class TrackerTurn {
    // Now, or as soon as its own least wait allows when it has answered well.
    ask,
    // It answered with a refusal, which may say when to come back: the wait
    // stays libtorrent's. So does an error nobody here knows.
    refused,
    // A request is on its way.
    under_way,
};

// `tracker` as a torrent gives it. One tracker has an endpoint for each
// address the session listens on: a refusal on any of them counts for all.
TrackerTurn tracker_turn(const lt::announce_entry& tracker);

// The trackers of a torrent in numbers, for the log: nothing says which.
struct TrackerTally {
    int ask = 0;
    int refused = 0;
    int under_way = 0;
    // Those whose last announce went well.
    int answered = 0;
    // Announces failed in a row, all trackers together.
    int failures = 0;
};
TrackerTally tracker_tally(const std::vector<lt::announce_entry>& trackers);

}  // namespace seekserve
