#include "seekserve/session_manager.hpp"
#include "seekserve/measured_settings.hpp"

#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/hex.hpp>
#include <libtorrent/aux_/session_impl.hpp>

#include <spdlog/spdlog.h>

#include <fstream>

// WebRTC talks to its peers over UDP, outside the SOCKS proxy: with WebTorrent
// not asked for, a libtorrent built with it must not reach an app.
#if TORRENT_USE_RTC && !SEEKSERVE_WEBTORRENT
#error "libtorrent is built with WebTorrent, SEEKSERVE_ENABLE_WEBTORRENT is OFF"
#endif

namespace seekserve {

TorrentSessionManager::TorrentSessionManager(const SessionConfig& config)
    : config_(config)
{
    auto params = measured_session(make_settings(config));
    // Who gave and got bytes of pieces, counted by each connection (app
    // DEC-995, DEC-996, BUG-792).
    if (config_.peer_share_interval.count() > 0) {
        params.extensions.push_back(make_peer_share_plugin(peer_shares_, config_.peer_share_interval));
    }
    session_ = std::make_unique<lt::session>(std::move(params));
    if (!config_.ca_cert_file.empty()) {
        load_tracker_cas(config_.ca_cert_file);
    }
    dispatcher_.start(*session_);
    spdlog::info("TorrentSessionManager: session created (save_path={})", config_.save_path);
}

TorrentSessionManager::~TorrentSessionManager() {
    spdlog::info("TorrentSessionManager: shutting down");
    dispatcher_.stop();
    session_->abort();
}

lt::settings_pack TorrentSessionManager::make_settings(const SessionConfig& config) {
    lt::settings_pack sp;

    sp.set_int(lt::settings_pack::alert_mask,
        lt::alert_category::status
        | lt::alert_category::piece_progress
        | lt::alert_category::error
        | lt::alert_category::storage
        | lt::alert_category::dht
        // file_completed_alert (file_completed events, offline cache)
        | lt::alert_category::file_progress);

    // Bind on all interfaces: required for BitTorrent peer connectivity.
    // Loopback-only binding breaks DHT and outbound peer connections.
    // LAN discovery protocols (UPnP/NAT-PMP/LSD) are disabled separately below.
    sp.set_str(lt::settings_pack::listen_interfaces,
        "0.0.0.0:" + std::to_string(config.listen_port_start) +
        ",[::0]:" + std::to_string(config.listen_port_start));

    // Disable LAN discovery protocols (UPnP, NAT-PMP, LSD)
    // These broadcast the engine's presence on the local network
    sp.set_bool(lt::settings_pack::enable_upnp, false);
    sp.set_bool(lt::settings_pack::enable_natpmp, false);
    sp.set_bool(lt::settings_pack::enable_lsd, false);

    // Prefer MSE/PE RC4 encryption but accept plaintext as fallback.
    // pe_forced excluded too many peers (old clients, seedboxes without MSE)
    // causing very low download speeds. Privacy is already guaranteed by
    // anonymous_mode, spoofed user_agent/peer_fingerprint, and DoH.
    sp.set_int(lt::settings_pack::out_enc_policy,
        lt::settings_pack::pe_enabled);
    sp.set_int(lt::settings_pack::in_enc_policy,
        lt::settings_pack::pe_enabled);
    sp.set_int(lt::settings_pack::allowed_enc_level,
        lt::settings_pack::pe_rc4);

    // Anonymous mode: suppresses client version in BEP-10 extension handshake,
    // uses generic user-agent toward trackers, omits private IPs from announces
    sp.set_bool(lt::settings_pack::anonymous_mode, true);

    // Override user-agent sent to HTTP trackers.
    // Generic string prevents client fingerprinting at the tracker layer.
    sp.set_str(lt::settings_pack::user_agent, "Mozilla/5.0");

    // Suppress client version field ("v") in BEP-10 extension handshake.
    // Empty string means libtorrent omits the field entirely.
    sp.set_str(lt::settings_pack::handshake_client_version, "");

    // Override peer ID prefix (first 8 bytes of the 20-byte peer ID).
    // Default "-lt{ver}-" identifies libtorrent; spoof as a common client
    // to prevent client fingerprinting. Remaining 12 bytes are random.
    sp.set_str(lt::settings_pack::peer_fingerprint, "-UT3600-");

    sp.set_int(lt::settings_pack::request_timeout, 10);
    sp.set_int(lt::settings_pack::peer_timeout, 30);
    sp.set_bool(lt::settings_pack::close_redundant_connections,
        config.close_redundant_connections);
    sp.set_int(lt::settings_pack::min_reconnect_time,
        static_cast<int>(config.min_reconnect_time.count()));
    // A finished torrent with its tap closed makes no connection only to give
    // (app DEC-996), and a limit counts the pieces and the protocol only,
    // never an estimate of the acknowledgements of what comes in.
    if (!config.share_when_finished) {
        sp.set_bool(lt::settings_pack::seeding_outgoing_connections, false);
        sp.set_bool(lt::settings_pack::rate_limit_ip_overhead, false);
    }
    sp.set_bool(lt::settings_pack::strict_end_game_mode, false);
    sp.set_bool(lt::settings_pack::announce_to_all_tiers, true);
    sp.set_bool(lt::settings_pack::announce_to_all_trackers, true);
    sp.set_bool(lt::settings_pack::enable_dht, true);

    sp.set_int(lt::settings_pack::alert_queue_size, config.alert_queue_size);

    if (config.max_active_downloads > 0) {
        sp.set_int(lt::settings_pack::active_downloads, config.max_active_downloads);
    }

#if TORRENT_USE_RTC
    if (config.enable_webtorrent) {
        sp.set_str(lt::settings_pack::webtorrent_stun_server, "stun.l.google.com:19302");
        spdlog::info("WebTorrent enabled (STUN: stun.l.google.com:19302)");
    }
#endif

    keep_measured_settings(sp, config);
    apply_proxy_settings(sp, config.proxy);

    return sp;
}

void TorrentSessionManager::apply_proxy_settings(lt::settings_pack& sp, const ProxyConfig& proxy) {
    if (proxy.enabled) {
        sp.set_int(lt::settings_pack::proxy_type, lt::settings_pack::socks5);
        sp.set_str(lt::settings_pack::proxy_hostname, proxy.hostname);
        sp.set_int(lt::settings_pack::proxy_port, proxy.port);
        sp.set_bool(lt::settings_pack::proxy_hostnames, true);
        sp.set_bool(lt::settings_pack::proxy_peer_connections, true);
        sp.set_bool(lt::settings_pack::proxy_tracker_connections, true);
        // DHT uses UDP which SOCKS5 cannot proxy — disable to prevent IP leaks
        sp.set_bool(lt::settings_pack::enable_dht, false);
        // uTP runs over UDP, which a Tor SOCKS5 proxy cannot carry: libtorrent
        // would drop the packets anyway, but it would still accept incoming
        // uTP on its UDP socket. Peer connections go over TCP only.
        sp.set_bool(lt::settings_pack::enable_outgoing_utp, false);
        sp.set_bool(lt::settings_pack::enable_incoming_utp, false);
        spdlog::info("SOCKS5 proxy enabled: {}:{}", proxy.hostname, proxy.port);
    } else {
        sp.set_int(lt::settings_pack::proxy_type, lt::settings_pack::none);
        sp.set_bool(lt::settings_pack::enable_dht, true);
        sp.set_bool(lt::settings_pack::enable_outgoing_utp, true);
        sp.set_bool(lt::settings_pack::enable_incoming_utp, true);
        spdlog::info("Proxy disabled, DHT re-enabled");
    }
}

// libtorrent checks HTTPS trackers and web seeds against OpenSSL's default CA
// locations. On Android those do not exist, and OpenSSL ignores SSL_CERT_FILE
// in app processes (AT_SECURE is set), so every HTTPS announce failed with
// "certificate verify failed". The public API has no hook for the CAs: they
// go into the SSL context libtorrent keeps for those connections, right after
// the session is created and before any tracker is contacted.
void TorrentSessionManager::load_tracker_cas(const std::string& ca_file) {
#if TORRENT_USE_SSL && defined TORRENT_USE_OPENSSL
    auto impl = session_->native_handle();
    // ssl_ctx() is public in session_interface, private in session_impl.
    lt::aux::session_interface* ses = impl.get();
    auto* ctx = ses ? ses->ssl_ctx() : nullptr;
    if (ctx && SSL_CTX_load_verify_locations(ctx->native_handle(), ca_file.c_str(), nullptr) == 1) {
        spdlog::info("TorrentSessionManager: tracker CAs loaded from {}", ca_file);
        return;
    }
    spdlog::warn("TorrentSessionManager: tracker CAs not loaded from {}", ca_file);
#else
    spdlog::warn("TorrentSessionManager: built without OpenSSL, ca_cert_file ignored");
#endif
}

void TorrentSessionManager::set_proxy(const ProxyConfig& proxy) {
    config_.proxy = proxy;
    lt::settings_pack sp;
    apply_proxy_settings(sp, proxy);
    session_->apply_settings(std::move(sp));
}

void TorrentSessionManager::set_upload_gear(UploadGear gear) {
    session_->apply_settings(upload_gear_settings(gear, config_.reduced_upload_slots));
}

namespace {

// What the .torrent at `path` says when it is of the torrent `wanted`, the
// hashes of a magnet, which may have only one of a hybrid's two; nothing for
// any other file, or one that cannot be read. The log names neither.
std::optional<lt::add_torrent_params> torrent_of(const std::string& path,
                                                 const lt::info_hash_t& wanted) {
    lt::error_code ec;
    auto params = lt::load_torrent_file(path, ec, lt::load_torrent_limits{});
    if (ec || !params.ti) {
        spdlog::warn("TorrentSessionManager: a magnet's .torrent not read: {}", ec.message());
        return std::nullopt;
    }
    const auto has = params.ti->info_hashes();
    const bool same = wanted.has_v1() ? has.v1 == wanted.v1 : has.v2 == wanted.v2;
    if (!same) {
        spdlog::warn("TorrentSessionManager: the .torrent is of another magnet, not used");
        return std::nullopt;
    }
    return params;
}

// The metadata of `file` and what its reader says beside it (the names of
// files that had the same one, the v2 hashes). Not its trackers, web seeds
// and nodes: those are the magnet's, which the client may have changed.
void take_metadata(lt::add_torrent_params& magnet, const lt::add_torrent_params& file) {
    magnet.ti = file.ti;
    magnet.renamed_files = file.renamed_files;
    magnet.merkle_trees = file.merkle_trees;
    magnet.merkle_tree_mask = file.merkle_tree_mask;
    magnet.verified_leaf_hashes = file.verified_leaf_hashes;
}

}  // namespace

Result<TorrentId> TorrentSessionManager::add_torrent(const AddTorrentParams& params) {
    lt::add_torrent_params atp;
    std::optional<lt::add_torrent_params> metadata;

    if (params.uri.substr(0, 7) == "magnet:") {
        lt::error_code ec;
        lt::parse_magnet_uri(params.uri, atp, ec);
        if (ec) {
            spdlog::error("Failed to parse magnet URI: {}", ec.message());
            return make_error_code(errc::invalid_argument);
        }
        if (!params.torrent_file.empty()) {
            metadata = torrent_of(params.torrent_file, atp.info_hashes);
        }
    } else {
        lt::error_code ec;
        atp = lt::load_torrent_file(params.uri, ec, lt::load_torrent_limits{});
        if (ec) {
            spdlog::error("Failed to load .torrent file '{}': {}", params.uri, ec.message());
            return make_error_code(errc::invalid_argument);
        }
    }

    atp.save_path = params.save_path.empty() ? config_.save_path : params.save_path;

    // Start at once, outside the download queue: fetching metadata and
    // streaming must not wait for a queue slot. resume_torrent makes the
    // torrent auto-managed, which is how a background download joins the
    // queue (max_active_downloads).
    atp.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::paused);
    // A torrent restored after a restart waits for whoever starts it.
    if (params.paused) atp.flags |= lt::torrent_flags::paused;

