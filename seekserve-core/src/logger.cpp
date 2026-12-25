#include "seekserve/logger.hpp"

#include <chrono>
#include <cstdio>
#include <ctime>

#ifdef __ANDROID__
#include <android/log.h>
#endif

namespace seekserve::logger {

namespace {

std::atomic<bool> to_system{false};

constexpr const char* kNames[] = {"debug", "info", "warning", "error"};

#ifdef __ANDROID__
void write_to_system(level at, const std::string& message) {
    __android_log_write(at == level::error ? ANDROID_LOG_ERROR : ANDROID_LOG_WARN, "seekserve",
                        message.c_str());
}
#else
void write_to_system(level, const std::string&) {}
#endif

}  // namespace

namespace detail {

std::atomic<level> least{level::info};

void Arg::append_to(std::string& out) const {
    if (is_number_) {
        out += std::to_string(number_);
    } else {
        out += text_;
    }
}

void write(level at, std::string_view format, const Arg* args, std::size_t count) {
    const auto message = formatted(format, args, count);

    const auto now = std::chrono::system_clock::now();
    const auto seconds = std::chrono::system_clock::to_time_t(now);
    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(now.time_since_epoch()) %
                    std::chrono::seconds(1);
    std::tm local{};
    ::localtime_r(&seconds, &local);
    char when[32];
    std::strftime(when, sizeof when, "%Y-%m-%d %H:%M:%S", &local);

    // One call a line: the stream's own lock keeps the lines of two threads
    // apart.
    std::fprintf(stdout, "[%s.%03d] [%s] %s\n", when, static_cast<int>(ms.count()),
                 kNames[static_cast<int>(at)], message.c_str());
    // As before: what was said is out even if the process ends here.
    std::fflush(stdout);
    if (at >= level::warn && to_system.load(std::memory_order_relaxed)) {
        write_to_system(at, message);
    }
}

}  // namespace detail

void set_level(level least) {
    detail::least.store(least, std::memory_order_relaxed);
}

void warnings_to_system_log() {
    to_system.store(true, std::memory_order_relaxed);
}

std::string formatted(std::string_view format, const detail::Arg* args, std::size_t count) {
    std::string out;
    out.reserve(format.size() + count * 16);
    std::size_t next = 0;
    for (std::size_t from = 0;;) {
        const auto at = next < count ? format.find("{}", from) : std::string_view::npos;
        if (at == std::string_view::npos) {
            out += format.substr(from);
            return out;
        }
        out += format.substr(from, at - from);
        args[next++].append_to(out);
        from = at + 2;
    }
}

}  // namespace seekserve::logger
