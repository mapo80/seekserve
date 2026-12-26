# Network recovery and piece scheduling

26 December 2026 · Apple M2 Pro · macOS 26.3 · slim Debug · synthetic data over loopback

## Verification on the final 0016 build

The full local suite on the SDK through `67e7971` passed 618 GoogleTest cases across 66 suites. The slim build skipped one test that requires RTTI. Two optional benchmarks were disabled by default. The separate local demo also passed. The loopback filters exclude the three C API constructors that can enable public discovery.

| Binary | Suites | Passed | Skipped | Disabled |
|---|---:|---:|---:|---:|
| Unit | 43 | 381 | 1 | 1 |
| C API | 1 | 53 | 0 | 0 |
| Integration | 22 | 184 | 0 | 1 |

The first full run with 0016 had 617 passes, one skip and one failure. In `StuckBlocks.TheEngineAsksAnotherPeerForThem` the engine issued a kick and the Range returned HTTP 206 after 5,544 ms. The final status sample at the four-second deadline showed just one seed. It requires two seeds, a waiting reader and a new kick at the same time. The complete rerun passed with the same binaries and thresholds. The Range server recorded 2,757 ms of waiting on the successful repeat, including the deliberate stall.

These are individual measurements during the two full suite runs. See the 15-pair comparison below for the distribution before the last shutdown-only patch.

| One run each | Initial full run | Full rerun |
|---|---:|---:|
| First piece from a known peer | 133 ms | 129 ms |
| Distant first Range | 508 ms | 506 ms |
| MP4 head → tail → head | 507 ms | 507 ms |
| HTTP recovery after full restoration | 145 ms | 142 ms |
| Downloaded from pause to response | 324,608 B | 318,464 B |

## Recovery and decoding through patch 0015

The SDK through `5e3e46a` predates [patch 0016](../../patches/libtorrent/0016-snapshot-the-final-file-priorities.patch), which changes how a requested disk flush captures the last file selection on shutdown. The complete validation of that change is reported separately below. These are local HTTP and FFmpeg measurements. For the Android display clock see [visible frames on Android](android-visible.md).

**The median recovery time fell from 996 to 146 ms** across [15 alternating pairs](data/http-recovery-0015.csv), a reduction of 85.3% between medians. The candidate recovered sooner in 14 of the 15 pairs. The median of the individual savings was 758 ms. Sorted paired savings 4 through 12 spanned 518–1,217 ms. In the first pair the candidate took 299 ms longer.

Both executables ran `PassengerLeads.CachedSeeksDuringOutageAndPendingRangeRecovers` against the same calibrated SOCKS5 fixture. Each process used local metadata, a known seeder and a fresh cache. After the proxy held an actual packet for 1,200 ms it delivered at 32 KiB/s for 600 ms. **The recovery clock starts at restoration to 2 MiB/s and ends when the full 256 KiB Range body arrives.** The pending request has already waited through the outage and the slow phase. The probe validates any cache hits, then keeps the first distant Range that stays pending for 1,200 ms while the proxy holds data.

| Across 15 processes per build | 0.5.7 at `41bb711` | Through 0015 |
|---|---:|---:|
| Recovery p50 | 996 ms | 146 ms |
| Recovery minimum – maximum | 642–6,621 ms | 132–1,307 ms |
| Median downloaded bytes from pause to response | 1,678,848 | 314,368 |
| Median initial jump at 1 MiB/s, including hits | 1,780 ms | 299 ms |
| Median of per-process cached p50, 30 reads of 256 KiB | 4.961 ms | 4.414 ms |
| Median of per-process cached p95 | 6.997 ms | 7.551 ms |
| Slowest individual cached read | 15.909 ms | 425.401 ms |
| Processes passing all assertions | 14/15 | 15/15 |

The release exceeded the 5,000 ms recovery limit in pair 10. Its result remains in the table. The release requested one missing piece in the range 43–45 and the candidate always requested piece 45. Each odd pair started with the release. Before a pair, the runner waited for one-minute host load below 25, capped at three minutes per group and twelve minutes overall. Pair starts ranged from 14.64 to 24.36. The host could still become busy while a process ran. Cached p95 got slower in this series. Individual requests on this host sometimes took longer than a second.

Earlier stress runs through 0014 produced 13/15 and 14/15 recovery wins, with medians of 782 → 216 and 1,027 → 153 ms respectively. The release missed the cached-read limit in the first series. The candidate missed it in the second at 106.395 ms p95 against 100 ms. In the first series one known-peer startup took 10,000 ms against the 950 ms limit. Those failed checks are retained separately from the fresh 0015 series.

### Startup, long reads and FFmpeg

All 20 startup and outage checks across five repetitions passed through 0015. The median known-peer first piece took 174 ms at 2 MiB/s. A distant first Range took 507 ms at 512 KiB/s. The MP4 head → tail → head sequence took 576 ms at 1 MiB/s. The three sequential reads per mode were variable. They reached 1,074 KiB/s at the median without delay (824–2,036 KiB/s) and 1,536 KiB/s with a 150 ms delay (1,015–1,583 KiB/s). These samples cannot establish a throughput gain.

The [FFmpeg data](data/frame-recovery-0015.csv) groups three trials per container. Each mode starts independently. A row joins runs by container and repetition number. `before_selection_ms` is time spent before the tap. `first_ms` starts with selection and ends at the first correct software-decoded frame hash. For each cold run we summed both clocks before computing the median.

| Median in ms | Cold add to hash | Preparation | Tap after preparation | Tap during partial prefetch |
|---|---:|---:|---:|---:|
| Front-index MP4 | 539 | 2,339 | 86 | 1,651 |
| MKV | 568 | 2,209 | 132 | 1,604 |
| Tail-index MP4 | 1,106 | 2,236 | 79 | 1,640 |
| All nine | 598 | 2,224 | 86 | 1,640 |

Prepared taps ranged from 47 to 1,013 ms. For 36 nonzero disk seeks the median was 85.5 ms, p95 was 185 ms and the slowest was 582 ms. The decoder matched 3,888 consecutive frame hashes across 27 playback runs, all 45 disk positions including the first frame and all 45 fault or control frames.

The separate fault replay used 1 MiB/s and the same 1,200 ms blackout and 600 ms slow phase. The CSV uses the same units as the log. It includes the elapsed time until an actual packet was blocked, the time of full restoration and the recovery interval. The control seek had one 8,991 ms outlier. The initial open in the interrupted-seek series reached 7,326 ms before that fault was armed.

| Nine trials per operation | Total p50 | Total maximum | After restoration p50 | After restoration maximum |
|---|---:|---:|---:|---:|
| Control selection | 536 ms | 868 ms | — | — |
| Control seek | 775 ms | 8,991 ms | — | — |
| Interruption at selection | 2,371 ms | 3,738 ms | 555 ms | 1,922 ms |
| Interruption during seek | 2,581 ms | 4,655 ms | 530 ms | 2,786 ms |

## Playback correctness and teardown through patch 0016

### Verified bytes at a file change

The full offline run through 0014 passed the priority assertion in `MultiFileTorrent.ThePlayersFileComesFirst` and failed a later comparison against the seeder's bytes. A controlled disk test reproduced the failure. Piece 288 had passed its hash check while one mapped write was held before the OS call. Both files measured 4,195,538 bytes. The local copy differed from byte 4,189,283, exactly the start of the pending piece in E02. After the write completed the entire file matched.

