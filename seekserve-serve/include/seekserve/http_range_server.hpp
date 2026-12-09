#pragma once

#include <memory>
#include <string>
#include <cstdint>
#include <atomic>
#include <mutex>
#include <functional>
#include <shared_mutex>
#include <unordered_map>
#include <unordered_set>

#include <boost/asio/io_context.hpp>
#include <boost/asio/ip/tcp.hpp>

#include "seekserve/types.hpp"
#include "seekserve/error.hpp"
#include "seekserve/config.hpp"
#include "seekserve/byte_source.hpp"
#include "seekserve/stream_source.hpp"

namespace seekserve {

namespace net = boost::asio;
using tcp = net::ip::tcp;

class HttpRangeServer : public std::enable_shared_from_this<HttpRangeServer> {
public:
    HttpRangeServer(net::io_context& ioc, const ServerConfig& config);
    ~HttpRangeServer();

    void set_byte_source(std::shared_ptr<StreamSource> source,
                         const TorrentId& torrent_id,
                         FileIndex file_index,
                         const std::string& file_path = "");
    void remove_byte_source(const TorrentId& torrent_id, FileIndex file_index);
    // Takes the source away without cancelling it: one this server only
    // borrows, like a share's of the file a player reads (app WORK-37),
    // which stop() would otherwise cancel for the player too.
    void detach_byte_source(const TorrentId& torrent_id, FileIndex file_index);
    void remove_byte_sources_for_torrent(const TorrentId& torrent_id);

    Result<std::uint16_t> start(std::uint16_t port = 0);
    void stop();
    std::uint16_t port() const;
    std::string stream_url(const TorrentId& id, FileIndex fi) const;
    void set_auth_token(const std::string& token);

    // Scheduler notification, with the range still to send: invoked when a
    // GET starts, whenever the newest reader of a stream moves into another
    // piece, and every couple of seconds while it waits for a piece. Set it
    // before start(); stop() clears it and waits for calls in progress.
    using RangeCallback = std::function<void(const ByteRange&, const TorrentId&, FileIndex)>;
    void set_range_callback(RangeCallback cb);

    // A passenger GET with need=1 that found nothing at the range it asked
    // (app BUG-831, DEC-1080), in the file's bytes; never a HEAD. Set it
    // before start(); stop() clears it.
    void set_listener_need_callback(RangeCallback cb);

    // Connections whose thread has not finished yet. After stop() they end
    // promptly: their sources are cancelled and their sockets shut down.
    int active_connections() const;

    // How many requests for the bytes of a stream reached this server, for
    // the app's debug log (app BUG-238, DEC-660).
    std::int64_t requests(const TorrentId& id, FileIndex fi) const;

private:
    struct SourceEntry {
        std::shared_ptr<StreamSource> source;
        TorrentId torrent_id;
        FileIndex file_index;
        std::string file_path;  // for MIME type detection
    };

    void do_accept();
    void handle_connection(tcp::socket& socket);
    void notify_range(const ByteRange& range, const TorrentId& id, FileIndex fi);
    void notify_listener_need(const ByteRange& range, const TorrentId& id, FileIndex fi);

    // The newest body response of a stream owns its position: only its
    // reader moves the scheduler, so a stale connection cannot pull it back.
    // Claiming and reporting happen under readers_mu_, so a report from the
    // previous owner cannot land after the new owner's first one.
    std::uint64_t claim_and_report(const std::string& key, const ByteRange& range,
                                   const TorrentId& id, FileIndex fi);
    bool report_if_owner(const std::string& key, std::uint64_t reader,
                         const ByteRange& range, const TorrentId& id, FileIndex fi);
    void release_reader(const std::string& key, std::uint64_t reader);
    // True when a newer request of the stream owns its position: the client
    // of `reader` has most likely moved on (a seek) without closing it.
    bool is_left_behind(const std::string& key, std::uint64_t reader);
    // Shuts down the connection of the oldest reader left behind, if any
    // (app BUG-88). False when there is none.
    bool close_oldest_reader_left_behind();

    struct ReaderTag {
        std::string key;
        std::uint64_t reader;
    };

    // Shared with the connection threads, which can outlive the server.
    struct Connections {
        std::atomic<int> active{0};
        std::mutex mu;
        std::unordered_set<int> fds;  // sockets still open, for stop()
        // The connections that are a stream's reader, by fd.
        std::unordered_map<int, ReaderTag> readers;
    };

    net::io_context& ioc_;
    ServerConfig config_;
    std::unique_ptr<tcp::acceptor> acceptor_;

    mutable std::mutex sources_mu_;
    // Key: "torrentId/fileIndex"
    std::unordered_map<std::string, SourceEntry> sources_;

    std::string auth_token_;
    std::shared_mutex callback_mu_;
    RangeCallback range_callback_;
    RangeCallback listener_need_callback_;

    // Lock order: readers_mu_, then callback_mu_, then whatever the
    // callback takes.
    std::mutex readers_mu_;
    std::unordered_map<std::string, std::uint64_t> position_owner_;
    std::uint64_t next_reader_{1};

    // By stream key; taken after readers_mu_, never before.
    mutable std::mutex requests_mu_;
    std::unordered_map<std::string, std::int64_t> requests_;

    std::shared_ptr<Connections> connections_ = std::make_shared<Connections>();

    std::atomic<std::uint16_t> port_{0};
    std::atomic<bool> running_{false};
};

} // namespace seekserve
