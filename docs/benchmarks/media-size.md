# Android player size

The [Android fork](../../external/media_kit/media_kit_libs_android_video/)
of `media_kit_libs_android_video` 1.3.8 saved **2,967,024 bytes (23.26%)**
on arm64 before APK packaging. Its Java code and JNI bridge must ship together.
Do not install just the new helper into an APK containing the upstream Java
class. The new bridge calls private Java methods in the fork.

| Native file, arm64-v8a | Release bytes | Rebuilt bytes | Saved bytes |
|---|---:|---:|---:|
| libmpv.so, including FFmpeg | 12,369,680 | 9,779,696 | 2,589,984 |
| libmediakitandroidhelper.so | 386,696 | 9,656 | 377,040 |
| Both | 12,756,376 | 9,789,352 | 2,967,024 |

These are file lengths. APK alignment, compression, signatures and other
libraries affect install and delivery sizes. For comparison, summing raw
DEFLATE sizes at level 9 on the same pair gave 5,705,876 and 4,835,101 bytes.
The measured files do not include libseekserve.so. None of these sizes
predict time to first frame.

## Flutter packaging

The plugin registers one Gradle task per requested Flutter target before
`preBuild`. For example, `flutter build apk --release --target-platform android-arm64`
builds only arm64-v8a. A build which also requests `android-arm` or
`android-x64` runs the same source recipe for each ABI. Each target has
its own cache key, generated `jniLibs` directory and reference archive.
No binary belongs in the source tree.

| ABI | Original pair bytes | Rebuilt libmpv | Rebuilt JNI | Rebuilt pair | Reduction |
|---|---:|---:|---:|---:|---:|
| arm64-v8a | 12,756,376 | 9,779,696 | 9,656 | 9,789,352 | 23.26% |
| armeabi-v7a | 12,033,344 | 9,715,152 | 6,984 | 9,722,136 | 19.21% |
| x86_64 | 16,183,864 | 13,143,176 | 9,208 | 13,152,384 | 18.73% |

On x86_64 the previous JNI-only replacement still occupied 15,825,544
bytes. Rebuilding the player saved a further 2,673,160 bytes. On
armeabi-v7a, the previous 11,753,516 bytes fell by another 2,031,380
bytes. All three builds use the same release's FFmpeg component selection
and apply the same EGL change. Device playback was tested on arm64.
The other rows measure cross-compiled Android binaries. On the ARMv7 build,
compilation resumed from the completed FFmpeg archives after a planned
interruption. Its FFmpeg `armv7-a`, `-mfpu=neon` and `-mcpu=cortex-a8`
flags match the release, as do `armv8-a` on arm64 and `generic` on x86_64.

## Reproduce

From the repository root on macOS, install the Android NDK r28c
(`28.2.13676358`), Python 3, Ninja, pkg-config, GNU Make, curl, patch, unzip and tar
with xz support. The build looks under the standard Android SDK locations
and honors `ANDROID_NDK_HOME`. [The project toolchain](../../scripts/android-toolchain.sh)
can also prepare the NDK. The standalone script does not use Flutter, Gradle or pub.
The test host used Python 3.11.14, Ninja 1.13.2, pkg-config 2.5.1 and GNU
Make 4.4.1. On a second Mac, install the same NDK and make the build tools
visible to both the terminal and the Gradle process. With Homebrew,
`brew install python ninja pkgconf make xz` provides the additional tools.
For x86_64, also install NASM (`brew install nasm`, tested with 3.01)
and put it on the Gradle process's PATH. ARM builds do not need NASM.
The script prefers `gmake` when available. It uses two build jobs by default.
Set `SEEKSERVE_JOBS=1` to limit Make, Ninja and the final link to one worker
per target when running the build alongside an emulator. It downloads Meson 1.5.2 as a
pinned wheel into a private directory. No global Meson installation is needed.

```bash
./scripts/media-build.sh arm64-v8a
./scripts/media-build.sh armeabi-v7a
./scripts/media-build.sh x86_64
```

[The build script](../../scripts/media-build.sh) verifies SHA-256 on every
download it uses, including source cache hits. The 16 arm64 inputs total
105,319,882 bytes (100.44 MiB) in `build/media-lab/cache`. Allow at least
1 GiB for an isolated work directory.
For an offline source build on another Mac, copy only the verified download
cache from a complete build and start with an empty `build/media-lab/compiled`.
The plugin, sources and patches must come from the same Git commit.

