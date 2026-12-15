#pragma once

#include <string>
#include <string_view>
#include <vector>

namespace seekserve {

// Trackers that a client takes away from a torrent (app SEC-33, BUG-868):
// the app adds public trackers to every magnet so that a swarm is found
// through Tor (app BUG-56), and must not leave them on a torrent from a
// private source, where an announce outside the source's tracker is an
// activity on the account. The client gives the list; the engine knows no
// tracker of its own.

// A tracker address as two lists compare it: without the spaces around it
// (space, tab, CR, LF only, not other Unicode spaces), lower case (ASCII),
// without a `/` at the end. Values in a magnet are decoded byte by byte, `+`
// as a space; a broken escape is compared as it was written.
std::string normalize_tracker(std::string_view url);

// Whether `url` is one of `list`, after normalize_tracker on both sides.
bool tracker_listed(std::string_view url, const std::vector<std::string>& list);

// `uri` without the `tr` and `tr.<n>` parameters whose decoded value is in
// `list`; every other parameter stays, in its order and as it was written.
// A string that is not a magnet with a query comes back as it is.
std::string magnet_without_trackers(const std::string& uri,
                                    const std::vector<std::string>& list);

}  // namespace seekserve
