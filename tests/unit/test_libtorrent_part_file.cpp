// SeekServe's libtorrent part file patches (0001, app BUG-202, and 0008).

#include <gtest/gtest.h>

#include <libtorrent/aux_/part_file.hpp>
#include <libtorrent/error_code.hpp>
#include <libtorrent/units.hpp>

#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <string>
#include <utility>
#include <vector>

namespace {

namespace fs = std::filesystem;

constexpr int kPiece = 16 * 1024;

class LibtorrentPartFile : public ::testing::Test {
protected:
    void SetUp() override {
        dir_ = fs::temp_directory_path() /
               ("seekserve-part-file-" + std::to_string(::testing::UnitTest::GetInstance()->random_seed()) +
                "-" + ::testing::UnitTest::GetInstance()->current_test_info()->name());
        fs::remove_all(dir_);
        fs::create_directories(dir_);
    }

    void TearDown() override {
        std::error_code ec;
        fs::remove_all(dir_, ec);
    }

    fs::path dir_;
};

// Two files share piece 1: the first ends in its middle, the second starts
// there. The piece came while the second file was wanted and the first was
// not, so only the first file's half is in the part file. Exporting the
// second file finds nothing of it there: no error, nothing copied.
TEST_F(LibtorrentPartFile, AnExportSkipsASlotThatHoldsOnlyAnotherFilesPart) {
    lt::aux::part_file part(dir_.string(), "pack.parts", 4, kPiece);
    lt::error_code ec;
    const std::vector<char> first_half(kPiece / 2, 'a');
    part.write(first_half, lt::piece_index_t{1}, 0, ec);
    ASSERT_FALSE(ec) << ec.message();

    std::vector<std::pair<std::int64_t, std::size_t>> copied;
    part.export_file(
        [&](std::int64_t file_offset, lt::span<char> buf) {
            copied.emplace_back(file_offset, static_cast<std::size_t>(buf.size()));
        },
        kPiece + kPiece / 2, kPiece / 2 + kPiece, ec);

    EXPECT_FALSE(ec) << ec.message();
    EXPECT_TRUE(copied.empty());
}

// What the part file does have of the second file is still copied, at its
// place in the file. The half slot is not the last one here, so reading it
// does not reach the end of the part file: what was never written there comes
// out as zeros, which libtorrent, having checked that piece, downloads again.
TEST_F(LibtorrentPartFile, AnExportStillCopiesWhatThePartFileHasOfTheFile) {
    lt::aux::part_file part(dir_.string(), "pack.parts", 4, kPiece);
    lt::error_code ec;
    const std::vector<char> first_half(kPiece / 2, 'a');
    part.write(first_half, lt::piece_index_t{1}, 0, ec);
    ASSERT_FALSE(ec) << ec.message();
    const std::vector<char> whole(kPiece, 'b');
    part.write(whole, lt::piece_index_t{2}, 0, ec);
    ASSERT_FALSE(ec) << ec.message();

    std::vector<char> file(static_cast<std::size_t>(kPiece / 2 + kPiece), 'x');
    part.export_file(
        [&](std::int64_t file_offset, lt::span<char> buf) {
            std::copy(buf.begin(), buf.end(), file.begin() + file_offset);
        },
        kPiece + kPiece / 2, kPiece / 2 + kPiece, ec);

    EXPECT_FALSE(ec) << ec.message();
    EXPECT_EQ(std::vector<char>(file.begin() + kPiece / 2, file.end()), whole);
}

// Prefetch got the tail first. When playback selects the file, the head
// occupies the last slot on disk and only its first block has arrived. The
// picker will request the rest, so the export must preserve that block.
TEST_F(LibtorrentPartFile, AnExportKeepsThePrefixOfTheLastSlotAndTheFollowingPiece) {
    constexpr int piece_size = 2 * 1024 * 1024;
    lt::aux::part_file part(dir_.string(), "pack.parts", 2, piece_size);
    lt::error_code ec;
    const std::string tail(12345, 't');
    const std::string head(kPiece, 'h');
    ASSERT_EQ(part.write(tail, lt::piece_index_t{1}, 0, ec), tail.size()) << ec.message();
    ASSERT_EQ(part.write(head, lt::piece_index_t{0}, 0, ec), head.size()) << ec.message();

    std::vector<std::pair<std::int64_t, std::string>> copied;
    part.export_file(
        [&](std::int64_t file_offset, lt::span<char> buf) {
            copied.emplace_back(file_offset, std::string(buf.begin(), buf.end()));
        },
        0, piece_size + tail.size(), ec);

    ASSERT_FALSE(ec) << ec.message();
    ASSERT_EQ(copied.size(), 2u);
    EXPECT_EQ(copied[0].first, 0);
    EXPECT_EQ(copied[0].second, head);
    EXPECT_EQ(copied[1].first, piece_size);
    EXPECT_EQ(copied[1].second, tail);
}

} // namespace
