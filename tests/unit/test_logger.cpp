#include <gtest/gtest.h>

#include <boost/core/detail/string_view.hpp>
#include <cstdint>
#include <limits>
#include <string>
#include <string_view>

#include "seekserve/logger.hpp"

namespace seekserve {
namespace {

template <typename... Args>
std::string text(std::string_view format, const Args&... args) {
    const logger::detail::Arg list[] = {logger::detail::Arg(args)...};
    return logger::formatted(format, list, sizeof...(args));
}

TEST(Logger, PutsEachArgumentWhereItGoes) {
    EXPECT_EQ(text("file {} of {}: {}", 3, std::string("abc"), "ready"), "file 3 of abc: ready");
    EXPECT_EQ(text("{}{}", 1, 2), "12");
}

TEST(Logger, WritesEveryTypeTheEngineLogs) {
    EXPECT_EQ(text("{} {}", true, false), "true false");
    EXPECT_EQ(text("{}", std::numeric_limits<std::int64_t>::min()), "-9223372036854775808");
    EXPECT_EQ(text("{}", std::uint16_t{65535}), "65535");
    EXPECT_EQ(text("{}", std::string_view("view")), "view");
    EXPECT_EQ(text("{}", boost::core::string_view("boost's")), "boost's");
    EXPECT_EQ(text("[{}]", static_cast<const char*>(nullptr)), "[]");
}

TEST(Logger, WhatDoesNotMatchStaysAsItIs) {
    EXPECT_EQ(text("one {} two {}", 1), "one 1 two {}");
    EXPECT_EQ(text("none", 1, 2), "none");
    // What an argument says is not looked at again.
    EXPECT_EQ(text("{} {}", "{}", 7), "{} 7");
}

TEST(Logger, SaysOnlyWhatReachesItsLevel) {
    ::testing::internal::CaptureStdout();
    logger::set_level(logger::level::warn);
    logger::info("kept {}", "quiet");
    logger::warn("said {}", 1);
    logger::error("an error");
    logger::set_level(logger::level::info);
    const auto out = ::testing::internal::GetCapturedStdout();

    EXPECT_EQ(out.find("quiet"), std::string::npos);
    EXPECT_NE(out.find("] [warning] said 1\n"), std::string::npos) << out;
    EXPECT_NE(out.find("] [error] an error\n"), std::string::npos) << out;
}

}  // namespace
}  // namespace seekserve
