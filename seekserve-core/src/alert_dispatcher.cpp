#include "seekserve/alert_dispatcher.hpp"

#include "seekserve/logger.hpp"

namespace seekserve {

AlertDispatcher::~AlertDispatcher() {
    stop();
}

void AlertDispatcher::start(lt::session& ses) {
    if (running_.exchange(true)) return;

    ses.set_alert_notify([this]() {
        std::lock_guard lock(notify_mu_);
        notified_ = true;
        notify_cv_.notify_one();
    });

    thread_ = std::thread([this, &ses]() { run(ses); });
}

void AlertDispatcher::stop() {
    if (!running_.exchange(false)) return;

    {
        std::lock_guard lock(notify_mu_);
        notify_cv_.notify_one();
    }

    if (thread_.joinable()) {
        thread_.join();
    }
}

void AlertDispatcher::run(lt::session& ses) {
    logger::debug("AlertDispatcher: started");

    while (running_.load()) {
        {
            std::unique_lock lock(notify_mu_);
            // The queue may have become nonempty while we ran a handler.
            // libtorrent only notifies on the empty-to-nonempty transition.
            notify_cv_.wait(lock, [this] { return notified_ || !running_.load(); });
            notified_ = false;
        }

        if (!running_.load()) break;

        std::vector<lt::alert*> alerts;
        ses.pop_alerts(&alerts);

        std::lock_guard lock(mu_);
        for (const auto* alert : alerts) {
            auto it = handlers_.find(alert->type());
            if (it != handlers_.end()) {
                try {
                    it->second(alert);
                } catch (const std::exception& e) {
                    logger::error("AlertDispatcher: handler exception for alert type {}: {}",
                                  alert->type(), e.what());
                }
            }
        }
    }

    ses.set_alert_notify({});
    logger::debug("AlertDispatcher: stopped");
}

} // namespace seekserve