The [symbols downloader](../../scripts/media-symbols.py) requests only
the selected ABI and central directory of the pinned four-ABI ZIP.
On arm64 the release host returned two HTTP 206 responses of 35,805,079
and 16,914 bytes. This saved 109,172,692 bytes compared with downloading
all 144,994,685 bytes. The 40 arm64 ZIP entries passed integrity checks.
Extracted files matched those from the full verified archive byte for byte.
The same host returned 35,381,530 bytes for the ARMv7 entries and
39,055,399 bytes for x86_64, excluding the common 16,914-byte directory.
Each response must have the expected range, length and SHA-256. A server
that ignores Range must return the entire archive with its original SHA-256.
The cache keeps only the two verified parts in either case.

The local `compiled` directory contains each unstripped player and a
SHA-256 recorded after a successful audit. The cache key includes the host
platform, target ABI, the two build scripts, the symbols downloader and the EGL patch.
These scripts pin the NDK and source checksums. On reuse, the script checks the cached bytes,
rebuilds the helper, strips both libraries and repeats the audit. The
local checksum detects accidental corruption. Never import an untrusted
compiled cache. A clean Gradle run can reuse this directory across apps.
Gradle can also skip the task entirely if its inputs and outputs are unchanged.

A successful Gradle cache hit retains only `audit.txt` in its new working
directory. The previous staging logic left 193,268 KiB allocated there
on x86_64, measured by `du -sk`. The updated test verifies both staged
files byte for byte and checks that no duplicate remains beside the audit.
The script keeps all cold builds, standalone work directories and failed
builds for relinking, verification and diagnosis.

The script prints its work directory at startup and the verified directory
on success. Keep `candidate/unstripped` for symbol checks and diagnostics.
Place only the two shared libraries from `candidate/<abi>` in the
corresponding APK library directory. Gradle stages these automatically.

For each ABI, run the negative controls against the working directory
printed by the build. On a Mac with the default Android SDK location, run the following
commands after assigning that path to `work`.

```bash
ndk="${ANDROID_NDK_HOME:-$HOME/Library/Android/sdk/ndk/28.2.13676358}"
export PATH="$ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin:$PATH"
./scripts/media-test.sh "$work"
```

[The negative controls](../../scripts/media-test.sh) and
[the audit](../../scripts/media-audit.py) gave these results on an M2 Pro.
Both Apple Silicon and Intel Macs use the NDK host folder `darwin-x86_64`.
Three clean ARM64 source builds on the same Mac, one in a path containing
spaces, produced byte-identical copies of the 15 static libraries and
both shared libraries before and after stripping. The third, using the
multi-ABI recipe with `SEEKSERVE_JOBS=1` and an empty compiled cache,
matched all 19 files from the original ARM64 recipe. Both shared
libraries extracted from the Gradle-built arm64 APK matched as well. A second physical Mac has not been
tested. To compare machines, run a source build on each host and compare
both hashes. Keep each `audit.txt` and inspect any differing feature,
version, NDK or compiler output before shipping.

```bash
(cd "$work/candidate" && shasum -a 256 */*.so)
# On a cold build, compare intermediate libraries as well.
(cd "$work/stage/lib" && shasum -a 256 *.a)
```

| ABI | File | SHA-256 |
|---|---|---|
| arm64-v8a | libmpv.so | `7f34e69e97cc610940f9bd95c0bb168925633e4ed307a44140dafe3f9f3c9c1f` |
| arm64-v8a | libmediakitandroidhelper.so | `104ffc2c4d7fae9be9186876204cdb94705fa9aa03dd49ed6f965e40041b491a` |
| armeabi-v7a | libmpv.so | `6f7b9546866baa4a78fa334c57bd6dcc14c17355dab3c834a52b44982ada4d0a` |
| armeabi-v7a | libmediakitandroidhelper.so | `9340390b4a6def2137d771f9a677e6add7a7217a7d24be2e7eeae316972ea247` |
| x86_64 | libmpv.so | `4df613befe31c328866ab427627d2c737f035f586d0645805472cc20b557cfe9` |
| x86_64 | libmediakitandroidhelper.so | `44a3f0ca0d9fb4803712e3328a0783c1dc00213de1b247f700ebe0e5afaca64d` |

