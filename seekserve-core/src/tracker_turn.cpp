#include "seekserve/tracker_turn.hpp"

#include <libtorrent/error_code.hpp>
#include <libtorrent/socks5_stream.hpp>

#include <boost/asio/error.hpp>
#include <boost/system/error_code.hpp>

namespace seekserve {
namespace {

// Whether the error says that the tracker was never heard: the network, a
// name not found, the proxy, no answer in time. An answer cut before its
// headers end is `eof`, so it is here; `invalid_tracker_response` is not, a
// whole page that is no tracker's, nor are the errors of TLS.
bool not_reached(const lt::error_code& error) {
    if (error == lt::errors::timed_out) return true;
    const auto& category = error.category();
    return category == boost::system::system_category() ||
           category == boost::system::generic_category() ||
           category == boost::asio::error::get_netdb_category() ||
           category == boost::asio::error::get_addrinfo_category() ||
           category == boost::asio::error::get_misc_category() ||
           category == lt::socks_category();
}

}  // namespace

TrackerTurn tracker_turn(const lt::announce_entry& tracker) {
    bool under_way = false;
    for (const auto& endpoint : tracker.endpoints) {
        for (const auto& announce : endpoint.info_hashes) {
            if (announce.fails > 0 && !not_reached(announce.last_error)) {
                return TrackerTurn::refused;
            }
            under_way = under_way || announce.updating;
        }
    }
    return under_way ? TrackerTurn::under_way : TrackerTurn::ask;
}

TrackerTally tracker_tally(const std::vector<lt::announce_entry>& trackers) {
    TrackerTally tally;
    for (const auto& tracker : trackers) {
        switch (tracker_turn(tracker)) {
            case TrackerTurn::ask: ++tally.ask; break;
            case TrackerTurn::refused: ++tally.refused; break;
            case TrackerTurn::under_way: ++tally.under_way; break;
        }
        bool answered = false;
        for (const auto& endpoint : tracker.endpoints) {
            for (const auto& announce : endpoint.info_hashes) {
                tally.failures += announce.fails;
                answered = answered || (announce.start_sent && announce.fails == 0);
            }
        }
        if (answered) ++tally.answered;
    }
    return tally;
}

}  // namespace seekserve
