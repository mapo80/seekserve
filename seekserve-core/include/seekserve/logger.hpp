#pragma once

#include <atomic>
#include <cstddef>
#include <string>
#include <string_view>
#include <type_traits>
#include <utility>

// The engine's log: one line a message on the standard output, with the time
// and the level, and `{}` for each argument. It takes the place of spdlog and
// fmt, whose formatting of every type weighed about 300 KB in the Android
// library for the strings and whole numbers logged here.
namespace seekserve::logger {

enum class level { debug, info, warn, error, off };

// Messages below `least` are dropped (info at the start).
void set_level(level least);

// Warnings and errors go to the system log too, under the tag "seekserve"
// (Android; elsewhere it changes nothing).
void warnings_to_system_log();

namespace detail {

extern std::atomic<level> least;

// One argument, its type gone: the formatting is in one place, not in a
// template instantiated for every call.
class Arg {
public:
    Arg(bool value) : text_(value ? "true" : "false") {}
    template <typename T, std::enable_if_t<std::is_integral_v<T> && !std::is_same_v<T, bool>, int> = 0>
    Arg(T value) : number_(static_cast<long long>(value)), is_number_(true) {}
    Arg(const char* text) : text_(text ? text : "") {}
    // std::string and the string views, boost's too.
    template <typename T, typename = decltype(std::declval<const T&>().data()),
              typename = decltype(std::declval<const T&>().size())>
    Arg(const T& text) : text_(text.data(), text.size()) {}

    void append_to(std::string& out) const;

private:
    std::string_view text_;
    long long number_ = 0;
    bool is_number_ = false;
};

void write(level at, std::string_view format, const Arg* args, std::size_t count);

template <typename... Args>
void log(level at, std::string_view format, const Args&... args) {
    if (at < least.load(std::memory_order_relaxed)) return;
    if constexpr (sizeof...(args) == 0) {
        write(at, format, nullptr, 0);
    } else {
        const Arg list[] = {Arg(args)...};
        write(at, format, list, sizeof...(args));
    }
}

}  // namespace detail

template <typename... Args>
void debug(std::string_view format, const Args&... args) { detail::log(level::debug, format, args...); }
template <typename... Args>
void info(std::string_view format, const Args&... args) { detail::log(level::info, format, args...); }
template <typename... Args>
void warn(std::string_view format, const Args&... args) { detail::log(level::warn, format, args...); }
template <typename... Args>
void error(std::string_view format, const Args&... args) { detail::log(level::error, format, args...); }

// `format` with each `{}` replaced by the next argument; one without an
// argument stays as it is.
std::string formatted(std::string_view format, const detail::Arg* args, std::size_t count);

}  // namespace seekserve::logger