**The player could receive HTTP 206 with incorrect data.** Selecting E02 while that write was pending advertised `offline_ready=true`. The real Range server returned 4,096 bytes for the tail, but the body differed from the seeder. Status and length alone would have missed the problem.

| Same blocked write, file change and tail Range | Correct body | Offline marker held until write | Source during write |
|---|---|---|---|
| Through 0014 | No | No | Direct file read |
| ByteSource correction alone | Yes | No | libtorrent |
| Completion correction alone | No | Yes | Direct file read |
| Both corrections | Yes | Yes | libtorrent |

[ByteSource](../../seekserve-core/src/byte_source.cpp) samples the download queue immediately after taking the availability snapshot. A piece still being written goes through libtorrent's store buffer. Pieces already persisted keep their direct file reads. An empty snapshot skips the extra query. [Patch 0015](../../patches/libtorrent/0015-notify-completion-after-pending-writes.patch) keeps the picker while a seed has outstanding writes. File notifications resume from the first pending piece on the normal disk callbacks. A reader can request the data as soon as it is verified. The file notification waits for completed writes. This is a visibility check for readers, with no power-loss durability guarantee.

The opt-in `DelayedWrite.*` tests use a private build of the mapped disk backend, an isolated SOCKS5 seeder and a real loopback HTTP request. The normal SDK contains no fault injection. The tests verify the response body and the source of the bytes while the write is still blocked. After releasing it, they compare the entire file and verify a new selection reads directly from disk. The first three scenarios cover a background file, a complete seed and an active reader of a 128 KiB piece with one of its eight blocks held.

Against the pre-fix code all three named cases failed on each of three repetitions. All nine exposed an early notification and offline marker. The two file-change cases also returned six incorrect HTTP bodies. With both fixes the same fixtures passed 9/9 cases.

An experimental disk fence delayed the active reader by 11,370 ms until the fault's safety release. It was discarded. With the normal write callbacks the same controlled requests finished in 1 and 11 ms before the write resumed. These two observations demonstrate ordering under the injected fault. They are too few to estimate latency percentiles.

### Latest selection at shutdown

`DelayedWrite.ShutdownStoresTheLastOfTwoQueuedFileSelections` holds the first 16 KiB block of piece 36, a 128 KiB piece. E02 is playing with E03 in the background. The test queues E01 with E02 behind it, then E02 alone. It verifies that E03 is still present before the disk worker can complete those requests. The test releases the write when shutdown submits a flush. The test then reopens the cache and reads the saved file priorities in order for E01, the subtitle file, E02 and E03.

In ten alternating pairs, all ten snapshots through 0015 retained the earlier priorities `[7, 7, 4, 0]`. Three of those shutdowns warned about an unanswered resume request. Seven returned without that warning. All ten snapshots with [patch 0016](../../patches/libtorrent/0016-snapshot-the-final-file-priorities.patch) stored `[0, 4, 4, 0]`. The named regression test also failed 3/3 times before the change and passed 3/3 after it.

The first priority callback can enqueue the last selection behind an existing disk flush. When saving with a requested flush and a priority job still outstanding, libtorrent now waits asynchronously for that callback and repeats the fence if another such job remains. Regular saves, streaming reads and the shutdown timeout are unchanged. During an earlier five-run development check one patched shutdown exceeded the existing three-second wait under load. A slow or unresponsive disk can still prevent a final save.

`DelayedWrite.AFullDiskLeavesTheFileIncompleteAndAppliesTheLastSelection` injects `ENOSPC` for the same block. It verifies the final selection, the removal of the earlier background file and the absence of both file completion and offline availability. Both builds passed two focused runs each.

### Limits under a stalled disk

Changing files while part of a multi-block piece is still on the disk queue can wait for an outstanding file-priority operation. With a synthetic 12-second write stall, four requests returned correct bytes but took 11,611–12,546 ms. In the active-reader case above, keeping the same selection allowed other blocks to be read immediately.

An experiment deferred priority submission and reduced those four waits to 9, 2, 49 and 28 ms. It lost a queued selection on a full disk and failed to preserve the final selection on shutdown. We rejected that change. Patch 0016 only corrects the saved priorities during a flush.

### Selected episode before background work

The preceding full run had exposed a different failure in `MultiFileTorrent.ThePlayersFileComesFirst`. E02 had reached 1,064,310 bytes when the foreground file completed, above the 1,048,884-byte limit. A seeder-side trace caught the shared boundary piece 32 followed by 56 consecutive lower-priority pieces 33 through 88. That put 917,504 bytes of requests ahead of E01's missing piece 11.

A deterministic picker control starts from that boundary with a two-block request and a contiguous target of 57. Before [patch 0014](../../patches/libtorrent/0014-preserve-priority-between-contiguous-runs.patch) the picker returned all 57 pieces from 32 to 88 in 10/10 trials. With the patch the result was exactly 32 and 11 in 10/10 trials. The picker stops expanding at either priority boundary. It can still use a lower priority when the higher priority cannot fill the request.

Three new priority assertions failed 5/5 times each before the patch. The equal-priority control and two previous final-write cases remained green. After the patch all six `LibtorrentPiecePicker.*` tests passed across five repeats. Five unmodified integration runs and ten instrumented runs passed. Five of the latter held the peer until the priorities were installed. The largest observed E02 transfer at E01 completion was 329,663 bytes across the ten runs. The integration byte limit and the final full-file comparison are unchanged.

### Session destruction after removal

`CApiTest.CallsOnATorrentBeingRemovedAreErrors` stalled during shutdown after 200 removals with four concurrent callers. `LibtorrentRemoval.AQueuedResumeOnlyArmsTheTimerOfALiveTorrent` reproduced a queued resume arming a timer on an aborted torrent 5/5 times. [Patch 0013](../../patches/libtorrent/0013-ignore-late-announces-after-removal.patch) prevents that timer and leaves the live torrent's timer intact. The same test passed 5/5 times after the change.

A separate probe measured only destruction of a session with one removed torrent and a queued resume. The five paired runs alternated order. Both versions returned naturally. There were no peers, trackers, public discovery or transfers.

| Session destruction in ms | Before 0013 | With 0013 |
|---|---:|---:|
| Median | 59,445.868 | 4.289 |
| Minimum – maximum | 59,244.685–59,613.996 | 2.449–14.136 |

The saving concerns teardown of this race. Playback timing starts on a different clock.

### Reliability of the local tests

