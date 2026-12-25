#include "seekserve/control_api_server.hpp"
#include "seekserve/auth_utils.hpp"
#include "seekserve/url_path.hpp"

#include <boost/beast/core.hpp>
#include <boost/beast/http.hpp>
#include <boost/beast/version.hpp>
#include <boost/asio/write.hpp>

#include <nlohmann/json.hpp>
#include "seekserve/logger.hpp"

#include <chrono>
#include <optional>
#include <system_error>
#include <thread>
#include <sys/socket.h>

#include <libtorrent/torrent_status.hpp>
#include <libtorrent/torrent_flags.hpp>
#include <libtorrent/hex.hpp>

namespace seekserve {

namespace beast = boost::beast;
namespace http = beast::http;
using json = nlohmann::json;

static std::string sanitize_url(std::string_view url) {
    auto pos = url.find("token=");
    if (pos == std::string_view::npos) return std::string(url);
    auto end = url.find('&', pos);
    return std::string(url.substr(0, pos)) + "token=***" +
           (end != std::string_view::npos ? std::string(url.substr(end)) : "");
}

// Extract path without query string
static std::string extract_path(const std::string& target) {
    auto qpos = target.find('?');
    return qpos == std::string::npos ? target : target.substr(0, qpos);
}

ControlApiServer::ControlApiServer(net::io_context& ioc,
                                   TorrentSessionManager& sessions,
                                   MetadataCatalog& catalog,
                                   HttpRangeServer& range_server,
                                   OfflineCacheManager& cache,
                                   const std::string& auth_token)
    : ioc_(ioc)
    , sessions_(sessions)
    , catalog_(catalog)
    , range_server_(range_server)
    , cache_(cache)
    , auth_token_(auth_token)
    , commands_(own_commands())
{
}

ControlApiServer::~ControlApiServer() {
    stop();
}

void ControlApiServer::set_commands(Commands commands) {
    commands_ = std::move(commands);
}

ControlApiServer::Commands ControlApiServer::own_commands() {
    // Runs `act` on the handle of a torrent.
    auto on_handle = [this](auto act) {
        return [this, act](const TorrentId& id) -> Result<void> {
            auto handle = sessions_.get_handle(id);
            if (!handle.is_valid()) return make_error_code(errc::torrent_not_found);
            act(handle);
            return {};
        };
    };
    Commands own;
    own.add = [this](const std::string& uri, const std::string& save_path) {
        AddTorrentParams atp;
        atp.uri = uri;
        atp.save_path = save_path;
        return sessions_.add_torrent(atp);
    };
    own.remove = [this](const TorrentId& id) { return sessions_.remove_torrent(id, false); };
    own.select = [this](const TorrentId& id, FileIndex fi) -> Result<void> {
        auto handle = sessions_.get_handle(id);
        if (!handle.is_valid()) return make_error_code(errc::torrent_not_found);
        return catalog_.select_file(id, fi, handle);
    };
    own.pause = on_handle([](lt::torrent_handle& handle) { handle.pause(); });
    own.resume = on_handle([](lt::torrent_handle& handle) { handle.resume(); });
    return own;
}

Result<std::uint16_t> ControlApiServer::start(std::uint16_t port) {
    if (running_.load()) {
        return make_error_code(errc::server_already_running);
    }

    boost::system::error_code ec;
    auto addr = net::ip::make_address("127.0.0.1", ec);
    if (ec) {
        logger::error("ControlApiServer: invalid bind address: {}", ec.message());
        return make_error_code(errc::invalid_argument);
    }

    auto endpoint = tcp::endpoint(addr, port);
    acceptor_ = std::make_unique<tcp::acceptor>(ioc_);

    acceptor_->open(endpoint.protocol(), ec);
    if (ec) {
        logger::error("ControlApiServer: open failed: {}", ec.message());
        return make_error_code(errc::io_error);
    }

    acceptor_->set_option(net::socket_base::reuse_address(true), ec);
    acceptor_->bind(endpoint, ec);
    if (ec) {
        logger::error("ControlApiServer: bind failed: {}", ec.message());
        return make_error_code(errc::io_error);
    }

    acceptor_->listen(net::socket_base::max_listen_connections, ec);
    if (ec) {
        logger::error("ControlApiServer: listen failed: {}", ec.message());
        return make_error_code(errc::io_error);
    }

    auto actual_port = acceptor_->local_endpoint().port();
    port_.store(actual_port);
    {
        std::lock_guard lock(connections_->mu);
        connections_->stopped = false;
    }
    running_.store(true);

    logger::info("ControlApiServer: listening on 127.0.0.1:{}", actual_port);

    do_accept();
    return actual_port;
}

// The connections of the server whose request this thread is answering.
static thread_local const void* t_answering_for = nullptr;

void ControlApiServer::stop() {
    const bool was_running = running_.exchange(false);
    if (was_running && acceptor_ && acceptor_->is_open()) {
        boost::system::error_code ec;
        acceptor_->close(ec);
    }

    // The sockets stay owned by their threads, which close them.
    std::unique_lock lock(connections_->mu);
    connections_->stopped = true;
    const int own = t_answering_for == connections_.get() ? 1 : 0;
    // The one that asked still has its answer on the way.
    if (own == 0) {
        for (int fd : connections_->fds) ::shutdown(fd, SHUT_RDWR);
    } else {
        for (int fd : connections_->fds) ::shutdown(fd, SHUT_RD);
    }
    // What is left is a call to libtorrent, which ends. Bounded, so a stuck
    // one cannot hold up the caller for good.
    if (!connections_->left.wait_for(lock, std::chrono::seconds(10),
                                     [&] { return connections_->active <= own; })) {
        logger::error("ControlApiServer: {} connection(s) still ending", connections_->active - own);
    }
    if (was_running) logger::info("ControlApiServer: stopped");
}

std::uint16_t ControlApiServer::port() const {
    return port_.load();
}

void ControlApiServer::set_shutdown_callback(ShutdownCallback cb) {
    shutdown_cb_ = std::move(cb);
}

void ControlApiServer::do_accept() {
    if (!running_.load()) return;

    acceptor_->async_accept(
        [this](boost::system::error_code ec, tcp::socket socket) {
            if (ec) {
                if (ec != net::error::operation_aborted) {
                    logger::warn("ControlApiServer: accept error: {}", ec.message());
                }
                return;
            }

            // Counted here, before its thread runs, and never once stop()
            // has looked: it waits for every thread there is.
            const int fd = socket.native_handle();
            auto connections = connections_;
            bool taken = false;
            {
                std::lock_guard lock(connections->mu);
                if (connections->stopped) return;
                if (connections->active < 20) {
                    ++connections->active;
                    connections->fds.insert(fd);
                    taken = true;
                }
            }
            if (!taken) {
                logger::warn("ControlApiServer: connection limit reached, rejecting");
                boost::system::error_code close_ec;
                socket.close(close_ec);
            } else {
                struct timeval tv;
                tv.tv_sec = 30;
                tv.tv_usec = 0;
                setsockopt(socket.native_handle(), SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
                setsockopt(socket.native_handle(), SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

                auto leave = [connections, fd](std::unique_ptr<tcp::socket>& conn) {
                    {
                        // Out of the set before the fd can be reused.
                        std::lock_guard lock(connections->mu);
                        connections->fds.erase(fd);
                    }
                    // The socket goes before the count drops: the owner may
                    // then destroy the io_context it belongs to.
                    conn.reset();
                    std::lock_guard lock(connections->mu);
                    --connections->active;
                    connections->left.notify_all();
                };
                auto conn = std::make_unique<tcp::socket>(std::move(socket));
                try {
                    std::thread([this, connections, leave, conn = std::move(conn)]() mutable {
                        t_answering_for = connections.get();
                        handle_connection(*conn);
                        leave(conn);
                    }).detach();
                } catch (const std::system_error& e) {
                    leave(conn);
                    logger::error("ControlApiServer: cannot start a connection thread: {}", e.what());
                }
            }

            do_accept();
        });
}

struct ControlApiServer::Exchange {
    const http::request<http::string_body>& req;
    std::function<void(http::status, const json&)> send_json;
    std::function<void(http::status, const std::string&)> send_error;
};

void ControlApiServer::handle_connection(tcp::socket& socket) {
    beast::flat_buffer buffer;
    http::request<http::string_body> req;

    boost::system::error_code ec;
    http::read(socket, buffer, req, ec);
    if (ec) {
        logger::debug("ControlApiServer: read error: {}", ec.message());
        return;
    }

    logger::debug("ControlApiServer: {} {}", req.method_string(), sanitize_url(req.target()));

    // Reject oversized request bodies (> 1MB)
    static constexpr std::size_t kMaxBodySize = 1024 * 1024;
    if (req.body().size() > kMaxBodySize) {
        http::response<http::string_body> res{http::status::payload_too_large, req.version()};
        res.set(http::field::server, "SeekServe/0.1");
        res.set(http::field::content_type, "application/json");
        res.set(http::field::connection, "close");
        res.body() = R"({"error":"Request body too large"})";
        res.prepare_payload();
        boost::system::error_code write_ec;
        http::write(socket, res, write_ec);
        return;
    }

    auto send_json = [&](http::status status, const json& body) {
        http::response<http::string_body> res{status, req.version()};
        res.set(http::field::server, "SeekServe/0.1");
        res.set(http::field::content_type, "application/json");
        res.set(http::field::connection, "close");
        res.set(http::field::access_control_allow_origin, "*");
        // A torrent's names may not be UTF-8, which dump() throws on.
        res.body() = body.dump(-1, ' ', false, json::error_handler_t::replace);
        res.prepare_payload();
        boost::system::error_code write_ec;
        http::write(socket, res, write_ec);
    };

    auto send_error = [&](http::status status, const std::string& message) {
        send_json(status, json{{"error", message}});
    };

    // CORS preflight
    if (req.method() == http::verb::options) {
        http::response<http::empty_body> res{http::status::no_content, req.version()};
        res.set(http::field::server, "SeekServe/0.1");
        res.set(http::field::access_control_allow_origin, "*");
        res.set(http::field::access_control_allow_methods, "GET, POST, DELETE, OPTIONS");
        res.set(http::field::access_control_allow_headers, "Authorization, Content-Type");
        res.set(http::field::connection, "close");
        res.prepare_payload();
        boost::system::error_code write_ec;
        http::write(socket, res, write_ec);
        return;
    }

    // Auth check
    if (!auth_token_.empty()) {
        auto token = extract_token(req);
        if (!constant_time_compare(token, auth_token_)) {
            send_error(http::status::forbidden, "Invalid or missing auth token");
            return;
        }
    }

    // Nothing a request holds, nor a torrent that goes meanwhile, may leave
    // the thread as an exception: that would end the process.
    try {
        answer(Exchange{req, send_json, send_error});
    } catch (const std::exception& e) {
        logger::warn("ControlApiServer: a request failed: {}", e.what());
        send_error(http::status::internal_server_error, "Internal error");
    }
}

void ControlApiServer::answer(const Exchange& exchange) {
    const auto& [req, send_json, send_error] = exchange;
    auto path = extract_path(std::string(req.target()));
    auto method = req.method();

    // POST /api/torrents — add torrent
    if (method == http::verb::post && path == "/api/torrents") {
        json body_json;
        try {
            body_json = json::parse(req.body());
        } catch (...) {
            send_error(http::status::bad_request, "Invalid JSON body");
            return;
        }

        // The text of a field, empty when it is not there; nothing when it
        // is not a text.
        auto text = [&body_json](const char* field) -> std::optional<std::string> {
            const auto it = body_json.find(field);
            if (it == body_json.end()) return std::string();
            if (!it->is_string()) return std::nullopt;
            return it->get<std::string>();
        };
        if (!body_json.is_object()) {
            send_error(http::status::bad_request, "The body must be a JSON object");
            return;
        }
        const auto uri = text("uri");
        const auto save_path = text("save_path");
        if (!uri || !save_path) {
            send_error(http::status::bad_request, "'uri' and 'save_path' must be strings");
            return;
        }
        if (uri->empty()) {
            send_error(http::status::bad_request, "Missing 'uri' field");
            return;
        }

        auto result = commands_.add(*uri, *save_path);
        if (!result) {
            send_error(http::status::bad_request, result.error().message());
            return;
        }

        send_json(http::status::created, json{
            {"torrent_id", result.value()}
        });
        return;
    }

    // GET /api/torrents — list torrents
    if (method == http::verb::get && path == "/api/torrents") {
        auto ids = sessions_.list_torrents();
        json arr = json::array();
        for (const auto& id : ids) {
            json entry;
            entry["torrent_id"] = id;
            entry["has_metadata"] = catalog_.has_metadata(id);

            auto handle = sessions_.get_handle(id);
            if (handle.is_valid()) {
                auto st = handle.status(lt::torrent_handle::query_name);
                entry["name"] = st.name;
                entry["progress"] = st.progress;
                entry["download_rate"] = st.download_rate;
                entry["num_peers"] = st.num_peers;
            }

            arr.push_back(std::move(entry));
        }
        send_json(http::status::ok, json{{"torrents", arr}});
        return;
    }

    // Match /api/torrents/{id}/*
    const auto parts = split_id(path, "/api/torrents/");
    if (!parts) {
        // POST /api/server/stop
        if (method == http::verb::post && path == "/api/server/stop") {
            send_json(http::status::ok, json{{"status", "shutting_down"}});
            if (shutdown_cb_) {
                shutdown_cb_();
            }
            return;
        }

        // GET /api/cache — list cached files
        if (method == http::verb::get && path == "/api/cache") {
            auto entries = cache_.list_cached();
            json arr = json::array();
            for (const auto& e : entries) {
                arr.push_back(json{
                    {"torrent_id", e.torrent_id},
                    {"file_index", e.file_index},
                    {"file_path", e.file_path},
                    {"file_size", e.file_size},
                    {"progress", e.progress},
                    {"offline_ready", e.offline_ready},
                    {"last_access", std::chrono::duration_cast<std::chrono::seconds>(
                        e.last_access.time_since_epoch()).count()},
                    {"added_at", std::chrono::duration_cast<std::chrono::seconds>(
                        e.added.time_since_epoch()).count()}
                });
            }
            send_json(http::status::ok, json{{"cache", arr}});
            return;
        }

        send_error(http::status::not_found, "Not found");
        return;
    }

    const std::string torrent_id(parts->id);
    const auto sub_path = parts->rest;

    if (!sessions_.has_torrent(torrent_id)) {
        send_error(http::status::not_found, "Torrent not found");
        return;
    }

    // DELETE /api/torrents/{id}
    if (method == http::verb::delete_ && sub_path.empty()) {
        auto result = commands_.remove(torrent_id);
        if (!result) {
            send_error(http::status::internal_server_error, result.error().message());
            return;
        }
        send_json(http::status::ok, json{{"status", "removed"}});
        return;
    }

    // GET /api/torrents/{id}/files
    if (method == http::verb::get && sub_path == "/files") {
        auto files_result = catalog_.list_files(torrent_id);
        if (!files_result) {
            send_error(http::status::bad_request, files_result.error().message());
            return;
        }

        json arr = json::array();
        for (const auto& f : files_result.value()) {
            arr.push_back(json{
                {"index", f.index},
                {"path", f.path},
                {"size", f.size},
                {"first_piece", f.first_piece},
                {"end_piece", f.end_piece}
            });
        }

        auto selected = catalog_.selected_file(torrent_id);
        send_json(http::status::ok, json{
            {"files", arr},
            {"selected_file", selected.has_value() ? json(*selected) : json(nullptr)}
        });
        return;
    }

    // POST /api/torrents/{id}/files/{fileId}/select
    if (const auto digits = between(sub_path, "/files/", "/select");
        method == http::verb::post && digits && all_digits(*digits)) {
        const auto number = whole_number(*digits);
        if (!number) {
            send_error(http::status::bad_request, "Invalid file index");
            return;
        }
        const int file_idx = *number;

        auto result = commands_.select(torrent_id, file_idx);
        if (!result) {
            send_error(http::status::bad_request, result.error().message());
            return;
        }

        send_json(http::status::ok, json{
            {"status", "selected"},
            {"file_index", file_idx}
        });
        return;
    }

    // POST /api/torrents/{id}/pause
    if (method == http::verb::post && sub_path == "/pause") {
        if (auto result = commands_.pause(torrent_id); !result) {
            send_error(http::status::internal_server_error, result.error().message());
            return;
        }
        send_json(http::status::ok, json{{"status", "paused"}});
        return;
    }

    // POST /api/torrents/{id}/resume
    if (method == http::verb::post && sub_path == "/resume") {
        if (auto result = commands_.resume(torrent_id); !result) {
            send_error(http::status::internal_server_error, result.error().message());
            return;
        }
        send_json(http::status::ok, json{{"status", "resumed"}});
        return;
    }

    // GET /api/torrents/{id}/status
    if (method == http::verb::get && sub_path == "/status") {
        auto handle = sessions_.get_handle(torrent_id);
        if (!handle.is_valid()) {
            send_error(http::status::internal_server_error, "Invalid torrent handle");
            return;
        }

        auto st = handle.status();
        auto selected = catalog_.selected_file(torrent_id);

        json status_json = {
            {"torrent_id", torrent_id},
            {"name", st.name},
            {"progress", st.progress},
            {"download_rate", st.download_rate},
            {"upload_rate", st.upload_rate},
            {"num_peers", st.num_peers},
            {"num_seeds", st.num_seeds},
            {"total_download", st.total_download},
            {"total_upload", st.total_upload},
            {"state", static_cast<int>(st.state)},
            {"paused", !!(st.flags & lt::torrent_flags::paused)},
            {"has_metadata", catalog_.has_metadata(torrent_id)},
            {"selected_file", selected.has_value() ? json(*selected) : json(nullptr)}
        };

        // Add file-level cache info if a file is selected
        if (selected.has_value()) {
            status_json["offline_ready"] = cache_.is_offline_ready(torrent_id, *selected);
        }

        send_json(http::status::ok, status_json);
        return;
    }

    // GET /api/torrents/{id}/stream-url
    if (method == http::verb::get && sub_path == "/stream-url") {
        auto selected = catalog_.selected_file(torrent_id);
        if (!selected.has_value()) {
            send_error(http::status::bad_request, "No file selected for streaming");
            return;
        }

        auto url = range_server_.stream_url(torrent_id, *selected);
        send_json(http::status::ok, json{
            {"stream_url", url},
            {"file_index", *selected}
        });
        return;
    }

    send_error(http::status::not_found, "Not found");
}

} // namespace seekserve
