// What libtorrent does with the hashes a peer or a .torrent sends (app #542):
// the ones it must not take, as with them the library of January 2026 read or
// wrote outside its own memory. The cases are of libtorrent's own tests.

#include <gtest/gtest.h>

#include <libtorrent/aux_/hash_picker.hpp>
#include <libtorrent/aux_/merkle.hpp>
#include <libtorrent/aux_/merkle_tree.hpp>
#include <libtorrent/aux_/vector.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/bitfield.hpp>
#include <libtorrent/entry.hpp>
#include <libtorrent/error_code.hpp>
#include <libtorrent/file_storage.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/sha1_hash.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/units.hpp>

#include <cstdint>
#include <iterator>
#include <string>
#include <vector>

namespace {

constexpr int kBlock = 16 * 1024;
constexpr int kBlocksInPiece = 16;
constexpr int kPieces = 100;

lt::sha256_hash filled(std::uint8_t byte) {
    lt::sha256_hash hash;
    for (auto& b : hash) b = byte;
    return hash;
}

// After a wrong piece the hashes of its blocks are asked of a peer, which may
// refuse: the refused request counts blocks, not pieces.
TEST(LibtorrentHashes, ARefusedRequestForBlockHashesWritesNothingElsewhere) {
    lt::file_storage files;
    files.set_piece_length(kBlocksInPiece * kBlock);
    files.add_file("dir/film", std::int64_t{kPieces} * kBlocksInPiece * kBlock);
    lt::aux::vector<lt::aux::merkle_tree, lt::file_index_t> trees;
    const auto root = filled(1);
    trees.emplace_back(kPieces * kBlocksInPiece, kBlocksInPiece, root.data());
    lt::aux::hash_picker picker(files, trees);
    picker.verify_block_hashes(lt::piece_index_t{40});
    const auto asked = picker.pick_hashes(lt::typed_bitfield<lt::piece_index_t>(kPieces, true));
    ASSERT_EQ(asked.base, 0);
    ASSERT_GE(asked.index, kPieces);

    picker.hashes_rejected(asked);
}

// All zeros is how the tree marks a hash it does not know.
TEST(LibtorrentHashes, AHashOfAllZerosIsNotTaken) {
    const auto root = filled(1);
    lt::aux::merkle_tree tree(8, 1, root.data());
    std::vector<lt::sha256_hash> hashes{lt::sha256_hash{}};
    std::vector<lt::sha256_hash> uncles{filled(2)};

    EXPECT_FALSE(tree.add_hashes(lt::merkle_first_leaf(8) + 1, lt::piece_index_t::diff_type{0},
                                 hashes, uncles));
}

// A padding file has no hashes.
TEST(LibtorrentHashes, TheHashesOfAPaddingFileAreNotAsked) {
    lt::file_storage files;
    files.set_piece_length(kBlock);
    files.add_file("dir/film", 2048 * kBlock);
    files.add_file("dir/.pad/16384", kBlock, lt::file_storage::flag_pad_file);

    EXPECT_TRUE(lt::aux::validate_hash_request({lt::file_index_t{0}, 0, 0, 1, 0}, files));
    EXPECT_FALSE(lt::aux::validate_hash_request({lt::file_index_t{1}, 0, 0, 1, 0}, files));
}

// It says it can be checked the old way too, and has no hashes for it.
TEST(LibtorrentHashes, AHybridTorrentWithoutThePieceHashesIsNotLoaded) {
    constexpr std::int64_t kSize = std::int64_t{kBlock} * 2000;
    lt::entry file;
    file["length"] = kSize;
    file["pieces root"] = std::string(32, '\x01');
    lt::entry named;
    named[""] = file;
    lt::entry tree;
    tree["film"] = named;
    lt::entry info;
    info["file tree"] = tree;
    info["length"] = kSize;
    info["meta version"] = 2;
    info["name"] = "film";
    info["piece length"] = kBlock;
    lt::entry torrent;
    torrent["info"] = info;
    std::vector<char> bytes;
    lt::bencode(std::back_inserter(bytes), torrent);

    lt::error_code ec;
    const auto params = lt::load_torrent_buffer(bytes, ec, lt::load_torrent_limits{});

    EXPECT_FALSE(params.ti);
    EXPECT_EQ(ec, lt::error_code(lt::errors::torrent_missing_pieces));
}

} // namespace
