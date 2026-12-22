// Which trackers are asked again when the client wants them all (app
// BUG-900): those that were not reached, never those that refused.

#include <gtest/gtest.h>

#include <libtorrent/announce_entry.hpp>
#include <libtorrent/error_code.hpp>
#include <libtorrent/socks5_stream.hpp>

#include <boost/asio/error.hpp>

#include "seekserve/tracker_turn.hpp"

namespace seekserve {
namespace {

lt::announce_endpoint failed_with(const lt::error_code& error) {
    lt::announce_endpoint endpoint;
    endpoint.info_hashes[lt::protocol_version::V1].fails = 1;
    endpoint.info_hashes[lt::protocol_version::V1].last_error = error;
    return endpoint;
}

lt::announce_entry tracker(std::initializer_list<lt::announce_endpoint> endpoints) {
    lt::announce_entry entry("http://127.0.0.1:1/announce");
    entry.endpoints.assign(endpoints);
    return entry;
}

TEST(TrackerTurnTest, ATrackerNeverAskedOrThatAnsweredWellIsAsked) {
    EXPECT_EQ(tracker_turn(tracker({})), TrackerTurn::ask);
    EXPECT_EQ(tracker_turn(tracker({lt::announce_endpoint{}})), TrackerTurn::ask);
}

TEST(TrackerTurnTest, ATrackerNotReachedIsAsked) {
    const lt::error_code errors[] = {
        lt::errors::timed_out,
        make_error_code(boost::system::errc::connection_refused),
        lt::error_code(ECONNRESET, boost::system::system_category()),
        boost::asio::error::eof,
        boost::asio::error::host_not_found,
        boost::asio::error::service_not_found,
        lt::error_code(lt::socks_error::general_failure, lt::socks_category()),
    };
    for (const auto& error : errors) {
        EXPECT_EQ(tracker_turn(tracker({failed_with(error)})), TrackerTurn::ask)
            << error.category().name() << " " << error.message();
    }
}

TEST(TrackerTurnTest, ARefusalOrAnUnknownErrorIsLeftToLibtorrent) {
    const lt::error_code errors[] = {
        lt::errors::tracker_failure,
        lt::error_code(503, lt::http_category()),
        lt::error_code(429, lt::http_category()),
        lt::errors::invalid_tracker_response,
    };
    for (const auto& error : errors) {
        EXPECT_EQ(tracker_turn(tracker({failed_with(error)})), TrackerTurn::refused)
            << error.category().name() << " " << error.message();
    }
}

TEST(TrackerTurnTest, ARefusalOnOneAddressCountsForAll) {
    const auto refused = failed_with(lt::errors::tracker_failure);
    const auto unreached = failed_with(lt::errors::timed_out);
    EXPECT_EQ(tracker_turn(tracker({unreached, refused})), TrackerTurn::refused);
    EXPECT_EQ(tracker_turn(tracker({refused, unreached})), TrackerTurn::refused);
}

TEST(TrackerTurnTest, ARequestOnItsWayIsNotRepeated) {
    auto endpoint = failed_with(lt::errors::timed_out);
    endpoint.info_hashes[lt::protocol_version::V1].updating = true;
    EXPECT_EQ(tracker_turn(tracker({endpoint})), TrackerTurn::under_way);
}

// An old error stays written after the tracker has answered well.
TEST(TrackerTurnTest, AnErrorOfBeforeDoesNotCount) {
    auto endpoint = failed_with(lt::errors::tracker_failure);
    endpoint.info_hashes[lt::protocol_version::V1].fails = 0;
    EXPECT_EQ(tracker_turn(tracker({endpoint})), TrackerTurn::ask);
}

TEST(TrackerTurnTest, TheTallySaysWhatTheRequestsBeforeCameTo) {
    auto answered = lt::announce_endpoint{};
    answered.info_hashes[lt::protocol_version::V1].start_sent = true;
    auto unreached = failed_with(lt::errors::timed_out);
    unreached.info_hashes[lt::protocol_version::V1].fails = 3;
    // It had answered, before it could not be reached.
    unreached.info_hashes[lt::protocol_version::V1].start_sent = true;
    const auto tally = tracker_tally({tracker({}), tracker({answered}), tracker({unreached}),
                                      tracker({failed_with(lt::errors::tracker_failure)})});
    EXPECT_EQ(tally.ask, 3);
    EXPECT_EQ(tally.refused, 1);
    EXPECT_EQ(tally.under_way, 0);
    EXPECT_EQ(tally.answered, 1);
    EXPECT_EQ(tally.failures, 4);
}

}  // namespace
}  // namespace seekserve