    for (const auto& tracker : config_.extra_trackers) {
        atp.trackers.push_back(tracker);
    }

    // The id is fixed here, from what the add knows, and the torrent carries
    // it in its userdata: its alerts are matched by it even before handles_
    // has it, and when libtorrent adds a hash with the metadata.
    auto id = id_from_hashes(atp.ti ? atp.ti->info_hashes() : atp.info_hashes);
    {
        std::lock_guard lock(mu_);
        atp.userdata = lt::client_data_t(&ids_.try_emplace(id, id).first->second);
    }
    // After the id, which stays the magnet's: the file of a hybrid also has
    // the v2 hash.
    if (metadata) take_metadata(atp, *metadata);

    lt::torrent_handle h = session_->add_torrent(std::move(atp));
    // It was here already, from its magnet alone, and still waits.
    if (metadata && !h.torrent_file()) h.set_metadata(metadata->ti->info_section());
    // Already in the session: libtorrent returns that torrent, still under the
    // id it was first added with. Hashing it again would give its v2 id once a
    // hybrid added by v1 has its metadata (app BUG-71).
    if (auto existing = id_of(h)) {
        id = *existing;
    }

    {
        std::lock_guard lock(mu_);
        handles_[id] = h;
    }

    spdlog::info("TorrentSessionManager: added torrent {}", id);
    return id;
}