- The C API harness had two copies of SQLite in the same process. An external process observed both database and shared-memory locks disappear after a single resume query in 5/5 attempts. [SQLite describes this hazard in section 2.3](https://www.sqlite.org/howtocorrupt.html). The original SIGBUS occurred during a concurrent WAL write. The lock loss was reproducible. The page-in failure itself was not reproduced. The test reader now runs in a child process via `posix_spawn`. Lock retention and missing-database cases passed 5/5 each. Seventeen reader controls include live committed and uncommitted WAL data. The two timer cases passed 15/15 each. No database or public API change was needed.
- `StuckBlocks.TheEngineAsksAnotherPeerForThem` failed its recovery-kick assertion in three focused runs because the peers could still make progress. The test now holds a real packet while two seeders are present and a reader is waiting for piece 30. It requires the kick counter to increase before resuming the original bandwidth limits. The five focused replays returned HTTP 206 after 2,677–3,457 ms, including the pause. Disabling wait focus made both kick assertions fail even though the Range returned HTTP 206. The original 12-second limit remains in place.

### Final local validation

The slim Debug build on this Mac used two low-priority workers and a temporary directory on the same external volume. All 16 patches passed reverse checks. Reversing them together and then applying them in order reproduced all 29 affected files byte for byte. The upstream picker suite passed 148/148. Five translation units also passed syntax checks with streaming disabled. Five repeats of the six local picker cases and the removal test passed 35/35.

The five delayed-write tests ran separately from the standard script. Under high host load the first series passed 13/15. Both failures were the shutdown case, with a warning that one resume request still had no answer at three seconds. The previous selection remained in the cache. An unchanged repeat started below a one-minute load of 25 and passed 15/15. All HTTP bodies, offline marker checks and full-disk cases passed in both series. No test threshold, priority bound or shutdown timeout was increased.

## Earlier calibrated comparison through 0012

The original five-pair result was 761 → 847 ms. To test the fix we rebuilt the release and the candidate and repeated both under the same traffic shaper. We also retained the initial streaming build as a control. All tests use a known peer and local metadata. There is no public discovery. Results measure this link, cache state and machine.

**Recovery dropped from 744 to 141 ms** at the median across 15 pairs (81.0%). This clock begins at the return to 2 MiB/s. The request has already waited through 1,200 ms with a real packet blocked and another 600 ms at 32 KiB/s. [Patch 0010](../../patches/libtorrent/0010-bound-streaming-request-backlog.patch) bounds speculative work with active deadlines and lets the requested piece take priority over an old partial. The smaller queue leaves fewer stale bytes ahead of the requested Range.

| `PassengerLeads.CachedSeeksDuringOutageAndPendingRangeRecovers` | 0.5.7 | Initial streaming build through 0009 | Through 0012 |
|---|---:|---:|---:|
| HTTP recovery p50 / p95 | 744 / 1,224 ms | 641 / 758 ms | **141 / 178 ms** |
| Recovery minimum – maximum | 554–1,224 ms | 198–758 ms | 136–178 ms |
| Median downloaded bytes from pause to response | 1,576,960 | 1,363,968 | 314,368 |
| Median jump 0 → 12 at 1 MiB/s, including hits | 1,231 ms | 749 ms | 296 ms |
| Median of 30 cached 256 KiB reads per trial, p50 / p95 | 3.87 / 5.99 ms | 2.81 / 3.86 ms | 3.01 / 5.28 ms |

All 45 fresh processes passed. Each group alternated running the three versions forward and in reverse order. The new build recovered faster than each control in **15/15** groups. The median paired saving was 597 ms against the release and 501 ms against the initial build. Sorted differences 4 through 12 spanned 525–830 and 493–522 ms respectively. With 15 samples the nearest-rank p95 is the maximum. All targets were piece 45 except one cache hit on the release that pushed the search for a missing piece to 42. The first jump can hit the cache and beat a network transfer. The recovery probe explicitly waits for a cache miss. The host one-minute load averages at start and finish were 21.5 and 20.1.

<details>
<summary>All 15 groups, recovery in ms and total bytes across the outage</summary>

| Group | 0.5.7 ms | 0009 ms | 0012 ms | 0.5.7 bytes | 0009 bytes | 0012 bytes |
|---:|---:|---:|---:|---:|---:|---:|
| 1 | 937 | 631 | 138 | 1,753,600 | 1,343,488 | 309,760 |
| 2 | 972 | 665 | 140 | 2,055,680 | 1,379,328 | 313,344 |
| 3 | 727 | 641 | 141 | 1,543,680 | 1,363,456 | 315,392 |
| 4 | 899 | 758 | 145 | 1,905,152 | 1,374,208 | 312,832 |
| 5 | 733 | 638 | 136 | 1,551,360 | 1,349,632 | 305,152 |
| 6 | 664 | 640 | 139 | 1,411,584 | 1,362,944 | 311,296 |
| 7 | 730 | 641 | 140 | 1,511,424 | 1,363,968 | 314,368 |
| 8 | 821 | 640 | 140 | 1,741,824 | 1,362,944 | 313,856 |
| 9 | 648 | 667 | 166 | 1,379,840 | 1,382,912 | 323,249 |
| 10 | 973 | 640 | 143 | 2,044,928 | 1,363,456 | 319,140 |
| 11 | 1,224 | 674 | 148 | 2,134,528 | 1,408,512 | 329,905 |
| 12 | 661 | 652 | 162 | 1,290,233 | 1,381,888 | 323,262 |
| 13 | 554 | 198 | 141 | 1,182,208 | 434,688 | 316,416 |
| 14 | 1,058 | 700 | 178 | 2,228,224 | 1,439,744 | 307,902 |
| 15 | 744 | 641 | 164 | 1,576,960 | 1,364,992 | 338,622 |

</details>

### Decoding after a stall

`scripts/benchmark-frames.sh --outage` runs `StreamingFrames.DISABLED_DecodeDuringOutage` with FFmpeg on fresh synthetic H.264 media. For every run it checks the first frame hash against an independent sequential decode. It generates front- and tail-indexed MP4 and MKV, each 65 seconds at 24 fps. Each container runs three times per scenario. The two executables alternate order. The client starts from an empty directory with 512 KiB pieces and a 1 MiB/s downlink.

- `clear` opens at zero and again at 50.125 s without impairment.
- `select` closes the downlink immediately after file selection.
- `seek` decodes the first frame, then requests 50.125 s. FFprobe finds the preceding keyframe's byte position in each local file. The proxy closes only when the engine reports the target piece on the second open.

The outage clock starts when the proxy holds an actual packet. Both faults impose a 1,200 ms stop and 600 ms at 32 KiB/s before returning to **1 MiB/s**. Each interrupted frame must arrive after restoration. The end timestamp is the first FFmpeg frame hash, including process startup and decode. A display can add further latency. The byte count extends to process exit.

| Medians of nine trials, 90/90 matching frame hashes | Initial streaming build | Through 0012 |
|---|---:|---:|
| Uninterrupted selection | 525 ms | 518 ms |
| Uninterrupted seek | 1,499 ms | **611 ms** |
| Interrupted selection, total | 2,309 ms | 2,306 ms |
| Selection from full restoration | 500 ms | 493 ms |
| Interrupted seek, total | 2,982 ms | **2,502 ms** |
| Seek from full restoration | 1,127 ms | **542 ms** |
| Seek from full restoration, minimum – maximum | 1,065–2,205 ms | 523–593 ms |
| Bytes received from blocked packet to decoder exit on seek | 1,196,672 | 582,144 |

All nine matched seeks improved both with and without interruption. Recovery after selection was similar. A full uncached 512 KiB piece alone takes 500 ms to transfer at 1 MiB/s. The fixture includes a brief interval at the low rate before restoration. An actual 1.8 s network interruption still contributes that time to the viewer's wait.

<details>
<summary>All nine FFmpeg pairs, initial build → 0012 in milliseconds</summary>

| File | Trial | Clear open | Clear seek | Selection after restore | Seek after restore | Full interrupted seek |
|---|---:|---:|---:|---:|---:|---:|
| fast.mp4 | 1 | 525 → 514 | 1236 → 599 | 502 → 500 | 1127 → 523 | 3030 → 2387 |
| fast.mp4 | 2 | 518 → 518 | 1144 → 599 | 500 → 492 | 1082 → 544 | 2940 → 2404 |
| fast.mp4 | 3 | 512 → 514 | 1282 → 589 | 490 → 489 | 1122 → 593 | 2972 → 2502 |
| film.mkv | 1 | 515 → 518 | 2973 → 803 | 495 → 492 | 1717 → 534 | 4669 → 2643 |
| film.mkv | 2 | 552 → 609 | 1644 → 786 | 493 → 492 | 1672 → 536 | 4659 → 2598 |
| film.mkv | 3 | 515 → 511 | 2885 → 778 | 493 → 493 | 2205 → 537 | 5166 → 2575 |
| tail.mp4 | 1 | 658 → 659 | 999 → 591 | 640 → 642 | 1113 → 551 | 2961 → 2444 |
| tail.mp4 | 2 | 660 → 664 | 1499 → 611 | 641 → 640 | 1065 → 574 | 2978 → 2447 |
| tail.mp4 | 3 | 1188 → 789 | 1776 → 1055 | 646 → 647 | 1132 → 542 | 2982 → 2514 |

</details>


### Decoding a full six seconds, prefetch and disk seeks

The standard FFmpeg benchmark checks 144 successive frames per trial and five individual frame positions on disk. Two workers replayed identical files, alternating order across the three trials of each case. The tap starts at file selection, after any preparation shown separately. Cold timing starts at torrent addition. Each process creates its own engine before starting the timer.

| Median per file, three trials | Cold 0.5.7 | Cold 0012 | Prepared tap 0.5.7 | Prepared tap 0012 | Separate preparation 0012 | Tap during partial prefetch 0012 |
|---|---:|---:|---:|---:|---:|---:|
| Front-index MP4 | 5,545 ms | 523 ms | 42 ms | 36 ms | 2,163 ms | 1,587 ms |
| MKV | 5,547 ms | 512 ms | 51 ms | 65 ms | 2,189 ms | 1,621 ms |
| Tail-index MP4 | 3,880 ms | 663 ms | 66 ms | 47 ms | 2,173 ms | 1,581 ms |

The candidate matched **3,888/3,888** sequential frames including nine handoffs during partial prefetch with 2 MiB pieces, plus **45/45** individual positions. The release matched 2,592/2,592 sequential frames across cold and prepared starts, and 44/45 individual positions. One tail-indexed MP4 disk open landed on frame 48 instead of frame zero. The 36 nonzero disk seeks took 54 / 119 ms at p50 / p95 on the release and 51 / 68 ms on the candidate. A partial prefetch can still leave seconds of transfer time.

A separate serial replay on the final slim executable matched the full 3,888 sequential and 45 individual frames again. Medians for cold opens in table order were 517, 524 and 689 ms. Prepared taps took 93, 96 and 113 ms. The 36 disk seeks had a p50 of 65.5 ms and a p95 of 217 ms under heavier host load. These are local results with a software decoder. A hardware player and display have different costs.

### Controls for link speed and correctness

The old proxy slept after every packet of at most 512 bytes, so host scheduling delays accumulated. Changing **only the proxy** with the candidate SDK moved the median of five 4 MiB transfers from 1,397 to 2,035 KiB/s against a 2,048 KiB/s cap. That change concerns calibration. All comparisons above ran both builds with the replacement.

The [common loopback proxy](../../tests/integration/loopback_socks5.hpp) charges each packet before sending, relative to a per-connection steady-clock deadline. It compensates for at most 8 KiB of short scheduling delay. A gate transition, rate change or idle interval of 50 ms discards credit. The three direct TCP controls in [test_loopback_socks5.cpp](../../tests/integration/test_loopback_socks5.cpp) all failed on the old proxy and passed five repeats each after replacement.

- `LoopbackSocks5.AStoppedTransferAccumulatesNoCredit` holds a packet, grants exactly 1 KiB, blocks another and verifies both contents and elapsed time after resuming.
- `LoopbackSocks5.TheNewCapAppliesToAnOutstandingPacket` changes the cap from 1 byte/s to 8 KiB/s while a packet is waiting.
- `LoopbackSocks5.ALongIdleGapCannotBankAPortOverride` checks the per-seeder override after a 250 ms idle gap.

With the same calibrated cap, `PassengerLeads.DISABLED_SequentialThroughput` transferred 16 consecutive 256 KiB pieces at 2,014 → 2,035 KiB/s for the initial build and the candidate. Adding 150 ms in the request direction yielded 1,592 → 1,589 KiB/s. Each series used nine concurrent pairs, alternating launch order. Median paired throughput ratios were 1.001 and 0.998. The data support stable sequential throughput at these rates.

Five paired processes compared the release and candidate on startup. The release failed the test group in all five pairs, the candidate passed all five. Medians include the failed assertions.

| Named test | Downlink cap | 0.5.7 | Through 0012 |
|---|---:|---:|---:|
| `PassengerLeads.KnownPeerStartsBeforeTheNextSecond` | 2 MiB/s | 4,536 ms | 141 ms |
| `PassengerLeads.FirstRangeGetsItsPieceBeforeTheLookahead` | 512 KiB/s | 5,627 ms | 513 ms |
| `Mp4Index.DecoderCanReadTheTailAfterTheFirstPiece` | 1 MiB/s | 6,597 ms | 515 ms |

`MultiFileTorrent.WhenThePlayerLeavesWhatItAskedForIsCancelled` previously sampled after a quiet second. That timing passed 5/5 on the old proxy and 1/5 after calibration. A seeder trace showed that the player could leave after previous requests had already been cancelled, before any new request for its file. The test now withholds a real reader-only block at the seeder after deadlines become active, checks that the block is pending before leaving and requires a matching cancel for the same piece, offset and length. Removing the leave in a negative control failed on piece 33, offset 0, length 16,384. With the leave restored, 15/15 processes passed.

`PassengerLeads.ASeekAfterAnOutageFitsInTwoPiecesOfTraffic` gives the proxy a fixed budget of 512 KiB, including protocol overhead and stale work. One release trial had already cached piece 45 and failed the precondition. Both outage tests now verify each hit and continue to the first genuinely missing Range, keeping it pending for 1,200 ms. With this check in place the release and the initial streaming build each failed to serve the full 256 KiB body within budget in 3/3 trials. The candidate served it correctly in 5/5, and the independent recovery test passed in each of those same processes.

The serial slim Debug suite exercising all proxy users passed 77/77 before calibration. The first calibrated run passed 79/80, failing only the cancellation test described above. With the synchronized seeder it passed **80/80**. A final serial build after sharing the verified cache-miss precondition passed **18/18** cases covering the proxy, cancellation, passenger, MP4 index and stuck-block paths.

### Additional FFmpeg fault control against 0.5.7

We ran the same checkout command against 0.5.7 and the full candidate. The first attempt stopped on a release MKV seek that delivered its frame while the proxy was blocked. The runner now finishes all cases, reports failed trials separately and returns failure at the end. On the full rerun it correctly returned **exit 1 for ten rejected release trials**. Its stderr preserves the test output. The 27 candidate trials all passed with **45/45 correct positions**.

- In nine release trials the tail-indexed MP4 opened on frame 48 instead of frame zero. The timestamps and independent reference hashes both identify frame 48.
- Two release seek frames appeared before the link was restored, at 96 ms on front-index MP4 and 51 ms on tail-index MP4. These cannot measure recovery from that interruption. The second trial also had a wrong initial frame.
- The release passed 17/27 trials. A complete trial must have the expected hashes at every position and the requested fault must have actually delayed decoding past restoration. We excluded the whole pair from the timing table if either side failed.

| Medians on complete pairs only | Pairs | 0.5.7 | Through 0012 |
|---|---:|---:|---:|
| Uninterrupted selection | 6 | 5,640.5 ms | 530 ms |
| Uninterrupted seek | 6 | 2,315.5 ms | 803.5 ms |
| Interrupted selection, total | 6 | 5,788 ms | 2,332 ms |
| Selection from full restoration | 6 | 2,964 ms | 514.5 ms |
| Interrupted seek, total | 5 | 4,128 ms | 2,624 ms |
| Seek from full restoration | 5 | 1,678 ms | 537 ms |

The timing subset contains only front-index MP4 and MKV. Host load also changed substantially over the run. The nine-pair comparison against the initial streaming build above has full coverage of all three containers and is the more informative measure of the latest changes.

## Development history

The series below used the former per-packet sleep. They document the controls and the failures that led to the changes. Use the calibrated numbers above for current performance. The checkout contains one traffic shaper.

<details>
<summary>Earlier comparisons, allocation measurements and patch validation</summary>

## What the regression was

The [earlier five pairs](streaming-2026-12-26.md) put the release at 761 ms and the first streaming candidate at 847 ms after the downstream rate was restored. With a different host load even the direction changed. Seven more alternating pairs gave 1,156 and 975 ms. The actionable finding was how much old data a player had to receive before it could finish a new Range.

In an instrumented run, libtorrent had 68 outstanding 16 KiB block requests when the stream stalled. On recovery it received blocks of pieces 13 through 17 before the first block of the requested piece 45. A cancel cannot remove bytes already queued at the remote socket. Shortening that queue alone still let the regular picker finish the old partial first. Its traffic in five development runs was 523,264–530,432 bytes for 262,144 requested.

[Patch 0010](../../patches/libtorrent/0010-bound-streaming-request-backlog.patch) bounds speculative work on BitTorrent connections with live deadlines. After two samples it uses the larger of measured throughput and recent block spacing converted into a count of blocks. The time budget is twice the time from connection to unchoke, clamped to 50–3,000 ms. This includes handshake time. It is a proxy for link delay, so an unchoke long after connecting can still allow a larger queue. Existing upper and lower bounds remain. A peer can put its earliest available deadline ahead of old partials only when that piece is unlocked and still has unrequested work. The allowed-fast mask and parole restrictions still apply. The normal selection policy resumes when the condition clears.

## A byte ceiling independent of client wakeup time

`PassengerLeads.ASeekAfterAnOutageFitsInTwoPiecesOfTraffic` starts with pieces 0 and 12 on disk, waits until the proxy holds an actual packet, and verifies that the HTTP request for piece 45 is pending during a 1,200 ms outage. It then admits **at most 512 KiB** downstream, including protocol overhead and stale requests. The whole 256 KiB body must arrive intact within that allowance. The proxy opens fully afterwards, even when the assertion fails.

- Before 0010 the request failed to finish inside the allowance in **3 of 3** runs.
- With 0010 it finished in **7 of 7** runs.

An earlier attempt to assert against the torrent counter after the HTTP read was unreliable. On a loaded host the server logged data available after 2,002 ms including the injected 1,800 ms delay. By the time the client returned and read the counter, it included 1,320,417 bytes of traffic. The hard proxy gate avoids charging an arbitrary amount of later prefetch to the seek.

## Isolating the scheduling change

Each row below represents one group of three fresh processes. Odd rows ran release → previous → bounded, even rows ran in reverse. All 45 runs of `PassengerLeads.CachedSeeksDuringOutageAndPendingRangeRecovers` passed. The release was 0.5.7 at `41bb711`, the previous candidate included patches through 0009, and the bounded candidate added only 0010. Both candidates here used the initial deadline-order implementation of 0006. The separate allocation experiment below measures the final revision of 0006.

The same test fixture was compiled for each implementation. One seeder, local metadata, 48 pieces of 256 KiB, a loopback-only SOCKS5 proxy, 8 MiB startup focus, and a 5 s wait-focus threshold. The proxy caps the downlink at 1 MiB/s for pieces 0 and 12. It then blocks a packet, verifies 30 alternating cached responses, waits for a missing Range to remain open for 1,200 ms, and grants 32 KiB/s for 600 ms. **Recovery starts when the cap is raised to 2 MiB/s** and ends on receipt of the entire body. Add the previous 1,800 ms to include the deliberate impairment. Bytes are the change in `total_download` from the observed outage to the post-read sample, including the slow interval, protocol and any concurrent prefetch. Each payload is checked against the source.

The target starts at piece 45 and moves back if already cached. It was 45 in every candidate run. On the release it was 45 ten times, 44 four times and 43 once. The second read of piece 12 was already cached on some release runs, so the two candidate columns make the cleanest comparison for that jump.

| Median across 15 runs | 0.5.7 | Previous candidate | With 0010 |
|---|---:|---:|---:|
| Recovery | 1,143 ms | 985 ms | **194 ms** |
| Recovery range | 316–2,443 ms | 424–2,765 ms | 175–387 ms |
| Received bytes | 1,539,770 | 1,362,432 | **296,960** |
| Jump from piece 0 to 12 | 1,415 ms | 1,049 ms | **378 ms** |
| Cached 256 KiB reads, p50 / p95 per group | 2.26 / 3.29 ms | 2.28 / 3.81 ms | 2.74 / 4.42 ms |

The median recovery time fell **80.3%** and the traffic fell **78.2%** versus the previous candidate. Recovery was faster in 15 of 15 groups against the previous candidate, and 14 of 15 against the release. The median of the 15 paired savings was 739 ms against the previous candidate. Sorted savings 4 through 12 spanned 676–969 ms. Cached reads were somewhat slower in this sample. The host was also compiling other software.

| Group | Release ms | Previous ms | Bounded ms | Release bytes | Previous bytes | Bounded bytes |
|---:|---:|---:|---:|---:|---:|---:|
| 1 | 1,533 | 855 | 179 | 2,297,344 | 1,361,920 | 297,472 |
| 2 | 1,241 | 842 | 194 | 1,740,288 | 1,362,432 | 296,960 |
| 3 | 704 | 858 | 204 | 1,115,228 | 1,362,432 | 297,472 |
| 4 | 1,339 | 1,882 | 181 | 1,592,049 | 1,363,968 | 296,960 |
| 5 | 964 | 1,003 | 296 | 1,539,770 | 1,508,810 | 293,888 |
| 6 | 1,306 | 961 | 222 | 2,079,744 | 1,360,896 | 300,032 |
| 7 | 1,053 | 985 | 221 | 1,671,168 | 1,364,992 | 294,912 |
| 8 | 643 | 861 | 175 | 890,880 | 1,378,816 | 296,960 |
| 9 | 702 | 869 | 185 | 1,117,184 | 1,362,432 | 297,472 |
| 10 | 1,110 | 1,023 | 192 | 1,719,808 | 1,362,432 | 296,960 |
| 11 | 1,143 | 1,341 | 312 | 1,244,647 | 1,410,560 | 296,448 |
| 12 | 2,443 | 1,157 | 188 | 1,303,040 | 1,361,408 | 296,960 |
| 13 | 2,293 | 989 | 184 | 1,397,760 | 1,559,552 | 296,960 |
| 14 | 316 | 2,765 | 387 | 492,544 | 1,551,360 | 299,008 |
| 15 | 1,418 | 424 | 236 | 2,051,072 | 469,504 | 299,520 |

## Repeat with the smaller allocations

A second 15-group run used the optimized 0006 and patch 0010 while the Mac was compiling several other projects. The host load average reached 65. All 45 runs passed and requested piece 45. The 512 KiB gate also passed five more times on the full CMake build.

| Median across 15 runs | 0.5.7 | Previous candidate | Optimized picker + 0010 |
|---|---:|---:|---:|
| Recovery | 1,969 ms | 1,583 ms | **292 ms** |
| Recovery range | 826–4,038 ms | 970–3,348 ms | 203–738 ms |
| Received bytes | 1,324,032 | 1,311,948 | **297,472** |
| Jump from piece 0 to 12 | 2,368 ms | 1,645 ms | **563 ms** |
| Cached 256 KiB reads, p50 / p95 per group | 5.90 / 12.99 ms | 4.71 / 16.85 ms | 3.60 / 8.54 ms |

Recovery improved in all 15 groups against both controls. The median paired saving against the previous candidate was 1,336 ms. Sorted savings 4 through 12 spanned 898–2,038 ms. The two runs had very different absolute rates, and the cached-read comparison changed direction. They support a reduction in stale network traffic and give no evidence of a consistent improvement to disk reads.

| Group | Release ms | Previous ms | Optimized ms | Release bytes | Previous bytes | Optimized bytes |
|---:|---:|---:|---:|---:|---:|---:|
| 1 | 826 | 1,262 | 264 | 1,230,848 | 1,300,480 | 297,472 |
| 2 | 1,297 | 1,886 | 292 | 1,215,730 | 1,508,864 | 295,936 |
| 3 | 1,169 | 1,583 | 247 | 1,080,832 | 1,459,200 | 296,960 |
| 4 | 1,883 | 1,060 | 246 | 1,516,032 | 773,632 | 297,472 |
| 5 | 3,913 | 1,247 | 347 | 1,787,392 | 495,104 | 296,448 |
| 6 | 1,154 | 1,787 | 435 | 1,324,032 | 1,405,440 | 325,120 |
| 7 | 1,969 | 1,251 | 208 | 995,840 | 1,349,073 | 301,056 |
| 8 | 1,491 | 1,131 | 233 | 1,590,784 | 1,409,536 | 295,424 |
| 9 | 3,067 | 1,351 | 646 | 1,928,192 | 705,024 | 299,520 |
| 10 | 4,038 | 3,348 | 559 | 1,034,752 | 1,312,256 | 295,424 |
| 11 | 3,341 | 2,441 | 738 | 1,393,664 | 920,064 | 309,760 |
| 12 | 2,318 | 2,448 | 410 | 1,077,248 | 1,311,948 | 294,912 |
| 13 | 3,485 | 970 | 203 | 1,495,040 | 1,311,421 | 297,984 |
| 14 | 2,046 | 3,222 | 653 | 1,379,328 | 1,115,648 | 300,544 |
| 15 | 1,129 | 2,773 | 204 | 648,294 | 1,379,328 | 296,960 |

## Full candidate through 0012

The final slim binary and release ran 15 alternating pairs of the outage test. All 30 runs passed. The host's one-minute load average rose from 37 at the start to 82 at the end. Recovery improved in **15/15 pairs**. The median paired saving was 1,406 ms and sorted savings 4 through 12 spanned 1,043–1,897 ms. The candidate always needed piece 45. The release needed 45 twelve times and 44 three times.

| Median across 15 runs | 0.5.7 | Full candidate |
|---|---:|---:|
| Recovery from restoring 2 MiB/s | 1,739 ms | **489 ms** (71.9% lower) |
| Recovery range | 886–3,274 ms | 189–797 ms |
| Received bytes | 1,231,360 | **297,472** (75.8% lower) |
| Jump from piece 0 to 12, including cache hits | 2,556 ms | 723 ms |
| Cached 256 KiB reads, p50 / p95 per group | 7.90 / 20.60 ms | 4.99 / 17.84 ms |

| Pair | Release ms | Full candidate ms | Release bytes | Full candidate bytes |
|---:|---:|---:|---:|---:|
| 1 | 1,711 | 305 | 988,672 | 297,984 |
| 2 | 1,534 | 309 | 1,309,696 | 299,520 |
| 3 | 1,739 | 470 | 1,114,112 | 295,936 |
| 4 | 1,606 | 408 | 1,202,688 | 299,008 |
| 5 | 1,906 | 429 | 1,370,112 | 297,472 |
| 6 | 2,391 | 392 | 1,203,712 | 295,936 |
| 7 | 2,437 | 189 | 1,357,824 | 297,472 |
| 8 | 2,523 | 626 | 1,508,864 | 297,984 |
| 9 | 886 | 564 | 488,448 | 293,376 |
| 10 | 1,532 | 489 | 1,279,488 | 325,120 |
| 11 | 1,333 | 516 | 967,680 | 295,936 |
| 12 | 3,274 | 643 | 1,805,312 | 294,912 |
| 13 | 1,172 | 539 | 1,461,760 | 296,448 |
| 14 | 2,409 | 549 | 1,231,360 | 298,496 |
| 15 | 2,568 | 797 | 905,728 | 296,960 |

## Heap traffic per regular streaming refill

[Patch 0006](../../patches/libtorrent/0006-refill-in-deadline-order.patch) uses a stack array of 32 piece indices. Its span is read synchronously by the internal piece picker. For non-contiguous streaming requests the initial block-vector capacity now follows demand up to the original hint of 100. A final successful pick no longer allocates a list entry to remember an index it will never revisit.

A test-only executable counted scalar C++ `operator new` calls with a thread-local marker in `request_a_block`. The first region started just before construction of the result vector, after verifying that a refill was needed. The second covered only `pick_pieces`. The marker was off elsewhere. Each version read three 4 MiB streams with the same fixture as the throughput check. Counts are normalized by observed deadline-mode refills because block arrival timing changed the number of refills. The instrumentation was excluded from normal builds.

| Implementation | Refills | Allocations before pick | Bytes before pick | Allocations inside pick | Bytes inside pick |
|---|---:|---:|---:|---:|---:|
| Original vector | 738 | 2.00 | 900.00 | 1.19 | 5.69 |
| Stack array and span | 700 | 1.00 | 800.00 | 1.10 | 4.88 |
| Also size the result to demand and return before bookkeeping | 724 | 1.00 | **8.34** | 0.22 | 0.89 |

These figures cover requested heap bytes in two code regions. They exclude the 128-byte stack array and cannot be used to estimate total process memory or playback latency.

## Startup and sequential throughput

The first startup series alternated fresh processes. The second started each pair together under heavier load. Each had seven pairs. The clock starts at torrent addition. Each process reads a fresh 256 KiB head at a 2 MiB/s cap, a fresh piece at 5 MiB at a 512 KiB/s cap, and a head → tail → head sequence at a 1 MiB/s cap in three separate tests. The last test uses a synthetic MP4 range pattern. FFmpeg checks with real container indexes follow below.

| Seven-pair medians | Previous | With 0010 | Previous, busy host | Optimized 0006 + 0010, busy host |
|---|---:|---:|---:|---:|
| First piece | 174 ms | 170 ms | 381 ms | 393 ms |
| First distant piece | 635 ms | 636 ms | 957 ms | 936 ms |
| Head → tail → head | 669 ms | 673 ms | 1,616 ms | 1,330 ms |
| MP4 range tests below the 786,432-byte limit | 6/7 | 7/7 | 4/7 | 7/7 |

The four failures in the previous version received 791,447, 794,002, 866,180 and 795,031 bytes. They remain in the timing medians. Startup on the first piece was close in both directions.

`PassengerLeads.DISABLED_SequentialThroughput` checks all 16 consecutive 256 KiB responses against the source. It divides 4 MiB by elapsed time from torrent addition. The proxy caps downstream traffic at 2 MiB/s. With `BENCH_DELAY=1` the proxy queues client-to-seeder packets for 150 ms after SOCKS negotiation, including the peer handshake. Packets can overlap. This models feedback delay in one direction, with no simulated packet loss.

Pacing sleeps after each packet of at most 512 bytes. Under changing load the OS can stretch those sleeps considerably. In seven sequential pairs medians moved from 969 to 588 KiB/s without extra delay and from 1,024 to 1,149 KiB/s with delay. Unmodified and modified rates without delay spanned 392–1,309 and 383–1,401 KiB/s respectively. To control for scheduling, the repeat started two independent processes together, alternating launch order each pair. The ratio is the median of the individual paired ratios.

| Nine simultaneous pairs per condition | Previous KiB/s | Candidate KiB/s | Candidate ÷ previous |
|---|---:|---:|---:|
| 0010 | 1,258 | 1,248 | 0.9996 |
| 0010, 150 ms delay | 1,236 | 1,250 | 0.9976 |
| Optimized 0006 + 0010, busy host | 736 | 741 | 1.0016 |
| Optimized 0006 + 0010, busy host, 150 ms delay | 714 | 712 | 0.9939 |

The throughput trade-off at higher rates needs more samples. An exploratory test removed pacing and read 42 pieces, or 10.5 MiB. Seven paired rate ratios had a median of 0.951 without delay (range 0.829–1.547) and 0.950 with delay (0.892–1.109). A further 15 pairs yielded 1.032 without delay (0.693–1.388) and 0.987 with delay (0.829–1.050). These samples do not establish a consistent throughput gain. The strong result is how quickly a new Range gets served when old work is already in flight.

## Keeping a known seeder during prefetch

With `close_redundant_connections=false`, the SDK can preserve the connection while the app moves between files. Two different orderings exposed two different stalls.

### A peer was already connecting

With every file temporarily filtered, libtorrent treated the torrent as finished. Its initial extension handshake could still send `upload_only` to the seeder. The seeder was free to close the connection. In the failed test the torrent remained unpaused with zero peers, zero payload bytes and 279 protocol bytes. A separate probe on an MP4 showed 278 protocol bytes and zero payload even after 15 seconds. [Patch 0011](../../patches/libtorrent/0011-keep-seeders-during-file-selection.patch) checks the existing connection setting on that first handshake, as the later extension message already does. The behavior for sessions that close redundant connections stays unchanged.

`PassengerLeads.KeepsTheSeederWhileWaitingForPrefetch` holds the first packet, filters all files, waits for the finished state, completes the handshake and asks for the ends of the file. At least 256 KiB of payload must arrive within four seconds.

- Without the handshake fix, **3 of 3** runs failed with zero payload.
- With it, **8 of 8** runs passed.

We also logged a small preparation probe using the FFmpeg fixture and a 15-second timeout. It recorded the first sample with more than 16,500 incoming bytes, including protocol overhead, after adding the torrent. The polling interval was 20 ms. An imposed gap between `set_wanted_files(-1, -1)` and `fetch_ends_ahead` counts towards each time.

| Build | Gap | Successful probes | Median of successes | Range of successes |
|---|---:|---:|---:|---:|
| Previous candidate | 0 ms | 14/15 | 90.5 ms | 53–1,122 ms |
| Through 0010 | 0 ms | 14/15 | 124.5 ms | 49–1,111 ms |
| With 0011 | 0 ms | 15/15 | 79 ms | 51–1,102 ms |
| With 0012 | 0 ms | 20/20 | 73 ms | 31–195 ms |
| Previous candidate | 180 ms | 1/4 | 1,075 ms | 1,075 ms |
| Through 0010 | 180 ms | 0/4 | — | — |
| With 0011 | 180 ms | 10/10 | 223 ms | 202–1,057 ms |
| With 0012 | 180 ms | 10/10 | 266 ms | 241–390 ms |

### Local checks ended before any file was wanted

If all files were filtered when local verification finished, the original connection boost could be skipped entirely. When the first priority became positive, the application then waited for the next regular session tick. [Patch 0012](../../patches/libtorrent/0012-connect-on-first-file-demand.patch) lets libtorrent spend its remaining boost when download resumes, only with no peer connections and if a new connection is wanted.

`PassengerLeads.ConnectsWhenTheFirstFilteredFileIsEnabled` sets the session tick to ten seconds to place it outside the test window. The proxy observes the first response packet. With two eligible loopback addresses, a zero budget must open zero connections and a budget of one must open exactly one. A second file transition must leave the count unchanged while the first handshake is still in flight. Two control runs failed to connect at all before the two-second cutoff. All five patched runs passed within 7–12 ms.

For the ordinary timing comparison we used one known peer with the normal tick and boost. The first file was initially disabled. Nine alternating pairs ran the same readout from changing its priority until the proxy held the first response packet. Each poll slept 5 ms. **This clock stops before payload download or decoding.**

| Start of peer response | Individual times in ms | Median |
|---|---|---:|
| Before 0012 | 1,026 · 991 · 1,016 · 992 · 1,040 · 949 · 998 · 1,034 · 1,007 | 1,007 ms |
| With 0012 | 12 · 32 · 5 · 5 · 31 · 6 · 11 · 6 · 7 | **7 ms** |

## FFmpeg and prefetch failures

The [earlier measurements](streaming-2026-12-26.md) used the same three synthetic 65-second H.264 files. Each fresh process launched FFmpeg via `StreamingFrames.DISABLED_Decode`. The timing ends when FFmpeg emits the first decoded frame hash. It excludes screen presentation and Android service startup. Each 144-frame sequence and each seek was compared to local decoding of the source. Seek targets were decoded independently from the start of the file for the reference.

In the first loaded comparison with 0010, all nine cold starts matched the expected frames. There were **three 15-second timeouts before playback** during selection and prefetch. One occurred on a prepared front-index MP4 and two occurred during handoff, one each on that MP4 and the MKV. All 3,456 frames returned from the remaining 24 runs were correct. A serial `scripts/benchmark-frames.sh` run on the same build stopped at the third prepared front-index MP4, also after 15 seconds. In the parallel comparison, two of three cached initial opens of the release's tail-indexed MP4 yielded frame 48 instead of frame 0. The candidate matched all 45 opens and seeks.

The serial harness completed after 0011, with **3,888/3,888 sequential frames and 45/45 seek or opening frames** matching. No timeouts were extended. The host was still busy. Median cold starts were 1,355, 968 and 1,715 ms for front-index MP4, MKV and tail-index MP4. Prepared tap-to-hash medians were 68, 91 and 106 ms after 4,724, 5,310 and 5,323 ms of preparation. The 36 nonzero seeks from disk took 107 ms at p50 and 304 ms at p95.

The final comparison replayed the same files on both versions, with two processes at most. Each pair alternated order on successive iterations. The one-minute load average went from 44 to 63 over the run. The release and final builds both matched all sequential frames for cold and prepared starts. The candidate also passed all nine mid-prefetch handoffs with 2 MiB pieces for a total of 3,888/3,888 sequential frames. The release missed frame zero on all three tail-indexed MP4 opens from disk, landing on frame 48. The candidate matched 45/45 positions. For the 36 nonzero disk seeks the candidate was slower at both p50 and p95 in this run, 123 / 255 ms versus 101.5 / 190 ms.

| File | Cold, 0.5.7 | Cold, final | Cold reduction | Prepared tap, 0.5.7 | Prepared tap, final | Separate final preparation | Tap during partial prefetch, final |
|---|---:|---:|---:|---:|---:|---:|---:|
| Front-index MP4 | 6,170 ms | 1,092 ms | 82.3% | 54 ms | 101 ms | 5,063 ms | 3,547 ms |
| MKV | 5,696 ms | 1,207 ms | 78.8% | 120 ms | 78 ms | 4,122 ms | 3,756 ms |
| Tail-index MP4 | 8,720 ms | 1,671 ms | 80.8% | 184 ms | 71 ms | 6,192 ms | 3,584 ms |

These are medians of three trials per file and mode. Variation in host load and file layout matters. In particular, completing the prefetch before selection moved work ahead of the tap. An incomplete prefetch could still leave seconds of transfer time.

</details>

## Reproduction

Use an independent checkout and build directory per version. Install FFmpeg with FFprobe, lavfi, libx264 and framehash support to run the optional decoder checks. Release controls use commit `41bb711`, the original pinned libtorrent and patches 0001–0005. Copy the candidate's `tests/integration/test_passenger_leads.cpp` and `tests/integration/loopback_socks5.hpp` to the release checkout before compiling its integration tests. Keep each version's production sources and patches. For earlier development controls, the initial 0006 used a vector and a fixed reserve of 100. Comparisons before and after each change used the same fixture.

```bash
./setup.sh slim
bin="$PWD/build/slim/tests/seekserve-integration-tests"
"$bin" --gtest_filter='LoopbackSocks5.*:StuckBlocks*:PassengerLeads.*:Mp4Index.*'

case_name='PassengerLeads.CachedSeeksDuringOutageAndPendingRangeRecovers'
"$bin" --gtest_filter="$case_name" --gtest_repeat=5
"$bin" --gtest_filter='PassengerLeads.ASeekAfterAnOutageFitsInTwoPiecesOfTraffic:PassengerLeads.KeepsTheSeederWhileWaitingForPrefetch:PassengerLeads.ConnectsWhenTheFirstFilteredFileIsEnabled'

throughput='PassengerLeads.DISABLED_SequentialThroughput'
"$bin" --gtest_also_run_disabled_tests --gtest_filter="$throughput"
BENCH_DELAY=1 "$bin" --gtest_also_run_disabled_tests --gtest_filter="$throughput"
scripts/benchmark-frames.sh "$bin"
scripts/benchmark-frames.sh --outage "$bin"
```

For the complete local replay, use a temporary directory on the same volume as the build. The standard script uses the local-only test filters. The delayed-write executable is a separate opt-in target for 64-bit Unix builds with the mapped disk backend. Its build generates one instrumented source in the build tree. It fails if the pinned libtorrent write site is absent or ambiguous.

```bash
export TMPDIR="$PWD/build/recovery-tmp"
mkdir -p "$TMPDIR"
build="$PWD/build/slim"
cmake --build "$build" --target seekserve-unit-tests seekserve-capi-tests \
    seekserve-integration-tests seekserve-demo seekserve-pending-write-tests -j2
bash scripts/test-offline.sh "$build"
python3 tests/test_demo_local.py "$build/seekserve-demo/seekserve-demo" -v
"$build/tests/seekserve-pending-write-tests" --gtest_filter='DelayedWrite.*' --gtest_repeat=3
"$build/tests/seekserve-unit-tests" \
    --gtest_filter='LibtorrentPiecePicker.*:LibtorrentRemoval.*' --gtest_repeat=5
"$build/tests/seekserve-integration-tests" \
    --gtest_filter='MultiFileTorrent.ThePlayersFileComesFirst:StuckBlocks.TheEngineAsksAnotherPeerForThem'
```

For the release comparison set `old` to the absolute path of the release test executable. Run fresh processes, alternating order. Keep failed assertions in the output.

```bash
for i in {1..15}; do
  if (( i % 2 )); then order=("$old" "$bin"); else order=("$bin" "$old"); fi
  for exe in "${order[@]}"; do
    printf '\nGroup %s %s\n' "$i" "$exe"
    "$exe" --gtest_filter="$case_name"
  done
done

scripts/benchmark-frames.sh --outage "$old" "$bin" > comparison.log 2> comparison-errors.log
```

The output records one `FAULT` row per frame in outage mode. `first_ms` includes the fault when present. `recovery_ms` starts at full restoration. Values of -1 indicate a phase that did not occur. In outage mode each invalid trial prints the failing test log to stderr, the remaining trials still run and the script exits with a failure if any trial failed. The regular decode mode stops at the first incorrect hash or timeout. Keep these filters in place. The proxy accepts loopback destinations only. The optional throughput test and the synthetic FFmpeg test need explicit opt-in. Other integration suites in the repository may enable external discovery.

For picker validation the slim archive was linked with libtorrent's `test/test_piece_picker.cpp`, `test/test.cpp` and a minimal runner invoking every registered picker test. All 148 passed. The patched `bt_peer_connection.cpp`, `peer_connection.cpp`, `piece_picker.cpp`, `request_blocks.cpp` and `torrent.cpp` also passed a separate syntax check with `TORRENT_DISABLE_STREAMING` and the original CMake compile flags. This last check covers compilation only.

For the full set of serial proxy consumers use the following loopback-only filter.

```bash
"$bin" --gtest_filter='LoopbackSocks5.*:HybridTorrent.*:PrivateMagnet.*:MultiFileTorrent.*:PassengerLeads.*:Mp4Index.*:StuckBlocks*:Reannounce.*:UploadTap*'
```
