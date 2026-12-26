# Streaming Scheduler Policy

## Overview

The StreamingScheduler controls piece download priority using libtorrent's `set_piece_deadline()` API. It optimizes for low-latency streaming and fast seek response.

With startup focus enabled, a new reader primes the initial deadlines at file selection. The first HTTP request still determines the requested position. MP4, MOV and M4V files longer than two pieces reserve one deadline for the final piece when the budget allows. At 125 ms it falls between the first two hot deadlines. Completion, leaving the first piece or a passenger taking the lead retires that reservation.

During regular refills the picker receives up to 32 imminent deadlines as suggestions. It still checks peer availability, allowed-fast pieces and partial downloads. See the [streaming measurements](../README.md#streaming-performance).

## Piece Priority Zones

When a Range request arrives, pieces are categorized into zones:

```
[--- hot window ---][--- lookahead ---][--- background ---]
     100-300ms           2000ms+           priority 1
```

### Hot Window
- **Size**: `hot_window_pieces` (default: 5) pieces around the current playhead
- **Deadline**: Short (100-300ms), increasing with distance from playhead
- **Purpose**: Ensure data is available for immediate playback

### Lookahead
- **Size**: `lookahead_pieces` (default: 20) pieces beyond the hot window
- **Deadline**: Longer (2000ms+), linearly increasing
- **Purpose**: Pre-fetch upcoming data to prevent stalls

### Background
- Remaining file pieces at priority 1 (lowest)
- Downloaded opportunistically for offline availability

## Seek Boost

When the playhead jumps by more than `hot_window_pieces`:

1. All existing deadlines are cleared
2. Hot window is temporarily expanded by `seek_boost_pieces` (default: 10)
3. Boost duration: `seek_boost_duration_ms` (default: 3000ms)
4. After boost expires, window returns to normal size

## The start of a stream

Off by default, set by the host (app BUG-228, BUG-231, BUG-246):

- **Startup focus** (`startup_focus_bytes`, `startup_focus_timeout`): when a reader starts or jumps far, the pieces of its first so many bytes come first and every other wanted piece last, until they are there or the time passed. For an MP4 the last so many bytes come first too, where its index may be.
- **Wait focus** (`wait_focus_after`): a reader that gets no block of the piece it waits for, for this long, gets that piece asked alone, again after each such while, as long as a connected peer that has it sends us blocks.

## A passenger

A read with `role=listener` (something that follows the film, as a subtitle generator) never moves the playhead nor its deadlines. With `need=1`, sent only while the film waits for it, its first `listener_need_pieces` missing pieces get `listener_need_deadline`, outside the player's budget (app BUG-831). While no reader ever came, the passenger leads: its pieces are the only ones with a deadline, for `listener_lead` after its last such read (app BUG-895).

## Two wanted files

With `ss_set_wanted_files` the reader's file has the deadlines and a higher priority; the file behind it downloads at a lower one and takes over when the first is whole.

## Deadline Budget

Maximum concurrent deadline pieces: `deadline_budget` (default: 30). This prevents libtorrent from thrashing when too many pieces have deadlines.

Set by the host (app BUG-897), `urgent_horizon` keeps it lower on a slow download: only the pieces it brings in that long are urgent, at least `urgent_floor_bytes` of them and never fewer than two. libtorrent asks for no block of the first urgent piece while its peers' queues hold more than two seconds of the others, so from slow peers thirty at once complete none; a fast download, or a film of a high bitrate, needs them all. The speed is the torrent's at the last tick, so the limit comes down a few seconds after a collapse. The seek boost has only the room this limit leaves it.

A piece past the end of the window loses its deadline and gets its file's priority again; one behind the playhead keeps it until a jump, as another reader may wait for it. A piece of the startup focus released so waits behind the rest of the focus until that ends.

## Stream Modes

The scheduler operates in three modes with automatic switching:

### Streaming-First (default)
- Aggressive deadlines on hot + lookahead
- Frequent reprioritization on every Range request
- Used when throughput is sufficient

### Download-Assist
- Larger buffers, less frequent reprioritization
- Triggered when `stall_count > stall_count_threshold` (default: 3)

### Download-First
- Pre-buffer before resuming streaming
- Triggered when sustained download rate < `min_sustained_rate` (default: 500 KB/s)
- Returns to streaming-first when `contiguous_bytes > min_contiguous_bytes` (default: 2 MB)

## Mode Switching Criteria

Evaluated every 1 second via `tick()`:

| From | To | Condition |
|------|----|-----------|
| streaming-first | download-assist | stall_count > threshold |
| download-assist | download-first | sustained_rate < min_rate |
| download-first | streaming-first | contiguous_bytes >= min_buffer AND rate OK |
| any | streaming-first | buffer health restored |

## Configuration

All parameters are in `SchedulerConfig`:

```cpp
struct SchedulerConfig {
    int hot_window_pieces = 5;
    int lookahead_pieces = 20;
    int seek_boost_pieces = 10;
    int deadline_budget = 30;
    std::chrono::milliseconds urgent_horizon{0};  // 0 = always deadline_budget
    int64_t urgent_floor_bytes = 2'621'440;
    int seek_boost_duration_ms = 3000;
    int64_t min_contiguous_bytes = 2 * 1024 * 1024;
    int stall_count_threshold = 3;
    double min_sustained_rate = 500'000;

    std::int64_t startup_focus_bytes = 0;            // 0 = off
    std::chrono::milliseconds startup_focus_timeout{30000};
    std::chrono::milliseconds wait_focus_after{0};   // 0 = never
    int listener_need_pieces = 0;                    // 0 = never
    std::chrono::milliseconds listener_need_deadline{0};
    std::chrono::milliseconds listener_lead{30000};
};
```