| Check | Result |
|---|---|
| Upstream pair passed as the candidate | Rejected, zero reduction |
| Candidate paired with upstream debug symbols | Rejected, stripped bytes differ |
| Rebuild from the cached inputs | Passed, smaller pair and all checks below |
| [Symbol archive fixtures](../../scripts/media-symbols-test.py) | 5 passed, covering all three ABIs, HTTP 206, HTTP 200, incorrect offsets, corrupted directory and a cache for another ABI |
| Corrupt JAR in a private download cache | Rejected by the pinned SHA-256 before staging any library |
| `SEEKSERVE_JOBS=0` | Rejected before starting a build, since Ninja treats zero as unlimited parallelism |
| Repaired player cache, staging path containing spaces | Both libraries match the originals from the source build, only the audit remains in the temporary build directory |
| Truncated libmpv in a private compiled cache | Rejected by the recorded SHA-256 before staging any library |
| Parent Git checkout used for mpv's version | Detected the SeekServe tag in the binary. Git discovery now stops at the build directory |
| FFmpeg built without V4L2 | Rejected after six decoder registrations disappeared |
| Strip the release again with NDK r28c | Zero bytes saved on mpv and 272 bytes on the helper |

## What changed

The [v1.1.7 release](https://github.com/media-kit/libmpv-android-video-build/releases/tag/v1.1.7)
includes matching static archives in `debug-symbols-default.zip`.
The build retains its static dav1d and Mbed TLS libraries and reads its
original FFmpeg registration tables independently of the recompiled code.
Stripping the accompanying upstream debug libmpv with the same NDK
reproduced the entire libmpv distributed in
`default-arm64-v8a.jar` byte for byte. The same check ties the candidate's
symbol inventory to the actual stripped candidate. The original JAR SHA-256
is `4363dfa5d3d415b91c1f16f6fb90c3fe59a77dfd3f9b824d2b24b492d6b09df9`.

The [upstream default FFmpeg configuration](https://github.com/media-kit/libmpv-android-video-build/blob/fe8c3ac1a91c09aa6fb1deccbc833f1bafa54768/buildscripts/flavors/default.sh)
already uses `--enable-small` and a selected set of components. The
[codec build](../../scripts/media-codecs.sh) reads the SHA-256 pinned
component flags as data. It preserves the upstream DASH URL escaping and
HLS fragmented-MP4 seek patches, plus JNI, MediaCodec, network and
runtime CPU detection. Disabling automatic dependency discovery also
disabled six V4L2 decoders in a first experiment. The audit rejected
that build because only 294 of 300 registrations remained. Explicitly
enabling V4L2 restored all six.
The selected FFmpeg protocols contain no BitTorrent implementation.

| Input | Version | How the Android player uses it |
|---|---|---|
| mpv | [78d43740](https://github.com/mpv-player/mpv/tree/78d43740f52db817d98bcf24fb30a76ab6fa13ff) | Rebuild with the upstream VM bridge and the [EGL fix](../../external/media_kit/patches/0001-android-egl.patch) |
| FFmpeg | 6.0 | Rebuild six static libraries with the release's component selection |
| libxml2 | 2.10.3 | Rebuild the upstream minimum, threads and tree configuration for DASH |
| FreeType, FriBidi, HarfBuzz, libass | 2.13.0, 1.0.12, 7.2.0, 0.17.1 | Rebuild font loading, text direction, shaping and subtitle rendering |
| dav1d, Mbed TLS | 1.2.0, 3.4.0 | Use the release's static libraries with their matching headers |

[Upstream revisions](https://github.com/media-kit/libmpv-android-video-build/blob/fe8c3ac1a91c09aa6fb1deccbc833f1bafa54768/buildscripts/include/depinfo.sh)
determine the component versions. The NDK targets Android API 28. Each
rebuilt component uses Clang `-Oz`, function/data sections and ThinLTO.
The linker removes unreachable sections, folds identical code conservatively,
packs relocations and uses [NDK version scripts](https://developer.android.com/ndk/guides/symbol-visibility).

| Selected ELF sections in libmpv | Release bytes | Rebuilt bytes |
|---|---:|---:|
| Dynamic symbols, strings, versions and hashes | 443,107 | 13,308 |
| Dynamic and PLT relocations | 516,528 | 19,075 |
| Machine code in `.text` | 8,049,436 | 6,561,856 |
| Unwind information and index | 1,059,088 | 953,468 |

The audit reads the release's FFmpeg registration objects with
`llvm-ar` and `llvm-nm`. The cold build compared those tables with the
rebuilt archives and found no differences. Every audit checks that all
300 referenced symbols survive in both linked players. An additional set
of 13 probes covers libass, fonts, DASH XML, TLS and dav1d. Three
additional inverse-transform checks cover H.264, HEVC and VP9. The ARM
builds use NEON. The x86_64 checks target SSE2, AVX and AVX2, with
FFmpeg runtime CPU detection enabled. The three source builds had
`CONFIG_RUNTIME_CPUDETECT`, `CONFIG_JNI` and `CONFIG_MEDIACODEC` set to 1
in `av/config.h`, with `CONFIG_GPL` and `CONFIG_NONFREE` set to 0.
The tables identify 139 decoders, 5 encoders,
70 demuxers, 21 protocols, 18 parsers, 41 bitstream filters and 6 filters.
A broad symbol-name scan overcounts by 18 because it also matches
internal functions and descriptors never registered by this build.
H.264, HEVC, AV1, VP9, MediaCodec, AAC, Opus, MOV/MP4, Matroska and
subtitle support stay in the linked binary. The mpv feature string retained all original features and
added `glob` and `glob-posix` with the newer API target.

## JNI lifecycle

The old plugin kept its application context after the last Flutter engine
detached. The original C++ helper also retained an asset manager through
an untracked JNI global reference and used a new detached thread plus a
blocking future for each content URI. The fork moves Android operations
to Java, uses bounded asset copy buffers and drops the native class
reference on the final detach. Pending calls take a local reference.
A native worker attaches only if the JVM reports it as detached, then
releases that attachment on return.

Run `external/media_kit/media_kit_libs_android_video/test/lifecycle.sh`
with a JDK and host C compiler. Before the fix, the original Java plugin
with a no-op context JNI stub failed `last detach retained context`.
The fork passed 50 iterations on a real JVM with `-Xcheck:jni`, fake
Android/Flutter types, two engines, a worker thread, a Java-attached
thread, descriptor calls, a 131,073-byte asset and a missing asset.
This fixture does not exercise Android content providers or EGL.
The Android 15 headless emulator rejected a zero-valued
`EGL_CONTEXT_FLAGS_KHR` attribute with `EGL_BAD_ATTRIBUTE` (0x3004).
Omitting that attribute for zero flags yielded `EGL_SUCCESS` (0x3000)
and the APK displayed real frames. All three builds include this fix. The Intel and
ARMv7 checks confirm that the patch was applied and the source compiled.
They do not measure display on those platforms.

## Compatibility and distribution

- Each pair kept its SONAME, expected machine type
  and at least 16 KiB alignment for all LOAD segments. The helper dropped
  dependencies and neither library added a system dependency. The
  [Android loader](https://android.googlesource.com/platform/bionic/+/HEAD/android-changes-for-ndk-developers.md)
  supports the Android-specific RELR tags from API 28. The SeekServe
  plugin, example and app set minSdk 28. The upstream package serves
  older devices too. The fork requires Android 9 or later.
- All 57 exported mpv and FFmpeg JNI API names and 12 Java/helper names
  matched. On arm64, total exports fell from 6,723 to 57 on mpv and from 703 to 12
  on the helper. A host or extension looking up other FFmpeg or C++ symbols
  directly would need a separate compatibility review. The inventory checks
  cannot establish decoder speed, output fidelity or device compatibility.
- For an A/B run, change only the two player libraries. Check startup,
  repeated seeks, audio track changes, subtitle rendering, hardware decoding
  and software fallback. Use the same device, Android version, content,
  cache state and network profile. [Player measurements](player.md) describe
  the event boundaries. This script never deploys or signs an APK.
- The [mpv licensing notes](https://github.com/mpv-player/mpv/blob/78d43740f52db817d98bcf24fb30a76ab6fa13ff/copyright)
  describe the `-Dgpl=false` build. The FFmpeg flavor disables GPL and
  nonfree components and enables version 3. Preserve notices and review
  [FFmpeg's distribution guidance](https://ffmpeg.org/legal.html), the
  [helper MIT license](https://github.com/media-kit/media-kit-android-helper/blob/42054e5d479f39ccbb0ae604862e2bcaf59b74c2/LICENSE)
  and all other linked dependencies before shipping. Keep corresponding
  sources, patches, configuration and relinking materials for the actual
  distributed build. Keep the complete cold-build directory with the static
  libraries, original license files, source patches, generated FFmpeg
  configuration, linker inputs and logs. A local compiled cache or an APK
  alone does not provide the materials for relinking.
