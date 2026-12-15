#include "seekserve/tracker_list.hpp"

#include <algorithm>
#include <cctype>
#include <optional>

namespace seekserve {
namespace {

std::string lower(std::string_view text) {
    std::string out(text);
    std::transform(out.begin(), out.end(), out.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return out;
}

bool starts_with_magnet(const std::string& uri) {
    return lower(std::string_view(uri).substr(0, 7)) == "magnet:";
}

// The keys libtorrent reads as trackers (`parse_magnet_uri`): `tr`, or `tr.`
// followed by digits or by nothing, any case.
bool tracker_key(std::string_view key) {
    auto k = lower(key);
    if (k == "tr") return true;
    if (k.compare(0, 3, "tr.") != 0) return false;
    return std::all_of(k.begin() + 3, k.end(),
                       [](unsigned char c) { return std::isdigit(c) != 0; });
}

int hex_value(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

// A query value decoded as a form does it (`+` a space); nothing for a
// broken escape, which is then compared as it was written.
std::optional<std::string> decode_query(std::string_view value) {
    std::string out;
    out.reserve(value.size());
    for (std::size_t i = 0; i < value.size(); ++i) {
        char c = value[i];
        if (c == '+') {
            out.push_back(' ');
        } else if (c == '%') {
            if (i + 2 >= value.size()) return std::nullopt;
            int hi = hex_value(value[i + 1]);
            int lo = hex_value(value[i + 2]);
            if (hi < 0 || lo < 0) return std::nullopt;
            out.push_back(static_cast<char>(hi * 16 + lo));
            i += 2;
        } else {
            out.push_back(c);
        }
    }
    return out;
}

bool listed_parameter(std::string_view param, const std::vector<std::string>& list) {
    auto eq = param.find('=');
    if (eq == std::string_view::npos || !tracker_key(param.substr(0, eq))) return false;
    auto raw = param.substr(eq + 1);
    auto decoded = decode_query(raw);
    return tracker_listed(decoded ? std::string_view(*decoded) : raw, list);
}

}  // namespace

std::string normalize_tracker(std::string_view url) {
    const auto first = url.find_first_not_of(" \t\r\n");
    if (first == std::string_view::npos) return "";
    const auto last = url.find_last_not_of(" \t\r\n");
    auto out = lower(url.substr(first, last - first + 1));
    if (!out.empty() && out.back() == '/') out.pop_back();
    return out;
}

bool tracker_listed(std::string_view url, const std::vector<std::string>& list) {
    const auto wanted = normalize_tracker(url);
    if (wanted.empty()) return false;
    return std::any_of(list.begin(), list.end(),
                       [&](const std::string& t) { return normalize_tracker(t) == wanted; });
}

std::string magnet_without_trackers(const std::string& uri,
                                    const std::vector<std::string>& list) {
    const auto query = uri.find('?');
    if (list.empty() || query == std::string::npos || !starts_with_magnet(uri)) return uri;

    std::string out = uri.substr(0, query + 1);
    bool first = true;
    std::size_t start = query + 1;
    while (start <= uri.size()) {
        auto end = uri.find('&', start);
        if (end == std::string::npos) end = uri.size();
        auto param = std::string_view(uri).substr(start, end - start);
        if (!listed_parameter(param, list)) {
            if (!first) out.push_back('&');
            out.append(param);
            first = false;
        }
        start = end + 1;
    }
    return out;
}

}  // namespace seekserve
