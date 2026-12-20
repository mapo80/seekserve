// The trackers a client takes away from a torrent (app SEC-33, BUG-868):
// how two lists compare them and how a magnet loses them.

#include <gtest/gtest.h>

#include "seekserve/tracker_list.hpp"

namespace seekserve {
namespace {

const std::vector<std::string> kList = {
    "http://tracker.one.example:1337/announce",
    "https://tracker.two.example:443/announce",
};

TEST(TrackerListTest, ATrackerComparesWithoutCaseSpacesOrTheLastSlash) {
    EXPECT_EQ(normalize_tracker("  HTTP://Tracker.One.example:1337/announce/ "),
              "http://tracker.one.example:1337/announce");
    EXPECT_TRUE(tracker_listed("HTTP://TRACKER.ONE.EXAMPLE:1337/announce/", kList));
    EXPECT_FALSE(tracker_listed("http://tracker.one.example:1338/announce", kList));
    EXPECT_FALSE(tracker_listed("", kList));
}

TEST(TrackerListTest, AMagnetLosesTheListedTrackersAndKeepsTheRestInOrder) {
    const std::string magnet =
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"
        "&dn=Name&tr=udp%3A%2F%2Fsource.example%3A80"
        "&tr=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce"
        "&x.pe=1.2.3.4%3A5"
        "&tr.2=HTTPS%3A%2F%2FTRACKER.TWO.EXAMPLE%3A443%2Fannounce%2F"
        "&tr=http://source.example/announce";
    EXPECT_EQ(magnet_without_trackers(magnet, kList),
              "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"
              "&dn=Name&tr=udp%3A%2F%2Fsource.example%3A80"
              "&x.pe=1.2.3.4%3A5"
              "&tr=http://source.example/announce");
}

TEST(TrackerListTest, AnUnencodedListedTrackerGoesToo) {
    const std::string magnet =
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"
        "&tr=http://tracker.one.example:1337/announce";
    EXPECT_EQ(magnet_without_trackers(magnet, kList),
              "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567");
}

// The keys libtorrent reads as trackers (`parse_magnet_uri`): `tr`, and `tr.`
// followed by digits or by nothing, in any case.
TEST(TrackerListTest, EveryKeyLibtorrentReadsAsATrackerIsLookedAt) {
    const std::string magnet =
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"
        "&tr.=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce"
        "&TR.07=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce"
        "&Tr=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce"
        "&tr.1.2=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce"
        "&tr.x=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce";
    EXPECT_EQ(magnet_without_trackers(magnet, kList),
              "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"
              "&tr.1.2=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce"
              "&tr.x=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce");
}

TEST(TrackerListTest, OnlyTrackerParametersAreLookedAt) {
    // The same address under another key is not a tracker.
    const std::string magnet =
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"
        "&ws=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce"
        "&tracker=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce";
    EXPECT_EQ(magnet_without_trackers(magnet, kList), magnet);
}

TEST(TrackerListTest, AnythingButAMagnetWithAQueryStaysAsItIs) {
    for (const std::string uri : {"magnet:", "/data/file.torrent",
                                  "https://x.example/?tr=http://tracker.one.example:1337/announce"}) {
        EXPECT_EQ(magnet_without_trackers(uri, kList), uri);
    }
}

TEST(TrackerListTest, AnEmptyListChangesNothing) {
    const std::string magnet =
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"
        "&tr=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce";
    EXPECT_EQ(magnet_without_trackers(magnet, {}), magnet);
}

TEST(TrackerListTest, ABrokenEscapeIsComparedAsWritten) {
    const std::string magnet =
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&tr=http%3"
        "&tr=http%3A%2F%2Ftracker.one.example%3A1337%2Fannounce";
    EXPECT_EQ(magnet_without_trackers(magnet, kList),
              "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&tr=http%3");
}

constexpr const char* kPlain = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567";

// The marks of the client on a magnet (app WORK-53): the trackers it added.
TEST(TrackerListTest, TheMarksSayWhatTheClientAdded) {
    EXPECT_EQ(added_by_client(std::string(kPlain) +
                              "&x.added=http%3A%2F%2Fone.example%2Fa&tr=http://source.example"
                              "&X.Added=http%3A%2F%2Ftwo.example%2Fa"),
              (std::vector<std::string>{"http://one.example/a", "http://two.example/a"}));
}

TEST(TrackerListTest, AnEmptyMarkIsAMarkWithNothingAdded) {
    EXPECT_EQ(added_by_client(std::string(kPlain) + "&x.added="), std::vector<std::string>{});
    EXPECT_EQ(added_by_client(std::string(kPlain) + "&x.added"), std::nullopt);
}

TEST(TrackerListTest, WithoutMarksNothingIsSaid) {
    EXPECT_EQ(added_by_client(std::string(kPlain) + "&x.addedby=a&tr=http://a.example"),
              std::nullopt);
    EXPECT_EQ(added_by_client("/data/file.torrent?x.added=a"), std::nullopt);
}

TEST(TrackerListTest, AMagnetTakesTheMarksItDoesNotHave) {
    const std::string magnet = std::string(kPlain) + "&tr=http://a.example";
    EXPECT_EQ(with_marks_of(magnet, magnet + "&x.added=http%3A%2F%2Fa.example&x.added="),
              magnet + "&x.added=http%3A%2F%2Fa.example&x.added=");
    EXPECT_EQ(with_marks_of(magnet + "&x.added=b", std::string(kPlain) + "&x.added=b&x.added=c"),
              magnet + "&x.added=b&x.added=c");
    EXPECT_EQ(with_marks_of(magnet, magnet), magnet);
}

// A file cannot carry marks: the marked magnet stays, or the metadata of the
// torrent already there would come and nobody would look at the trackers.
TEST(TrackerListTest, AMarkedMagnetIsNotReplacedByAFile) {
    const std::string marked = std::string(kPlain) + "&x.added=b";
    EXPECT_EQ(with_marks_of("/data/file.torrent", marked), marked);
    EXPECT_EQ(with_marks_of("/data/file.torrent", kPlain), "/data/file.torrent");
    EXPECT_EQ(with_marks_of("/data/file.torrent", ""), "/data/file.torrent");
}

}  // namespace
}  // namespace seekserve
