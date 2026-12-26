// Keep this SQLite connection in a separate process. The C API already
// embeds SQLite. Closing a second copy's descriptors in that process would
// release the engine's POSIX locks, even for a read-only query.
#include "capi_resume_reader.hpp"

#include <libtorrent/bdecode.hpp>
#include <libtorrent/error_code.hpp>
#include <sqlite3.h>

#include <cstdio>
#include <fcntl.h>
#include <string>
#include <unistd.h>

namespace {

bool locked_by_parent(const std::string& path) {
    const int fd = ::open(path.c_str(), O_RDONLY);
    if (fd < 0) {
        std::perror(path.c_str());
        return false;
    }
    // Query the whole file without acquiring a lock or changing the WAL.
    struct flock lock{};
    lock.l_type = F_WRLCK;
    lock.l_whence = SEEK_SET;
    const int rc = ::fcntl(fd, F_GETLK, &lock);
    if (rc < 0) std::perror("F_GETLK");
    ::close(fd);
    if (rc < 0) return false;
    if (lock.l_type != F_UNLCK && lock.l_pid == ::getppid()) return true;
    std::fprintf(stderr, "Engine has no lock on %s\n", path.c_str());
    return false;
}

ResumeCheck priorities(const char* bytes, int size) {
    lt::error_code ec;
    const auto resume = lt::bdecode({bytes, size}, ec);
    if (ec || resume.type() != lt::bdecode_node::dict_t) return ResumeCheck::error;
    // The fixture starts with all its files enabled. libtorrent omits
    // file_priority for the default selection.
    const auto files = resume.dict_find("file_priority");
    if (!files) return ResumeCheck::all_files;
    if (files.type() != lt::bdecode_node::list_t) return ResumeCheck::error;
    int enabled = 0;
    for (int i = 0; i < files.list_size(); ++i) {
        const auto value = files.list_int_value_at(i, -1);
        if (value < 0) return ResumeCheck::error;
        if (value > 0) ++enabled;
    }
    if (enabled == files.list_size()) return ResumeCheck::all_files;
    if (enabled == 1 && files.list_int_value_at(0) > 0) return ResumeCheck::first_file_only;
    return ResumeCheck::other_files;
}

ResumeCheck read_resume(const char* path, const char* torrent) {
    sqlite3* db = nullptr;
    sqlite3_stmt* stmt = nullptr;
    int rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nullptr);
    if (rc == SQLITE_OK)
        rc = sqlite3_prepare_v2(db, "SELECT resume_data FROM torrents WHERE torrent_id = ?",
                                -1, &stmt, nullptr);
    if (rc == SQLITE_OK) rc = sqlite3_bind_text(stmt, 1, torrent, -1, SQLITE_STATIC);
    if (rc == SQLITE_OK) rc = sqlite3_step(stmt);

    ResumeCheck result = ResumeCheck::error;
    if (rc == SQLITE_DONE || (rc == SQLITE_ROW && sqlite3_column_type(stmt, 0) == SQLITE_NULL)) {
        result = ResumeCheck::missing;
    } else if (rc == SQLITE_ROW) {
        const auto* bytes = static_cast<const char*>(sqlite3_column_blob(stmt, 0));
        const int size = sqlite3_column_bytes(stmt, 0);
        if (bytes && size > 0) result = priorities(bytes, size);
        if (size == 0 && sqlite3_errcode(db) != SQLITE_NOMEM) result = ResumeCheck::missing;
        if (result == ResumeCheck::error) std::fprintf(stderr, "Invalid stored resume data\n");
    } else {
        std::fprintf(stderr, "Cannot read %s (%d) %s\n", path, rc, sqlite3_errmsg(db));
    }
    if (sqlite3_finalize(stmt) != SQLITE_OK) result = ResumeCheck::error;
    if (sqlite3_close(db) != SQLITE_OK) result = ResumeCheck::error;
    return result;
}

}  // namespace

int main(int argc, char* argv[]) {
    if (argc == 2) {
        const bool db = locked_by_parent(argv[1]);
        const bool shm = locked_by_parent(std::string(argv[1]) + "-shm");
        return static_cast<int>(db && shm ? ResumeCheck::locks_held : ResumeCheck::error);
    }
    if (argc != 3) return static_cast<int>(ResumeCheck::error);
    return static_cast<int>(read_resume(argv[1], argv[2]));
}
