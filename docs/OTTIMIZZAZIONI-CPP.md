# Optimizing, testing and shipping the SeekServe C++ SDK

This guide follows the structure of the December 18, 2026 edition of `OTTIMIZZAZIONI-RUST.md`. It covers SeekServe’s C++17 implementation, C interface and mobile builds. The [README](../README.md#streaming-performance) summarizes streaming performance. Use this guide to reproduce the measurements, investigate regressions and decide whether to keep a change.

## How to use this guide

| Goal | Start by measuring | Verify before shipping |
|---|---|---|
| Start playback sooner | Time engine startup, peer connection, first HTTP range and decoding separately | The device presents the expected first frame |
| Reduce seek latency | Compare reads that hit disk, use mixed sources or wait for missing pieces | Repeated and cancelled seeks return the correct bytes at the requested position |
| Recover from a network outage | Block the loopback proxy until data is waiting to pass through it | The same HTTP request completes after recovery, with p95 latency reported |
| Reduce memory use and work | Count reads, copies, requests and live objects per cycle | Check for leaks, open descriptors and retained memory after teardown |
| Shrink the library | Measure the shipped file, its sections, exports and compressed size | Verify C declarations, build profile, library loading and playback on the target device |

For a first change, read sections 2, 5 and 9, set up the environment in section 3 and follow the workflow in section 6. For a release, also run the checks in section 8. Section 11 records measurements from December 26, 2026. Run the commands in Bash from the root of a working checkout.

## 1. Glossary

| Term | Meaning in SeekServe |
|---|---|
| Piece | A unit of data verified by libtorrent. A piece can span two files and may be available before it reaches the filesystem. |
| Byte range | Bytes of the selected file requested over HTTP. HTTP includes the final byte of a range. Internal reads take an offset and a length. |
| Reader and passenger | A reader moves the playback position. A passenger uses `role=listener` to read contiguous available data. |
| Cold start | The download directory starts empty. Record whether the engine, metadata, peers, decoder and rendering surface were ready. |
| Preparation | Work done before selection, such as fetching both ends of the next episode. Measure it even when it runs in parallel. |
| p50 and p95 | The median and 95th percentile of a defined sample. Report the sample size, units and how sessions were aggregated. |
| ABI | The binary contract between the caller and the library. It covers exported names, types, widths, calling conventions and buffer ownership. |
| LTO and ICF | Link-time optimization works across translation units. Identical code folding merges equivalent sections at link time. Inspect the resulting ELF file. |
| RSS, live heap and leaks | Resident set size counts resident pages. The live heap counts outstanding allocations. A leak scan looks for unreachable allocations. |

## 2. Principles

1. **Measure the work and its effect.** One fewer file open is a measurable saving. Check how it affects frame presentation in the app. Track latency, CPU, traffic, memory and energy separately.
2. **Preserve the bytes.** Wrong data, a frame from another timestamp or an early disconnect invalidates a fast result.
3. **Limit work to the requested range.** Before adding a cache or thread, count file opens, pieces examined and bytes copied per chunk.
4. **Make ownership and lifetime clear.** Identify who owns each socket, file, timer, callback and pending response, including during cancellation.
5. **Cover common and slow paths.** Test outages, short final pieces, shared files, backward seeks and concurrent source changes individually.
6. **Change one variable at a time.** Hold the libtorrent version, unrelated patches, proxy, build profile, fixture and decoder constant unless one of them is the variable under test.

The [C++ Core Guidelines](https://isocpp.github.io/CppCoreGuidelines/CppCoreGuidelines) provide a useful starting point. In particular, see Per.6 on measurement, R.1 on automatic resource management and CP.22 on calling code such as callbacks while holding a lock.

## 3. Prerequisites and tools

### 3.1 Reproduce the build profile

Use CMake 3.21 or later, Ninja, Git, a C++17 compiler and vcpkg. You can set `VCPKG_ROOT` for host builds. The [preset toolchain](../scripts/vcpkg-toolchain.cmake) defaults to `$HOME/vcpkg`. Bootstrapping may install tools and download dependencies. Save any build logs you need before running `setup.sh`, which recreates the selected profile’s directory.

```bash
git rev-parse HEAD
git status --short
git submodule status extern/libtorrent
git -C extern/libtorrent status --short
grep builtin-baseline vcpkg.json
cmake --version
ninja --version
c++ --version
bash scripts/test-build-portability.sh
./setup.sh slim
scripts/test-offline.sh build/slim
```

After editing source files, rebuild with `cmake --build build/slim -j 4`. After editing patches, rerun configuration in the same checkout. CMake applies the patches in [patches/libtorrent](../patches/libtorrent) to the submodule in order. Use two separate trees with independent submodules for a comparison. Resetting a shared submodule can erase someone else’s work.

### 3.2 Choose a build

| Build | Purpose | What to record |
|---|---|---|
| `./setup.sh debug` | Debugging with RTTI | libtorrent options and symbols |
| `./setup.sh slim` | Functional tests for the reduced feature set | Debug build, RTTI disabled and test logging enabled |
| `./setup.sh release` | Optimized host timings with tests | The `release` preset disables tests by default. The script re-enables them. |
| `./setup.sh asan` and `./setup.sh tsan` | Separate builds for memory errors and data races | Instrumentation overhead |
| `scripts/build-android.sh` | Native library for the app | NDK, API level, ABI, `MinSizeRel`, LTO, symbols and the shipped binary |

Keep BitTorrent tests on this host local. [scripts/test-offline.sh](../scripts/test-offline.sh) selects the suites listed in the [handoff notes](../RESUME.md). Running unfiltered CTest or the full C API suite can start DHT. Keep the filters in place when profiling. Use a dedicated temporary database for startup or persistence tests with the proxy blocked.

### 3.3 Diagnostics

- [AddressSanitizer](https://clang.llvm.org/docs/AddressSanitizer.html) detects out-of-bounds accesses and use after free. [UndefinedBehaviorSanitizer](https://clang.llvm.org/docs/UndefinedBehaviorSanitizer.html) detects signed integer overflow among other errors. For the offset checks in section 11.1, enable UBSan explicitly. The `asan` preset enables only AddressSanitizer. The combined run used `-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer -O1` on the listed translation units.
- [ThreadSanitizer](https://clang.llvm.org/docs/ThreadSanitizer.html) checks executed paths for data races. List any uninstrumented libraries and repeat cancellation tests. Other thread interleavings can still expose races after a clean run.
- On macOS, [scripts/check-native-leaks.sh](../scripts/check-native-leaks.sh) runs `/usr/bin/leaks` against real tests. Track open descriptors, threads, live memory and resident memory separately.
- The [ABI check](../scripts/check-cpp-abi.py) requires Python 3 and the NDK’s Clang. The [ELF check](../scripts/check-android-lib.sh) and LLVM tools inspect the shipped file.
- For video, [scripts/benchmark-frames.sh](../scripts/benchmark-frames.sh) requires FFmpeg with `libx264`, `lavfi` and `framehash`. It generates videos locally and compares streamed frames with frames decoded directly from the file.

## 4. Establish a baseline

### 4.1 Scope and contract

| Module on December 26, 2026 | Source files | Headers | Responsibilities |
|---|---:|---:|---|
| [seekserve-core](../seekserve-core/src) | 34 | 36 | Sessions, availability, scheduling, reads, media containers and caching |
| [seekserve-serve](../seekserve-serve/src) | 7 | 7 | Engine, HTTP range requests and control API |
| [seekserve-capi](../seekserve-capi/src) | 1 | 1 | C interface for FFI and JNI |

This count excludes external code, demos, tests and generated files. The modules’ `CMakeLists.txt` files listed all 42 `.cpp` files. A profile can exclude a listed file. Inspect `compile_commands.json` and the symbols in the artifact to see what the build compiled and retained.

```bash
for module in seekserve-core seekserve-serve seekserve-capi; do
  printf '%s\n' "$module"
  find "$module/src" -name '*.cpp' -exec wc -l {} + | sort -nr | head -6
  find "$module/include" -type f | wc -l
done
git diff --stat
git diff --check
```

Start by mapping responsibilities and locks in the larger files, including `engine.cpp`, `http_range_server.cpp` and `seekserve_c.cpp`. Measure symbol sizes, trace actual entry points and cover the branches before splitting a file. Line count alone is a poor reason to rewrite code.

### 4.2 Record the test conditions

Record the commit and local diff, test sources, CPU, operating system, concurrent workload, compiler, FFmpeg version, profile, configuration, piece size, selected file and file index. For network tests, record metadata availability, peer count, bandwidth limits, outage duration and the event that starts the recovery timer. For device tests, record the ABI, temperature, Flutter build mode, decoder state, display refresh rate, frame identification method and clock precision.

## 5. Acceptance criteria

| Check | Criterion |
|---|---|
| Correctness | Every expected byte or hash matches. A mismatch invalidates the sample and stays in the report. |
| ABI and profile | Optimizations preserve compatible declarations. The binary exports the functions in the header, retains expected dependencies and passes the profile checks. |
| Size | [build-android.sh](../scripts/build-android.sh) defines the arm64-v8a limit. It was 3,450,000 bytes after stripping at measurement time. |
| Latency | Apply the thresholds in each named test. For a new comparison, record the distribution and the number of pairs that improved. If the difference approaches run-to-run variation, repeat under more stable conditions. |
| Memory | Tests finish, callers free returned buffers and observed processes exit with no detected leaks. Investigate sustained growth after warmup. |
| Code quality | Prioritize paths with the most observed waiting, copying, contention or errors. Use complexity and duplication to guide investigation. |

`PassengerLeads.ScatteredRangesOnDisk` checks 100 HTTP response bodies and compares p95 latency with a 100 ms limit. The [decoder benchmark](../scripts/benchmark-frames.sh) checks 144 frame hashes per startup and five target positions per seek series. Report the two results separately because they measure different stages.

## 6. Run an optimization cycle

1. **State a hypothesis.** Identify the function, the work you expect to eliminate and a test that could disprove the hypothesis.
2. **Reproduce the problem.** Add a named test or a benchmark with identical input. Run it on the baseline and save the failure or measured cost. For races, leaks and timeouts, document how to trigger the condition.
3. **Make the change.** Edit the smallest relevant path. Compare algorithm changes independently of compiler and dependency changes. Keep critical sections short.
4. **Verify the fix.** Repeat the original test, boundary cases, error paths, concurrency tests and relevant offline suites. Report sanitizer runs separately.
5. **Compare A/B pairs.** Alternate A→B and B→A with identical fixtures. Use a monotonic clock, validate every result and record maxima and failures. Keep interrupted runs separate.
6. **Check the device.** Verify that the APK includes the measured binary and the app selects the intended configuration. Compare frame presentation, seeking and recovery under the same load.
7. **Decide.** Keep the change only when the measured benefit justifies the cost on other paths. Document limitations and gaps in coverage. Remove superseded experimental code.

## 7. C++17 guidelines

### R1. Preserve observable behavior

Test both the fast path and the conditions that rule it out. If every requested piece was on disk at selection time, the reader can return the vector it read directly. Even one piece that arrived during streaming may still be in a libtorrent buffer. `ByteSourcePiecesTest.ANewMiddlePieceMustNotBeReadFromTheFile` covers this case.

### R2. Reproduce the cost before refactoring

Count calls and bytes as well as elapsed time. The existing `disk_reads` counter in [byte_source.cpp](../seekserve-core/src/byte_source.cpp) showed that a resident range spanning three pieces took three logical reads. This assertion works even on a slow host. Use a separate benchmark to compare branches without counters.

### R3. Protect the API and its callers

Compare [seekserve_c.h](../seekserve-capi/include/seekserve_c.h) with the version callers use. Preserve integer types, constants, string termination, buffer sizes, error codes and ownership rules. Return library-allocated strings to `ss_free_string`. Check JSON semantics and callback behavior as well. Before changing the contract, reproduce the limitation and include the necessary changes and tests for affected callers.

### R4. Validate sizes, offsets and formats

- Check the sign and upper bound of an offset before subtracting it from the file size. Clamp the length to the valid span before computing the last byte. The `INT64_MIN` test reproduced an overflow in `ready_bytes`.
- Promote operands to 64 bits before multiplying piece count by piece size. Check conversions to `size_t` and `off_t`.
- Return only the bytes read from a short file. Never pad a short read with zeros. Test a misaligned first file, a middle file, a partial final piece, a trailing MP4 index, MKV and subtitles.
- Preserve the [HTTP server rules](HTTP_RANGE_SPEC.md) for `HEAD`, `206`, `416`, `503`, sharing and authentication.

### R5. Reduce passes and allocations

Measure how cost scales with both **request size** and **media file size**. For a 64 KiB probe, `ready_bytes` now inspects only pieces within the requested span and stops at the first missing piece. Previously, a request at the start of a complete file could scan the entire index.

Reuse the result of a single read when it already contains all the bytes. For a mixed range, reserve output capacity once and combine only consecutive spans that are safe to read together. Keep the lifetime of references and views explicit. Never retain a view into a temporary string, a completed request body or a buffer the cache can evict.

### R6. Account for retained memory

Prefer values and automatic storage duration for local resources. For shared objects, identify what keeps the data alive during asynchronous work. A callback can retain a session even when the entire object graph is still reachable. Check both ends of a `shared_ptr` relationship and use `weak_ptr` for observers that can handle expiry.

The [piece cache](../seekserve-core/src/piece_cache.cpp) retains at least the most recent piece, even if it exceeds the budget. The [reader](../seekserve-core/include/seekserve/piece_reader.hpp) keeps up to eight idle requests. Each request can retain its response buffer. Count each physical buffer once and include peaks during file changes. Check `PieceCacheTest.APieceBiggerThanTheLimitStillFits` and `TorrentPieceReaderTest.OnlyAFewAnswersNobodyTookAreKept`.

### R7. Make resource lifetimes explicit

Use RAII for descriptors, transactions, locks and threads. Verify that every open has a matching close, including on errors and exceptions. In C++17, each thread needs an owner and a shutdown plan. For detached workers, check that dependencies stay alive, that shutdown can interrupt I/O and that callbacks cannot outlive their owner.

Before keeping a file open across requests, test deletion, replacement, torrent rechecks, transfers from the part file and sharing. A descriptor can still refer to the old resource after a rename. If the bytes are missing, the reader must wait for them again.

### R8. Remove code only when the evidence supports it

Distinguish code omitted from the final link, code a suite never exercises and code unreachable in every supported profile. Check named exports, JNI, FFI, dynamic lookup, callbacks, factories and static initialization. Before adding a field, database index or configuration option, reproduce the limitation with existing data. Remove superseded paths and update all callers together.

### R9. Make synchronization explicit

- Document which mutex protects each shared value or which operation publishes it to readers. Use relaxed atomics only for independent counters that no reader relies on to infer the availability of other data.
- Use a predicate when waiting on a condition variable. Preserve the ordering between checking piece availability and putting the reader to sleep. Test `ByteSourceTest.CompletionRightAfterTheCheckWakesTheReader`.
- Release locks before calling external callbacks, performing disk I/O or waiting for other threads. In [piece_reader.cpp](../seekserve-core/src/piece_reader.cpp), a request can receive a synchronous reply. Look up shared state again when control returns.
- Once `cancel()` returns, a cancelled source must never consult the mapper or index again. Mark a previously available piece incomplete if it disappears. Test both a late notification and a selection change.

### R10. Measure network policy alongside CPU use

During startup, track selection, priorities, deadlines and bytes actually requested separately. Transferring a missing 2 MiB piece over a 1 MiB/s link takes at least two seconds if all its bytes must cross that link. Prefetching moves some of the work ahead of the user’s gesture. Measure speculative traffic, interruption, recovery and the time saved after the gesture.

Use a controlled proxy and loopback peers with DHT and discovery disabled. Test a passenger with and without `need=1`, the next reader and removal of an old reader. See the [scheduler policy](SCHEDULER_POLICY.md) for precedence rules.

### R11. Verify what each timer measures

A decoder can quickly produce frame 48 when the expected frame is 0. Check content and order. On Android, distinguish the open request, the first frame available to the player, submission to the rendering surface and the image presented on screen. Report the stage actually observed. Keep synthetic tests, authorized real media and injected faults separate.

### R12. Keep experiments reproducible

Give each variant its own source changes, build tree, temporary directory and logs. When running parallel work on external storage, record the load on that volume. Give each process distinct fixture and output names. A passing rerun on an idle machine after a timeout shows sensitivity to load. Keep the original failure in the record.

### R13. Isolate profiles and dependencies

The slim mobile build disables WebTorrent. Changing transport changes peer behavior and invalidates the comparison. Preserve the declared libtorrent patches, pinned versions and build tools. Test both the profile with logging enabled and the shipped profile with unused sections removed. Before adopting SIMD, PGO, a new data layout or new containers, profile on the target device and run regression tests across supported variants.

## 8. Native libraries

### 8.1 Build Android and verify the ABI

```bash
bash scripts/build-android.sh
source scripts/android-toolchain.sh
export NDK_BIN
lib=build/android-arm64-v8a/stripped/libseekserve.so
git show 41bb711:seekserve-capi/include/seekserve_c.h > build/released.h
scripts/check-cpp-abi.py build/released.h "$lib" 3450000
"$NDK_BIN/llvm-size" --format=sysv "$lib"
"$NDK_BIN/llvm-nm" --defined-only --print-size --size-sort --demangle \
    build/android-arm64-v8a/seekserve-capi/libseekserve.so | tail -25
```

Replace `41bb711` with the relevant release revision. Use the profile limit declared in [build-android.sh](../scripts/build-android.sh). The value above reproduces the December check. The Android script recreates the build directory for each ABI. Archive both files, one with symbols for crash analysis and one stripped for distribution.

The C and C++ check reads signatures, public types and linkage names from Clang’s AST. The preprocessor expands the `SS_*` macro list. The check is conservative and can flag an equivalent rewrite of a macro. It targets the current contract, which uses an opaque handle and has no public data structures. Exposing fields would require layout checks. Pair the header comparison with tests against the library the caller actually loads.

[check-android-lib.sh](../scripts/check-android-lib.sh) then checks ELF exports, dependencies, alignment, unwanted strings and the size limit. For a complete package, check the other `.so` files and the ZIP using the [Android guide to 16 KiB pages](https://developer.android.com/guide/practices/page-sizes). With the appropriate Android tools, run `zipalign -c -P 16 -v 4 app-release.apk` on an existing APK. Then check startup on a compatible device.

### 8.2 Trace source changes to shipped bytes

The [slim.cmake](../cmake/slim.cmake) profile uses per-function and per-data sections, hidden visibility, disabled RTTI, normalized paths and LTO outside Debug builds. Android also uses section garbage collection, safe ICF and relocation packing on supported API levels. The [export list](../seekserve-capi/exports.map) limits the symbols the linker must retain as roots.

Count `.text`, read-only data, relocations, exception tables and unwind frames together. Outlining repeated instruction sequences can reduce code size while adding unwind metadata for the extracted functions. Section 11 measures both effects. Internal LLVM flags depend on the pinned NDK version. Repeat the comparison and link tests before upgrading it.

### 8.3 Handle errors at the C boundary

C functions exposed through JNI or FFI must translate errors according to [C_API.md](C_API.md). [seekserve_c.cpp](../seekserve-capi/src/seekserve_c.cpp) also checks for handles invalidated by another thread. Preserve exception handling for dependencies that use it and run `CApiTest.CallsOnATorrentBeingRemovedAreErrors`. Disabling RTTI and disabling exceptions have different consequences.

### 8.4 Measure the engine and player separately

`libseekserve.so` contains the C++ engine. In the Android configuration measured here, `libmpv.so` contains mpv and FFmpeg. See the [media library size measurements](benchmarks/media-size.md) for the player breakdown. Within one ABI, compare bytes on disk, actual compressed bytes in the APK, dependencies and supported media features. The deterministic gzip measurement in section 11 is a secondary indicator.

### 8.5 iOS and desktop hosts

[scripts/build-ios.sh](../scripts/build-ios.sh) builds separate arm64 slices for devices and simulators. Check that the slices and header are present, then inspect symbols and size in the final statically linked app. Keep desktop diagnostic profiles separate. Android arm64 checks leave iOS compatibility unverified.

### 8.6 Memory and resources

```bash
bash scripts/check-native-leaks.sh build/slim
```

On macOS, the script starts three processes under `leaks --noContent --atExit`. It checks every GoogleTest repetition and requires a leak report showing zero leaked blocks. It prints the log location at startup. The process must finish teardown. Logs retain functional failures even when the detector finds no leaks.

For a longer observation, sample at the end of each iteration and again after callbacks have had time to finish. Record open descriptors, threads, live heap, RSS and reusable memory where available. Account separately for allocations by the test runner and system frameworks. Investigate a rising RSS even when the live heap is stable. A growing cache may still be reachable and escape detection in an exit scan.

### 8.7 Compare builds across Macs

1. Rebuild the same revision with the same patch series and dependency baseline. Include a directory whose name contains spaces.
2. Record the NDK, Clang version, ABI, API level, options and size of each file. Confirm that the compiler invoked belongs to the NDK the script selected.
3. Compare the full SHA-256 first. Then compare the `code sha256` value from `build-android.sh`, which excludes the build ID. If only the second pair matches, record the full-file mismatch.
4. Report simulated host toolchain selection, separate build directories on one Mac and builds on two physical Macs as three distinct checks. Only the last one demonstrates reproducibility across machines.

## 9. Common pitfalls

| Observation | What to check |
|---|---|
| The first frame appears unusually quickly | Look for the expected first-frame hash or visual marker. Time preparation too. |
| Cached seeks are fast and remote seeks are slow | Measure bytes already present, bytes transferred, peer queue depth and the first piece requested. |
| A build is smaller | Check that required code is present. Verify the profile, stripping, data sections and compression. Test playback, exception handling and shutdown. |
| Memory grows after many seeks | Separate live heap, resident pages, reclaimable cache, mapped files, active workers and player memory. |
| All filtered tests pass | Count tests actually run, skipped tests and disabled cases. |
| The leak scan is clean but tests failed | Reject the run. Check response bytes and thresholds before using the results. |
| Two workstations perform differently | Align sources, patches, toolchains, storage, load and peer capacity. Repeat with no concurrent builds. |
| Video starts in the example plugin | Identify which path ran. Both Flutter examples use `SsVideoPlayer`. Test the host app’s JNI service separately from the Dart FFI client. |

## 10. Record results and discrepancies

Keep a compact report in the repository. Archive full logs separately after removing user data. For streaming measurements, follow the [December 26 report](benchmarks/streaming-2026-12-26.md).

```text
Date, author, baseline commit and local changes
Proposed mechanism and the test that makes it observable
Profile, hardware, runtime, input data, constraints and network conditions
Initial result, fix, repeated result and counterexamples
Samples, units, medians, tail latency, maximum, failures and unresolved causes
Byte validation, memory, ABI and artifact size
Decision, limitations, remaining checks and log location
```

## 11. Measurements from December 26, 2026

The figures below come from distinct snapshots. The first `ByteSource` change, its later bounds checks and the Android linker experiment each had their own baseline. The [network recovery report](benchmarks/recovery.md#full-candidate-through-0012) covers the later candidate through patch `0012`.

### 11.1 C++ reads and byte range cost

The host was an Apple M2 Pro running macOS 26.3 with Apple Clang 17.0.0, CMake 4.2.3 and Ninja 1.13.2. The isolated benchmark used the slim host profile. It rebuilt `ByteSource`, the mapper, availability index, cache and unit tests at `-O2` and kept dependencies in Debug. Both variants shared the same baseline. The benchmark measured `ByteSource` directly and checked the bytes. Android video playback has a separate test.

**Reproduced behavior.** A resident read of 1,111 bytes at offset 998 in a 2,500-byte file with 1,000-byte pieces took three logical reads and three copies into the output buffer. After truncating the file to 1,004 bytes, the same request took two reads to return the six remaining bytes. The availability check could also scan the entire index. UBSan reproduced a signed overflow with `offset = INT64_MIN`.

**First change.** The resident path groups consecutive pieces that were on disk at selection time and returns the vector from the read directly. The mixed path preserves the source of each span. The availability check validates the offset before subtraction and stops no later than the final piece of the requested range.

| Test in [test_byte_source.cpp](../tests/unit/test_byte_source.cpp) | Observed result |
|---|---|
| `OneFileReadForAResidentRangeAcrossPieces` | 3 → 1 logical file read, with all bytes correct |
| `ResidentRangeWaitsForTheFileAndReturnsOnlyBytesStillThere` | Zero file opens before availability. Once available, file opens fell from 2 to 1 and all six returned bytes were correct. |
| `ANewMiddlePieceMustNotBeReadFromTheFile` | The file supplied both ends and the piece reader supplied the middle. |
| `ReadyBytesStopsAtTheRequestHoleOrFileEnd` | UBSan initially reported overflow. The fix passed the boundary cases and the check after `cancel()`. |
| `ReadyBytesAccountsForThePreviousFileInTheFirstPiece` | The result excluded the 875-byte prefix from the previous file. |

**Benchmark.** `ByteSourcePiecesTest.DISABLED_ResidentReadCost` ran in 15 alternating pairs. The index represented 4 GiB in 65,536 pieces of 64 KiB each. Only the two pieces being read were materialized. Probes measured lookup cost on a complete index. Reads repeated two resident ranges and checked all returned bytes. Times below are medians per batch.

| Work per batch | Before | After | Reduction in median | Pairs improved |
|---|---:|---:|---:|---:|
| 512 availability probes of 64 KiB | 30.007 ms | 0.085 ms | 99.7% | 15/15 |
| 2,048 aligned 64 KiB reads | 71.819 ms | 59.429 ms | 17.3% | 11/15 |
| 2,048 reads of 64 KiB spanning two pieces | 151.189 ms | 66.379 ms | 56.1% | 15/15 |

File opens fell from 4,096 to 2,048 in the two-piece case. The HTTP server ends each chunk at a piece boundary, so this saving applies directly to internal reads that cross a boundary. The aligned-read improvement was less consistent. The before/after batch maxima were 114.670 / 0.313 ms, 120.003 / 77.476 ms and 338.401 / 140.662 ms, respectively. A variant that also passed the mapping to the private method won only 8 of 15 aligned-read pairs and was discarded.

The first optimized variant passed 33 tests in each of four configurations, `-O2`, Debug, ASan with UBSan, and TSan. It also passed 14 targeted integration tests, including nine `HttpRangeServerPassengerTest` cases, the scattered-read test and four multi-file torrent cases. The sanitizers covered the translation units listed above. Prebuilt dependencies were uninstrumented.

**Subsequent bounds and descriptor fix.** Two more tests exposed separate problems in `read`. The benchmark above predates these fixes.

| Test in [test_byte_source.cpp](../tests/unit/test_byte_source.cpp) | Before | After |
|---|---|---|
| `ByteSourceTest.InvalidLengthNeverOpensAFile` | A negative length opened the file before a vector allocation threw. Open descriptors rose from 4 after the first iteration to 13 after the tenth. | The read returns `invalid_argument` with zero disk reads. The disk path allocates the buffer before opening a descriptor. |
| `ByteSourceTest.ReadsStopAtTheSelectedFileBeforeMappingTheRange` | UBSan detected overflow when the code added `INT64_MAX` to offset 2,497. | The reader clamps the range before mapping and returns the last three bytes. Empty reads, negative offsets, availability checks and cancellation also pass. |

All 35 enabled tests in the two `ByteSource` suites passed in each of the four configurations. The disabled benchmark was excluded from these counts. To run it explicitly in the slim host build, use the following command. This runs the fixture in the selected build profile. To compare with the table, reproduce the isolated `-O2` configuration and alternating pairs described above.

```bash
build/slim/tests/seekserve-unit-tests --gtest_also_run_disabled_tests \
  --gtest_filter=ByteSourcePiecesTest.DISABLED_ResidentReadCost
```

### 11.2 Android linker optimizations

This experiment relinked the same object files from the initial 3,362,696-byte candidate. It used NDK r28c `28.2.13676358`, Clang 19.0.1, API 28, arm64-v8a, 30 C functions, libtorrent `59b9c607b` with patches through `0009` and vcpkg `aa2d37682e33`. The comparison isolates the linker and predates further C++ and network changes. Later builds can differ in size.

“Merge” means `-enable-merge-functions`. “Reruns” gives the value of `-machine-outliner-reruns` after the first pass. The threshold is `-outliner-benefit-threshold`. Compressed sizes use Python 3.11 and `gzip.compress(data, compresslevel=9, mtime=0)`. All sizes are in bytes.

| Variant | Stripped file | gzip | .text | .eh_frame |
|---|---:|---:|---:|---:|
| Baseline, threshold 48 | 3,362,696 | 1,740,297 | 2,486,764 | 362,088 |
| Merge only | 3,337,752 | 1,729,554 | 2,470,172 | 355,412 |
| 2 reruns only | 3,332,856 | 1,733,271 | 2,451,096 | 366,484 |
| Merge, threshold 32, 4 reruns | 3,301,560 | 1,729,249 | 2,403,836 | 375,828 |
| Merge, threshold 36, 2 reruns | 3,302,872 | 1,726,708 | 2,414,168 | 369,868 |
| Merge, threshold 48, 2 reruns | 3,307,800 | 1,720,652 | 2,434,660 | 359,516 |
| **Merge, threshold 48, 4 reruns** | **3,306,680** | **1,720,402** | **2,433,084** | **359,836** |
| Merge, threshold 48, 6 reruns | 3,306,680 | 1,720,402 | 2,433,084 | 359,836 |
| Merge, threshold 56, 4 reruns | 3,310,600 | 1,717,923 | 2,443,144 | 355,816 |
| `--lto-O1` only | 4,315,712 | 2,011,405 | 2,974,452 | 726,564 |

The selected configuration saved **56,016 bytes** in the stripped file and **19,895 bytes** with gzip. Relative to that choice, threshold 32 saved a further 5,120 bytes on disk but added 8,847 compressed bytes. Threshold 56 saved a further 2,479 compressed bytes but added 3,920 bytes on disk. Six reruns produced the same sizes as four. The experiment measured size only. The effect of these flags alone on CPU usage or first-frame latency remains unmeasured.

**Checks.** Before the change, the build omitted merging and additional reruns. Debug received an LTO threshold even though LTO was disabled. After the change, all 16 portability checks passed. An actual C++17 test library with exceptions linked for arm64-v8a and x86_64 with spaces in the source, output and NDK paths. The Intel macOS and Linux toolchain selection tests used simulated hosts. The x86_64 link check covered the test library only.

### 11.3 ABI and memory

A modified declaration of `ss_start_server` with a 32-bit port in place of the 16-bit port passed a symbol-only check. [check-cpp-abi.py](../scripts/check-cpp-abi.py) rejected that argument change, a callback change, a changed constant, C++ linkage and the conversion of the opaque handle to a public structure. It accepted a parameter rename. The underlying binary check rejected the library with an artificial 1,000-byte limit. The actual header from `41bb711` matched the C11 and C++17 declarations, and the library built with the selected linker settings passed the ELF checks.

**macOS exit scans.** A positive control that deliberately leaked one block caused `leaks` to exit with status 1. The version that freed the block reported zero leaks. The script in section 8.6 then ran the following cases on a slim host build with the first `ByteSource` change.

| Process | Repetitions × tests | Coverage | Leaks detected |
|---|---:|---|---:|
| C API | 10 × 2 | Creation, file sharing, release and destruction | 0 |
| Streaming | 10 × 3 | 1,000 verified HTTP ranges, 40 abandoned reads and shutdown with a pending response | 0 |
| Network outage | 3 × 1 | 90 cached reads and three responses pending until recovery | 0 |

The C API process ran `CApiTest.CreateAndDestroyEngine` and `CApiTest.AFileShareOpensAFileOfTheSavePathOnly`. The streaming process ran `HttpRangeServerWaitTest.StopEndsAWaitingResponse`, `HttpRangeServerWaitTest.FreshRangesAfterFourCancelledReads` and `PassengerLeads.ScatteredRangesOnDisk`. The outage process ran `PassengerLeads.CachedSeeksDuringOutageAndPendingRangeRecovers`.

All 53 cases passed with temporary data on the system volume. In an earlier run on an external volume busy with builds, four of ten scattered-read iterations failed because of timeouts or latency. The detector still reported zero leaks. The script correctly rejected that run. Test thresholds stayed unchanged.

**Longer observation.** In a separate process, a GoogleTest listener sampled `malloc_zone_statistics`, `proc_pidinfo` and `task_info(TASK_VM_INFO)` 200 ms after each iteration. All 100 consecutive cycles of the three streaming tests passed, with 10,000 verified HTTP ranges, 400 abandoned reads and 100 shutdowns with pending responses. Values below are medians over ten cycles.

| Metric | First 10 | Last 10 |
|---|---:|---:|
| Open descriptors | 3 | 3 |
| Threads | 3 | 3 |
| Live heap, bytes | 1,403,408 | 1,403,280 |
| RSS, bytes | 59,957,248 | 70,893,568 |
| Reusable pages, bytes | 3,276,800 | 32,489,472 |
| Physical footprint, bytes | 44,802,624 | 22,864,448 |

Open descriptors stayed at three throughout these streaming cycles. Thread counts ranged from three to five. RSS rose alongside reusable memory. Live heap usage stayed between 1,003,392 and 1,414,912 bytes. These observations cover the macOS processes and paths exercised here. The decoder, Android renderer, app lifecycle and invalid inputs require separate measurements.

### Recheck with delayed-write protection

The [eight exit scans](benchmarks/data/macos-leaks.json) on the build through patch 0015 used the external SSD for both build products and temporary files. Every process reported zero leaked bytes. The first run failed the five-second outage limit once at 7,827 ms. The second stopped after one scattered-read p95 of 353,782 µs exceeded 100,000 µs. The third passed all 53 checks with the same executable and limits. Its three outage measurements were 319, 141 and 135 ms. The timing failures remain in the data. A clean exit scan measures unreachable allocations in those processes and cannot exclude retained caches or leaks on other platforms.

The [final 0016 recheck](benchmarks/data/macos-leaks-0016.json) includes the queued priority fix on shutdown. Both initial attempts stopped at the scattered-file gate on the busy external SSD. Three of the twenty p95 values exceeded the 100 ms limit, reaching 1,119.570 ms. In the complete third attempt the maximum p95 was 22.579 ms across ten repetitions. All 20 C API, 30 range and three outage cases passed. Recovery measured 132, 139 and 142 ms. All seven processes, including the two failed timing runs, reported zero leaked bytes.
