#include "seekserve/byte_source.hpp"

#include <algorithm>
#include <cerrno>
#include <thread>

#include <fcntl.h>
#include <unistd.h>

#include "seekserve/logger.hpp"

namespace seekserve {

namespace {

// Counts a reader in `waiting` for as long as it lives.
class Waiting {
public:
    explicit Waiting(std::atomic<int>& count) : count_(count) { ++count_; }
    ~Waiting() { --count_; }
    Waiting(const Waiting&) = delete;
    Waiting& operator=(const Waiting&) = delete;

private:
    std::atomic<int>& count_;
};

}  // namespace

ByteSource::ByteSource(lt::torrent_handle handle,
                       FileIndex file_idx,
                       const std::string& file_path,
                       ByteRangeMapper& mapper,
                       PieceAvailabilityIndex& avail,
                       std::chrono::milliseconds read_timeout,
                       std::shared_ptr<PieceReader> pieces,
                       std::int64_t piece_cache_bytes,
                       std::function<bool()> file_in_place)
    : handle_(std::move(handle))
    , file_idx_(file_idx)
    , file_path_(file_path)
    , mapper_(mapper)
    , avail_(avail)
    , timeout_(read_timeout)
    , file_size_(mapper.file_size())
    , pieces_(std::move(pieces))
    , file_in_place_(std::move(file_in_place))
    , in_place_(!file_in_place_)
    , cache_(piece_cache_bytes)
{
    first_piece_ = mapper_.first_piece();
    const PieceIndex end = mapper_.end_piece();
    on_disk_at_start_.resize(static_cast<std::size_t>(std::max(0, end - first_piece_)));
    bool have_pieces = false;
    for (PieceIndex p = first_piece_; p < end; ++p) {
        const bool available = avail_.is_complete(p);
        on_disk_at_start_[static_cast<std::size_t>(p - first_piece_)] = available;
        have_pieces = have_pieces || available;
    }
    // A verified piece can still be in the store buffer when the player
    // switches files. Sample writes after availability. Writes that finish
    // in between are safe on disk; later arrivals already use read_piece.
    if (have_pieces && pieces_ && handle_.is_valid()) {
        for (const auto& pending : handle_.get_download_queue()) {
            const auto p = static_cast<PieceIndex>(pending.piece_index);
            if (pending.writing > 0 && p >= first_piece_ && p < end) {
                on_disk_at_start_[static_cast<std::size_t>(p - first_piece_)] = false;
            }
        }
    }
}

std::int64_t ByteSource::piece_reads() const { return piece_reads_.load(); }

std::int64_t ByteSource::cache_hits() const { return cache_hits_.load(); }

ByteSourceStats ByteSource::stats() const {
    return ByteSourceStats{disk_reads_.load(), read_timeouts_.load(), waiting_download_.load(),
                           waiting_answer_.load()};
}

Result<std::vector<std::uint8_t>> ByteSource::read(std::int64_t offset, std::int64_t len) {
    return read(offset, len, timeout_);
}

Result<std::vector<std::uint8_t>> ByteSource::read(std::int64_t offset, std::int64_t len,
                                                   std::chrono::milliseconds wait) {
    auto result = read_waiting(offset, len, wait);
    if (!result.ok() && result.error() == make_error_code(errc::timeout_waiting_for_piece)) {
        ++read_timeouts_;
    }
    return result;
}

Result<std::vector<std::uint8_t>> ByteSource::read_waiting(std::int64_t offset, std::int64_t len,
                                                           std::chrono::milliseconds wait) {
    {
        std::unique_lock lock(mu_);
        if (cancelled_.load(std::memory_order_acquire)) {
            return make_error_code(errc::cancelled);
        }

        // Match FileSource: clip to the selected file before computing the
        // inclusive range. An empty read needs neither a piece nor a file.
        if (offset < 0 || len < 0) return make_error_code(errc::invalid_argument);
        if (offset >= file_size_ || len == 0) return std::vector<std::uint8_t>{};
        len = std::min(len, file_size_ - offset);
        ByteRange range{offset, offset + len - 1};
        auto span = mapper_.map(range);

        bool ok = true;
        if (!avail_.is_span_complete(span)) {
            Waiting waiting(waiting_download_);
            ok = cv_.wait_for(lock, wait, [&] {
                return cancelled_.load(std::memory_order_acquire) || avail_.is_span_complete(span);
            });
        }

        if (cancelled_.load(std::memory_order_acquire)) {
            return make_error_code(errc::cancelled);
        }
        if (!ok) {
            return make_error_code(errc::timeout_waiting_for_piece);
        }
    }

    if (!pieces_) return read_from_disk(offset, len);
    return read_by_piece(offset, len, wait);
}

Result<std::vector<std::uint8_t>> ByteSource::read_by_piece(std::int64_t offset,
                                                            std::int64_t len,
                                                            std::chrono::milliseconds wait) {
    std::vector<std::uint8_t> out;
    const std::int64_t end = offset + len;
    for (std::int64_t pos = offset; pos < end;) {
        PieceIndex piece = 0;
        int in_piece = 0;
        std::int64_t n = 0;
        bool on_disk = false;
        {
            std::lock_guard lock(mu_);
            if (cancelled_.load(std::memory_order_acquire)) return make_error_code(errc::cancelled);
            const auto span = mapper_.map(ByteRange{pos, pos});
            piece = span.first;
            in_piece = span.first_offset;
            n = std::min<std::int64_t>(end - pos, mapper_.piece_length() - in_piece);
            const auto i = static_cast<std::size_t>(piece - first_piece_);
            on_disk = i < on_disk_at_start_.size() && on_disk_at_start_[i];
            // Only neighbours persisted before selection are safe to read
            // together. A newly completed piece may still await its write.
            if (on_disk) {
                for (auto next = i + 1; n < end - pos && next < on_disk_at_start_.size()
                                       && on_disk_at_start_[next]; ++next) {
                    n += std::min<std::int64_t>(end - pos - n, mapper_.piece_length());
                }
            }
        }
        if (pos == offset && n < len) out.reserve(static_cast<std::size_t>(len));
        if (on_disk) {
            if (!wait_for_file(wait)) {
                return make_error_code(cancelled_.load(std::memory_order_acquire)
                                           ? errc::cancelled
                                           : errc::timeout_waiting_for_piece);
            }
            // The common case is a complete HTTP chunk. Return its buffer
            // directly, without allocating and copying it a second time.
            if (n == len) return read_from_disk(pos, n);
            auto bytes = read_from_disk(pos, n);
            if (!bytes.ok()) return bytes.error();
            out.insert(out.end(), bytes.value().begin(), bytes.value().end());
            if (static_cast<std::int64_t>(bytes.value().size()) < n) break;
        } else {
            auto bytes = piece_bytes(piece, wait);
            if (!bytes.ok()) return bytes.error();
            const auto take = std::min<std::int64_t>(n, bytes.value().size - in_piece);
            if (take <= 0) break;
            const char* from = bytes.value().data.get() + in_piece;
            out.insert(out.end(), from, from + take);
            if (take < n) break;
        }
        pos += n;
    }
    return out;
}

bool ByteSource::wait_for_file(std::chrono::milliseconds wait) {
    if (in_place_.load(std::memory_order_acquire)) return true;
    constexpr std::chrono::milliseconds kAskAgain{10};
    const auto until = std::chrono::steady_clock::now() + wait;
    while (!cancelled_.load(std::memory_order_acquire)) {
        if (file_in_place_()) {
            in_place_.store(true, std::memory_order_release);
            return true;
        }
        const auto left = until - std::chrono::steady_clock::now();
        if (left <= std::chrono::steady_clock::duration::zero()) return false;
        std::this_thread::sleep_for(std::min<std::chrono::steady_clock::duration>(left, kAskAgain));
    }
    return false;
}

Result<PieceBuffer> ByteSource::piece_bytes(PieceIndex piece, std::chrono::milliseconds wait) {
    if (auto kept = cache_.get(piece)) {
        ++cache_hits_;
        return *kept;
    }
    auto read = [&] {
        Waiting waiting(waiting_answer_);
        return pieces_->read(piece, wait);
    }();
    if (read.ok()) {
        ++piece_reads_;
        cache_.put(piece, read.value());
        return read;
    }
    if (read.error() == make_error_code(errc::piece_not_available)) {
        std::lock_guard lock(mu_);
        if (!cancelled_.load(std::memory_order_acquire)) avail_.mark_incomplete(piece);
        return make_error_code(errc::timeout_waiting_for_piece);
    }
    return read.error();
}

Result<std::vector<std::uint8_t>> ByteSource::read_from_disk(std::int64_t offset, std::int64_t len) {
    // Allocate before acquiring the descriptor, including on allocation failure.
    std::vector<std::uint8_t> buf(static_cast<std::size_t>(len));
    const int fd = ::open(file_path_.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        logger::error("ByteSource: failed to open file '{}'", file_path_);
        return make_error_code(errc::io_error);
    }

    ++disk_reads_;
    std::size_t done = 0;
    while (done < buf.size()) {
        const auto n = ::pread(fd, buf.data() + done, buf.size() - done,
                               static_cast<off_t>(offset) + static_cast<off_t>(done));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;  // the end of the file, or a read that failed: what is there
        done += static_cast<std::size_t>(n);
    }
    ::close(fd);
    buf.resize(done);

    return buf;
}

bool ByteSource::is_available(std::int64_t offset, std::int64_t len) const {
    std::lock_guard lock(mu_);
    if (cancelled_.load(std::memory_order_acquire)) return false;
    if (offset < 0 || offset >= file_size_ || len <= 0 || len > file_size_ - offset) return false;
    ByteRange range{offset, offset + len - 1};
    auto span = mapper_.map(range);
    return avail_.is_span_complete(span);
}

std::int64_t ByteSource::ready_bytes(std::int64_t offset, std::int64_t len) const {
    std::lock_guard lock(mu_);
    if (cancelled_.load(std::memory_order_acquire)) return 0;
    if (offset < 0 || offset >= file_size_ || len <= 0) return 0;
    len = std::min(len, file_size_ - offset);
    // A listener can ask for a few bytes of a complete film. Stop at
    // its last requested piece instead of scanning to the end of the torrent.
    const auto span = mapper_.map(ByteRange{offset, offset + len - 1});
    if (!avail_.is_complete(span.first)) return 0;
    for (PieceIndex p = span.first + 1; p <= span.last; ++p) {
        if (!avail_.is_complete(p)) {
            return std::int64_t{p - span.first} * mapper_.piece_length() - span.first_offset;
        }
    }
    return len;
}

PieceIndex ByteSource::piece_at(std::int64_t offset) const {
    std::lock_guard lock(mu_);
    if (cancelled_.load(std::memory_order_acquire)) return -1;
    return mapper_.map(ByteRange{offset, offset}).first;
}

std::int64_t ByteSource::bytes_to_piece_end(std::int64_t offset) const {
    std::lock_guard lock(mu_);
    if (cancelled_.load(std::memory_order_acquire)) return -1;
    auto span = mapper_.map(ByteRange{offset, offset});
    return static_cast<std::int64_t>(mapper_.piece_length()) - span.first_offset;
}

void ByteSource::notify_piece_complete() {
    // Taking the lock orders this after a reader's check of the pieces: a
    // completion landing between that check and the wait would otherwise be
    // missed until the next piece or the timeout.
    { std::lock_guard lock(mu_); }
    cv_.notify_all();
}

void ByteSource::cancel() {
    {
        std::lock_guard lock(mu_);
        cancelled_.store(true, std::memory_order_release);
    }
    cv_.notify_all();
    if (pieces_) pieces_->cancel();
    cache_.clear();
}

std::int64_t ByteSource::file_size() const {
    return file_size_;
}

} // namespace seekserve