Result<TorrentId> TorrentSessionManager::restore_torrent(const TorrentId& id,
                                                         lt::add_torrent_params atp) {
    if (id.empty() || (!atp.ti && !atp.info_hashes.has_v1() && !atp.info_hashes.has_v2())) {
        return make_error_code(errc::invalid_argument);
    }

    // The files are where this engine keeps them, wherever they were when
    // the resume data was written.
    atp.save_path = config_.save_path;

    // Paused and outside the queue, whatever it was doing before: nothing
    // downloads or seeds after a restart until it is started.
    atp.flags &= ~lt::torrent_flags::auto_managed;
    atp.flags |= lt::torrent_flags::paused;

    {
        std::lock_guard lock(mu_);
        atp.userdata = lt::client_data_t(&ids_.try_emplace(id, id).first->second);
    }

    lt::error_code ec;
    lt::torrent_handle h = session_->add_torrent(std::move(atp), ec);
    if (ec || !h.is_valid()) {
        spdlog::error("Failed to restore torrent {}: {}", id, ec.message());
        return make_error_code(errc::invalid_argument);
    }

    {
        std::lock_guard lock(mu_);
        handles_[id] = h;
    }

    spdlog::info("TorrentSessionManager: restored torrent {} from its resume data", id);
    return id;
}

