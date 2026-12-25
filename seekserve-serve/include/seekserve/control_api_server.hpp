#pragma once

#include <memory>
#include <string>
#include <cstdint>
#include <atomic>
#include <condition_variable>
#include <functional>
#include <mutex>
#include <unordered_set>

#include <boost/asio/io_context.hpp>
#include <boost/asio/ip/tcp.hpp>

#include "seekserve/types.hpp"
#include "seekserve/error.hpp"
#include "seekserve/config.hpp"
#include "seekserve/session_manager.hpp"
#include "seekserve/metadata_catalog.hpp"
#include "seekserve/http_range_server.hpp"
#include "seekserve/offline_cache.hpp"

namespace seekserve {

class ControlApiServer {
public:
    ControlApiServer(net::io_context& ioc,
                     TorrentSessionManager& sessions,
                     MetadataCatalog& catalog,
                     HttpRangeServer& range_server,
                     OfflineCacheManager& cache,
                     const std::string& auth_token);
    ~ControlApiServer();

    Result<std::uint16_t> start(std::uint16_t port = 0);
    // Wakes the connection threads and waits for them: they use what the
    // server was given and own sockets of the io_context. Not for its own
    // thread when a request is what stops the server (the shutdown
    // callback): the destructor waits for that one.
    void stop();
    std::uint16_t port() const;

    using ShutdownCallback = std::function<void()>;
    void set_shutdown_callback(ShutdownCallback cb);

    // What the requests that change something do. The server's own ones act
    // on the session and the catalog alone; the engine puts its own in their
    // place, which also keep the streams, the saved torrents and the events.
    struct Commands {
        std::function<Result<TorrentId>(const std::string& uri, const std::string& save_path)> add;
        std::function<Result<void>(const TorrentId&)> remove;
        std::function<Result<void>(const TorrentId&, FileIndex)> select;
        std::function<Result<void>(const TorrentId&)> pause;
        std::function<Result<void>(const TorrentId&)> resume;
    };
    // Before start().
    void set_commands(Commands commands);

private:
    void do_accept();
    void handle_connection(tcp::socket& socket);
    struct Exchange;  // a request and the way to answer it
    void answer(const Exchange& exchange);
    Commands own_commands();

    // Shared with the connection threads, whose last step is to leave it.
    struct Connections {
        std::mutex mu;
        std::condition_variable left;
        int active = 0;
        bool stopped = false;         // no connection is taken any more
        std::unordered_set<int> fds;  // sockets still open, for stop()
    };

    net::io_context& ioc_;
    TorrentSessionManager& sessions_;
    MetadataCatalog& catalog_;
    HttpRangeServer& range_server_;
    OfflineCacheManager& cache_;
    std::string auth_token_;
    std::unique_ptr<tcp::acceptor> acceptor_;
    std::atomic<std::uint16_t> port_{0};
    std::atomic<bool> running_{false};
    std::shared_ptr<Connections> connections_ = std::make_shared<Connections>();
    Commands commands_;
    ShutdownCallback shutdown_cb_;
};

} // namespace seekserve
