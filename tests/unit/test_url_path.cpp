#include <gtest/gtest.h>

#include <regex>
#include <string>

#include "seekserve/url_path.hpp"

namespace seekserve {
namespace {

// The regular expressions the servers used say what the answer must be.
TEST(UrlPath, SplitsAsTheRegularExpressionDid) {
    const std::regex before(R"(/api/torrents/([a-fA-F0-9]+)(/.*)?)");
    for (const std::string path :
         {"/api/torrents/abc123", "/api/torrents/ABCdef09/files", "/api/torrents/a/",
          "/api/torrents/a/files/3/select", "/api/torrents/", "/api/torrents", "/api/torrents//x",
          "/api/torrents/xyz", "/api/torrents/abg/files", "/api/torrents/ab cd", "", "/",
          "/api/torrents/a//b", "x/api/torrents/a", "/api/cache"}) {
        std::smatch m;
        const bool matched = std::regex_match(path, m, before);
        const auto parts = split_id(path, "/api/torrents/");
        ASSERT_EQ(parts.has_value(), matched) << path;
        if (!matched) continue;
        EXPECT_EQ(parts->id, m[1].str()) << path;
        EXPECT_EQ(parts->rest, m[2].str()) << path;
    }
}

TEST(UrlPath, TheNumberOfAFileIsDigitsThatFitAnInt) {
    EXPECT_EQ(whole_number("0"), 0);
    EXPECT_EQ(whole_number("007"), 7);
    EXPECT_EQ(whole_number("2147483647"), 2147483647);
    for (const char* bad : {"", "2147483648", "99999999999999999999", "-1", "+1", " 1", "1 ", "1a"}) {
        EXPECT_FALSE(whole_number(bad)) << bad;
    }
}

TEST(UrlPath, TakesWhatIsBetweenTheTwoEnds) {
    EXPECT_EQ(between("/files/12/select", "/files/", "/select"), "12");
    EXPECT_EQ(between("/files//select", "/files/", "/select"), "");
    EXPECT_FALSE(between("/files/select", "/files/", "/select"));
    EXPECT_FALSE(between("/files/12", "/files/", "/select"));
    EXPECT_FALSE(between("/file/12/select", "/files/", "/select"));
}

}  // namespace
}  // namespace seekserve