Result<void> TorrentSessionManager::remove_torrent(const TorrentId& id, bool delete_files) {
    std::lock_guard lock(mu_);
    auto it = handles_.find(id);
    if (it == handles_.end()) {
        return make_error_code(errc::torrent_not_found);
    }

    lt::remove_flags_t flags{};
    if (delete_files) {
        flags = lt::session::delete_files;
    }

    session_->remove_torrent(it->second, flags);
    handles_.erase(it);
    spdlog::info("TorrentSessionManager: removed torrent {}", id);
    return Result<void>{};
}

std::shared_ptr<PeerShareBook> TorrentSessionManager::peer_share(const TorrentId& id) const {
    return peer_shares_->find(id);
}

lt::torrent_handle TorrentSessionManager::get_handle(const TorrentId& id) const {
    std::lock_guard lock(mu_);
    auto it = handles_.find(id);
    if (it == handles_.end()) {
        return {};
    }
    return it->second;
}

bool TorrentSessionManager::has_torrent(const TorrentId& id) const {
    std::lock_guard lock(mu_);
    return handles_.count(id) > 0;
}

std::vector<TorrentId> TorrentSessionManager::list_torrents() const {
    std::lock_guard lock(mu_);
    std::vector<TorrentId> ids;
    ids.reserve(handles_.size());
    for (const auto& [id, _] : handles_) {
        ids.push_back(id);
    }
    return ids;
}

std::optional<TorrentId> TorrentSessionManager::id_of(const lt::torrent_handle& h) const {
    // Entries of ids_ are never erased or changed, so no lock is needed.
    if (auto* id = h.userdata().get<TorrentId>()) {
        return *id;
    }
    return std::nullopt;
}

TorrentId TorrentSessionManager::id_from_hashes(const lt::info_hash_t& ih) {
    if (ih.has_v2()) {
        return lt::aux::to_hex({ih.v2.data(), static_cast<ptrdiff_t>(ih.v2.size())});
    }
    return lt::aux::to_hex({ih.v1.data(), static_cast<ptrdiff_t>(ih.v1.size())});
}

} // namespace seekserve
