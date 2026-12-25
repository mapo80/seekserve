// seekserve's patch to libtorrent's file priorities
// (patches/libtorrent/0005-file-priorities-reach-the-pieces-at-once.patch).
// libtorrent worked the pieces' priorities out of the files' only when its
// disk thread came back. On a phone that was after the engine had given
// single pieces theirs, which were then lost.

#include <gtest/gtest.h>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <string>
#include <thread>
#include <vector>

#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_status.hpp>

namespace {

namespace fs = std::filesystem;
using Priorities = std::vector<lt::download_priority_t>;

constexpr int kPiece = 16 * 1024;

// Two files of four pieces each, none of them there, in a session that
// reaches nobody.
class LibtorrentPriorities : public ::testing::Test {
protected:
    void SetUp() override {
        dir_ = fs::temp_directory_path() /
               (std::string("seekserve-priorities-") +
                ::testing::UnitTest::GetInstance()->current_test_info()->name());
        fs::remove_all(dir_);
        fs::create_directories(dir_ / "made" / "pack");
        fs::create_directories(dir_ / "here");
        for (const char* name : {"a", "b"}) {
            std::ofstream(dir_ / "made" / "pack" / name, std::ios::binary)
                << std::string(4 * kPiece, name[0]);
        }
        lt::create_torrent ct(lt::list_files((dir_ / "made" / "pack").string()), kPiece,
                              lt::create_torrent::v1_only);
        lt::set_piece_hashes(ct, (dir_ / "made").string());

        lt::settings_pack sp;
        sp.set_str(lt::settings_pack::listen_interfaces, "");
        for (int off : {int(lt::settings_pack::enable_dht), int(lt::settings_pack::enable_lsd),
                        int(lt::settings_pack::enable_upnp), int(lt::settings_pack::enable_natpmp)}) {
            sp.set_bool(off, false);
        }
        session_ = std::make_unique<lt::session>(lt::session_params{sp});
        lt::add_torrent_params atp = lt::load_torrent_buffer(ct.generate_buf());
        atp.save_path = (dir_ / "here").string();
        atp.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
        handle_ = session_->add_torrent(std::move(atp));
        ASSERT_TRUE(wait_for([&] {
            return handle_.status().state == lt::torrent_status::downloading;
        }));
    }

    void TearDown() override {
        session_.reset();
        std::error_code ec;
        fs::remove_all(dir_, ec);
    }

    template <typename Pred>
    static bool wait_for(Pred done) {
        const auto until = std::chrono::steady_clock::now() + std::chrono::seconds(10);
        while (std::chrono::steady_clock::now() < until) {
            if (done()) return true;
            std::this_thread::sleep_for(std::chrono::milliseconds(5));
        }
        return done();
    }

    // The disk thread came back with the files' priorities.
    bool files_are(const Priorities& wanted) {
        return wait_for([&] { return handle_.get_file_priorities() == wanted; });
    }

    fs::path dir_;
    std::unique_ptr<lt::session> session_;
    lt::torrent_handle handle_;
};

const auto kNo = lt::dont_download;
const auto kYes = lt::default_priority;
const auto kTop = lt::top_priority;

TEST_F(LibtorrentPriorities, APieceKeepsWhatItIsGivenAfterItsFile) {
    handle_.prioritize_files({kYes, kNo});
    auto pieces = Priorities{kYes, kYes, kYes, kYes, kTop, kNo, kNo, kTop};
    handle_.prioritize_pieces(pieces);

    ASSERT_TRUE(files_are({kYes, kNo}));
    EXPECT_EQ(handle_.get_piece_priorities(), pieces);
}

TEST_F(LibtorrentPriorities, TheSameFilesAgainTakeBackWhatPiecesWereGiven) {
    handle_.prioritize_files({kYes, kNo});
    ASSERT_TRUE(files_are({kYes, kNo}));
    handle_.prioritize_pieces(Priorities(8, kTop));

    handle_.prioritize_files({kYes, kNo});

    EXPECT_TRUE(wait_for([&] {
        return handle_.get_piece_priorities() ==
               Priorities{kYes, kYes, kYes, kYes, kNo, kNo, kNo, kNo};
    }));
}

TEST_F(LibtorrentPriorities, TheLastOfManyCallsHolds) {
    for (int i = 0; i < 20; ++i) handle_.prioritize_files({i % 2 ? kNo : kYes, i % 2 ? kYes : kNo});
    auto pieces = Priorities{kTop, kNo, kNo, kNo, kYes, kYes, kYes, kYes};
    handle_.prioritize_pieces(pieces);

    ASSERT_TRUE(files_are({kNo, kYes}));
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    EXPECT_EQ(handle_.get_file_priorities(), (Priorities{kNo, kYes}));
    EXPECT_EQ(handle_.get_piece_priorities(), pieces);
}

TEST_F(LibtorrentPriorities, FilesAndFirstPiecesInOneStep) {
    handle_.prioritize_files({kNo, kNo}, {lt::piece_index_t{4}, lt::piece_index_t{7}});

    ASSERT_TRUE(files_are({kNo, kNo}));
    EXPECT_EQ(handle_.get_piece_priorities(),
              (Priorities{kNo, kNo, kNo, kNo, kTop, kNo, kNo, kTop}));
    // Something is wanted: not finished, not for a moment.
    EXPECT_EQ(handle_.status().state, lt::torrent_status::downloading);
}

}  // namespace
