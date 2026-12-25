#pragma once

#include <algorithm>
#include <charconv>
#include <optional>
#include <string_view>

// The few shapes of path the two servers answer to. std::regex did this
// before, at the price of about a hundred KB in the library.
namespace seekserve {

inline bool all_digits(std::string_view text) {
    return !text.empty() &&
           std::all_of(text.begin(), text.end(), [](char c) { return c >= '0' && c <= '9'; });
}

// `text` as a number that fits an int; nothing for anything else.
inline std::optional<int> whole_number(std::string_view text) {
    if (!all_digits(text)) return std::nullopt;
    int value = 0;
    const auto [end, error] = std::from_chars(text.data(), text.data() + text.size(), value);
    if (error != std::errc{}) return std::nullopt;
    return value;
}

// What `text` has between `before` and `after`, which it must start and end
// with.
inline std::optional<std::string_view> between(std::string_view text, std::string_view before,
                                               std::string_view after) {
    if (text.size() < before.size() + after.size()) return std::nullopt;
    if (text.substr(0, before.size()) != before) return std::nullopt;
    if (text.substr(text.size() - after.size()) != after) return std::nullopt;
    return text.substr(before.size(), text.size() - before.size() - after.size());
}

struct IdAndRest {
    std::string_view id;    // hexadecimal, never empty
    std::string_view rest;  // empty, or from the next '/' on
};

// "<prefix><id>" or "<prefix><id>/...", as views of `path`.
inline std::optional<IdAndRest> split_id(std::string_view path, std::string_view prefix) {
    if (path.substr(0, prefix.size()) != prefix) return std::nullopt;
    path.remove_prefix(prefix.size());
    const auto slash = std::min(path.find('/'), path.size());
    const auto id = path.substr(0, slash);
    const auto hex = [](char c) {
        return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
    };
    if (id.empty() || !std::all_of(id.begin(), id.end(), hex)) return std::nullopt;
    return IdAndRest{id, path.substr(slash)};
}

}  // namespace seekserve
