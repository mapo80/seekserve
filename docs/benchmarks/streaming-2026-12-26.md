# Streaming experiments · 2026-12-26

[Method and reproduction commands](../../README.md#streaming-performance)

The reference is SeekServe 0.5.7 at `41bb711`, libtorrent `59b9c607b` and patches 0001–0005. The candidate builds on that revision. These are development measurements on an Apple M2 Pro, macOS 26.3, CMake 4.2.3, slim Debug, FFmpeg 8.1. All peer traffic used synthetic data on loopback. The phone, the host app, DNS, Tor and external discovery were outside the tests.

## HTTP samples

Five alternating pairs. Each column lists the observations in run order. The clock for the first two requests starts just before starting the HTTP server with a live engine. Byte counts include the peer protocol. Percentiles use nearest ranks within each run. The outage row starts the clock when the limit is raised after 1,200 ms blocked and 600 ms at 32 KiB/s. A fully cached candidate is checked and skipped when choosing the missing range.

| GoogleTest case or metric | 0.5.7 | Candidate |
|---|---|---|
| PassengerLeads.KnownPeerStartsBeforeTheNextSecond, ms | 5196, 3815, 1655, 1979, 2981 | 163, 163, 169, 166, 168 |
| PassengerLeads.FirstRangeGetsItsPieceBeforeTheLookahead, ms | 5760, 5722, 6049, 5809, 5772 | 631, 632, 635, 632, 634 |
| Same request, bytes | 1985878, 1968982, 1985878, 2001750, 1985366 | 263510, 263510, 263510, 263510, 263510 |
| PassengerLeads.ScatteredRangesOnDisk, p50 µs | 637, 653, 627, 654, 685 | 637, 622, 711, 633, 650 |
| Same, p95 µs | 2017, 2024, 1874, 1779, 1857 | 1931, 1916, 2004, 1865, 2202 |
| Same, maximum µs | 2662, 2802, 506493, 2561, 2824 | 2638, 2841, 2891, 2447, 2910 |
| PassengerLeads.CachedSeeksDuringOutageAndPendingRangeRecovers, p50 µs | 2087, 2204, 2032, 2089, 2120 | 2099, 2020, 2130, 2132, 2030 |
| Same, p95 µs | 2173, 2983, 2180, 2236, 2278 | 2742, 2352, 2417, 2237, 2283 |
| Same, maximum µs | 2316, 3817, 2384, 2307, 2291 | 2783, 2619, 2470, 2310, 2696 |
| Same, recovery ms | 674, 761, 1290, 983, 503 | 829, 834, 899, 847, 881 |
| HttpRangeServerWaitTest.FreshRangesAfterFourCancelledReads | FAILED, FAILED, FAILED, FAILED, FAILED | OK, OK, OK, OK, OK |

## Decoder samples

`StreamingFrames.DISABLED_Decode` is explicitly enabled by [benchmark-frames.sh](../../scripts/benchmark-frames.sh). Measurements below used the same generated files across paired executions, with one job per container. For each file the reference and candidate alternated order. A prepared run waits for both ends. Handoff selects the file at 1,600 KiB of total traffic with a 2 MiB piece still missing. Each cell gives three measurements in ms. The two clocks separate acquisition before selection from selection to first decoded hash. All 45 runs below passed comparison of 144 hashes each.

| Container | Mode | Version | Preparation | First frame |
|---|---|---|---|---|
| fast.mp4 | cold | 0.5.7 | 0, 0, 0 | 5885, 5687, 5786 |
| fast.mp4 | cold | Candidate | 0, 0, 0 | 648, 666, 650 |
| fast.mp4 | prepared | 0.5.7 | 3748, 3759, 3749 | 34, 37, 32 |
| fast.mp4 | prepared | Candidate | 2772, 2751, 2766 | 34, 34, 34 |
| fast.mp4 | handoff | Candidate | 2168, 1997, 1997 | 2023, 2063, 2024 |
| film.mkv | cold | 0.5.7 | 0, 0, 0 | 5756, 5749, 5762 |
| film.mkv | cold | Candidate | 0, 0, 0 | 649, 650, 652 |
| film.mkv | prepared | 0.5.7 | 3752, 3771, 3801 | 38, 36, 77 |
| film.mkv | prepared | Candidate | 2748, 2772, 2794 | 159, 37, 38 |
| film.mkv | handoff | Candidate | 2011, 1993, 2012 | 2014, 2037, 2045 |
| tail.mp4 | cold | 0.5.7 | 0, 0, 0 | 7183, 5740, 7756 |
| tail.mp4 | cold | Candidate | 0, 0, 0 | 839, 839, 835 |
| tail.mp4 | prepared | 0.5.7 | 3772, 3755, 3793 | 36, 37, 75 |
| tail.mp4 | prepared | Candidate | 2749, 2749, 2774 | 35, 41, 39 |
| tail.mp4 | handoff | Candidate | 1988, 1986, 1991 | 2028, 2029, 2043 |

## Decoder reopen and exact position

Disk-resident file with the seeder removed. Every row contains five fresh FFmpeg processes with `-multiple_requests 1`. The table reports milliseconds until the first hash. The reference hash for each timestamp was produced by decoding the file from the beginning. All 36 nonzero targets matched on each build. The only mismatches were three initial opens on the old tail-indexed MP4. Their first frame was number 48 at 24 fps. Each new opening produced frame 0. The suite isolates simultaneous processes by PID after a preliminary run shared a temporary path and failed before decoding.

| Build | File | Run | Open | 31.375 s | 8.625 s | 50.125 s | 17.625 s | All five correct |
|---|---|---:|---:|---:|---:|---:|---:|---|
| 0.5.7 | fast.mp4 | 1 | 38 | 52 | 44 | 37 | 53 | Yes |
| 0.5.7 | fast.mp4 | 2 | 40 | 57 | 41 | 38 | 51 | Yes |
| 0.5.7 | fast.mp4 | 3 | 33 | 47 | 40 | 36 | 50 | Yes |
| 0.5.7 | film.mkv | 1 | 46 | 60 | 46 | 39 | 168 | Yes |
| 0.5.7 | film.mkv | 2 | 100 | 49 | 45 | 39 | 52 | Yes |
| 0.5.7 | film.mkv | 3 | 42 | 55 | 57 | 41 | 71 | Yes |
| 0.5.7 | tail.mp4 | 1 | 65 | 52 | 39 | 36 | 164 | No |
| 0.5.7 | tail.mp4 | 2 | 51 | 46 | 40 | 34 | 48 | No |
| 0.5.7 | tail.mp4 | 3 | 60 | 48 | 48 | 38 | 65 | No |
| Candidate | fast.mp4 | 1 | 35 | 50 | 43 | 39 | 57 | Yes |
| Candidate | fast.mp4 | 2 | 32 | 47 | 40 | 34 | 49 | Yes |
| Candidate | fast.mp4 | 3 | 34 | 48 | 39 | 35 | 47 | Yes |
| Candidate | film.mkv | 1 | 38 | 58 | 47 | 41 | 58 | Yes |
| Candidate | film.mkv | 2 | 37 | 49 | 42 | 37 | 50 | Yes |
| Candidate | film.mkv | 3 | 36 | 50 | 43 | 39 | 54 | Yes |
| Candidate | tail.mp4 | 1 | 40 | 52 | 44 | 41 | 56 | Yes |
| Candidate | tail.mp4 | 2 | 35 | 48 | 39 | 35 | 49 | Yes |
| Candidate | tail.mp4 | 3 | 35 | 48 | 41 | 39 | 51 | Yes |

## Regression checks and limits

- `MeasuredSettings.AnAlertDuringDispatchDoesNotWaitForThePollTimeout` reproduced 500, 501 and 500 ms. Five repeats passed the 200 ms threshold after the fix.
- `PassengerLeads.SelectionPrimesTheHeadBeforeTheDecoderOpens` found no deadlines at selection in three runs before priming. Three repeats passed after priming, including the distant first request test.
- `Mp4Index.DecoderCanReadTheTailAfterTheFirstPiece` measured 1,057,591 / 1,053,495 / 1,053,495 bytes before index scheduling and 529,225 / 529,750 / 528,713 / 529,238 / 528,726 after it. Times were 1,355 / 1,317 / 1,423 ms and 730 / 784 / 702 / 1,274 / 729 ms. The comparison isolates the index change within this work.
- `HttpRangeServerWaitTest.AnnouncesTheCloseBeforeTheNextRange` reproduced the incorrect keep-alive response on HEAD, GET and 416 before the fix. All three now announce the socket close.
- `LibtorrentPartFile.AnExportKeepsThePrefixOfTheLastSlotAndTheFollowingPiece` failed before 0008. All three part-file cases passed five times after the fix.
- `MultiFileTorrent.ResumeDataKeepsTheFilePrioritiesNotTheSelection` lost the last piece on 4 of 30 immediate restarts with three parallel processes before 0009. All 45 passed after deferring the final snapshot until the disk callback. The paired performance runs above precede this shutdown fix. A final offline run exercised the full patch series.
- `StuckBlocksOfOnePiece` now waits for an observed outstanding block on the slow peer before connecting the faster peers. Previously a fast peer could finish the entire piece before the test established its premise. Both flag variants passed three paired repeats.
- Wall-clock budgets can fail under contention. One additional run on the external volume measured 475 ms p95 on disk. A separate loaded run measured 1,705 ms for the initial piece. The standalone decoder script also saw a 1,033 ms cold tail-indexed MP4 start and a 6,390 ms partial handoff. These outliers are outside the paired series. Recovery and hot-cache latency did not consistently improve.
- Flutter tests passed for 32 plugin, 4 plugin example and 172 UI cases. `reopen_queue_test.dart` includes the eight-tap serial-open case. The live comparison used a Dart loopback server and 20 ms per open. Nine alternating pairs had medians of 214.502 and 54.078 ms. `player_start_test.dart` covers supersession and the local retry. The example provider tested with a fake client eliminated five idle notifications over five seconds and one duplicate listing. UI analysis still warns about a local path dependency.
- Final native offline suite on macOS, using the filters from `scripts/test-offline.sh` in isolated groups, passed 369 unit, 51 C API and 178 integration cases. `MeasuredDiskIo.TheFilesAreReadAndWrittenAsBeforeLibtorrent21` requires RTTI and was skipped in slim. The network-enabled tests were excluded.
- Two separately configured Android arm64 trees on the same Mac produced the same stripped file after the final incremental builds, 3,362,696 bytes with 30 C functions and 16 KiB alignment. SHA-256 `7bcc0b0187e5cad55925026df755400234ab0dcc71f089d04110c0fe63079a58`. The build script's checksum excluding the build ID is `9bdb5f6f3fd2a36bada1343f4037f89900c70c1adca8a4751b24e614acdfbc62`. The portability probe passed all 11 checks. The NDK host paths for Intel macOS and Linux were simulated.
