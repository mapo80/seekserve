#!/usr/bin/env bash
# Cross-compile SeekServe C API for Android.
# Produces a shared library for each ABI, the same from any machine: the NDK,
# vcpkg, the sources of the dependencies and libtorrent are at fixed versions,
# and what is missing is downloaded (scripts/android-toolchain.sh).
#
#   ./scripts/build-android.sh
#
# Environment:
#   SEEKSERVE_ANDROID_ABIS       space-separated (default: arm64-v8a, the only one
#                                the app ships). Example: "arm64-v8a x86_64".
#                                Not armeabi-v7a: mp4_sample_cursor.cpp counts in
#                                __int128, which 32 bits do not have.
#   SEEKSERVE_SLIM               ON (default): only what the engine uses, built
#                                for size (cmake/slim.cmake). OFF: everything,
#                                with libtorrent's logs, to look into a problem.
#   SEEKSERVE_ENABLE_WEBTORRENT  OFF (default): WebRTC connections bypass the
#                                SOCKS5 proxy. ON needs SEEKSERVE_SLIM=OFF.
#   ANDROID_NDK_HOME, VCPKG_ROOT used if they are the right ones
#   SEEKSERVE_TOOLCHAIN_DIR      where the missing tools go (build/toolchain)
#   SEEKSERVE_JOBS               parallel compilations (default: the processors)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
JOBS="${SEEKSERVE_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)}"
WEBTORRENT="${SEEKSERVE_ENABLE_WEBTORRENT:-OFF}"
SLIM="${SEEKSERVE_SLIM:-ON}"

if [ "$SLIM" = "ON" ] && [ "$WEBTORRENT" = "ON" ]; then
    echo "ERROR: WebTorrent needs what the slim library leaves out: set SEEKSERVE_SLIM=OFF too." >&2
    exit 1
fi

abi_to_triplet() {
    case "$1" in
        arm64-v8a) echo "arm64-android" ;;
        x86_64)    echo "x64-android" ;;
        *) echo "ERROR: unsupported SeekServe ABI '$1'. Choose arm64-v8a or x86_64." >&2; return 1 ;;
    esac
}

# Check every requested ABI before downloading tools or partially staging a
# multi-ABI build. The media libraries separately support 32-bit ARM.
IFS=' ' read -r -a ABIS <<< "${SEEKSERVE_ANDROID_ABIS:-arm64-v8a}"
if [ -z "${ABIS[0]:-}" ]; then
    echo "ERROR: specify arm64-v8a or x86_64 in SEEKSERVE_ANDROID_ABIS" >&2
    exit 1
fi
for ABI in "${ABIS[@]}"; do
    abi_to_triplet "$ABI" >/dev/null
done

# shellcheck source=scripts/android-toolchain.sh
source "$SCRIPT_DIR/android-toolchain.sh"

# libtorrent and the one submodule of it that is needed, restored if a file is
# missing.
LIBTORRENT="$PROJECT_DIR/extern/libtorrent"
[ -f "$LIBTORRENT/CMakeLists.txt" ] \
    || _retry git -C "$PROJECT_DIR" submodule update --init extern/libtorrent
[ -f "$LIBTORRENT/deps/try_signal/try_signal.cpp" ] \
    || _retry git -C "$LIBTORRENT" submodule update --init --force deps/try_signal
if [ "$WEBTORRENT" = "ON" ]; then
    git -C "$LIBTORRENT" submodule update --init --recursive deps/libdatachannel
fi

echo "=== SeekServe Android Build ==="
echo "NDK:   $ANDROID_NDK_HOME"
echo "vcpkg: $VCPKG_ROOT"
echo "slim:  $SLIM"
echo "jobs:  $JOBS"

# The largest a slim library may be, stripped: what it was when this was
# written plus 3%. 0 = not looked at.
most_bytes() {
    case "$1" in
        arm64-v8a) echo 3450000 ;;
        *) echo 0 ;;
    esac
}

if [ "$SLIM" = "ON" ]; then
    MODE_OPTIONS=(
        -DCMAKE_BUILD_TYPE=MinSizeRel
        -DSEEKSERVE_SLIM=ON
        -DVCPKG_OVERLAY_TRIPLETS="$PROJECT_DIR/triplets/slim"
    )
else
    MODE_OPTIONS=(
        -DCMAKE_BUILD_TYPE=Release
        -DVCPKG_OVERLAY_TRIPLETS="$PROJECT_DIR/triplets"
    )
fi

build_abi() {
    local ABI=$1
    local TRIPLET
    TRIPLET="$(abi_to_triplet "$ABI")"
    local BUILD_DIR="$PROJECT_DIR/build/android-$ABI"

    echo ""
    echo "--- Building for $ABI ($TRIPLET) ---"

    rm -rf "$BUILD_DIR"

    cmake -S "$PROJECT_DIR" -B "$BUILD_DIR" \
        -G Ninja \
        -DCMAKE_TOOLCHAIN_FILE="$VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake" \
        -DVCPKG_CHAINLOAD_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" \
        -DVCPKG_TARGET_TRIPLET="$TRIPLET" \
        -DVCPKG_INSTALL_OPTIONS="--clean-buildtrees-after-build;--clean-packages-after-build" \
        "${MODE_OPTIONS[@]}" \
        -DANDROID_ABI="$ABI" \
        -DANDROID_PLATFORM=android-28 \
        -DSEEKSERVE_ENABLE_WEBTORRENT="$WEBTORRENT" \
        -DSEEKSERVE_BUILD_TESTS=OFF \
        -DSEEKSERVE_BUILD_DEMO=OFF \
        -DSEEKSERVE_BUILD_CAPI=ON \
        -DSEEKSERVE_CAPI_STATIC=OFF

    cmake --build "$BUILD_DIR" -- -j "$JOBS"

    # libseekserve.so keeps its symbols, to read the crashes of an app that
    # ships the stripped one.
    local LIB="$BUILD_DIR/seekserve-capi/libseekserve.so"
    if [ ! -f "$LIB" ]; then
        echo "ERROR: $LIB not found"
        exit 1
    fi
    mkdir -p "$BUILD_DIR/stripped"
    # .comment names the compiler, not in the same words on macOS and Linux.
    "$NDK_BIN/llvm-strip" --strip-unneeded --remove-section .comment -o "$BUILD_DIR/stripped/libseekserve.so" "$LIB"
    if [ "$SLIM" = "ON" ]; then
        NDK_BIN="$NDK_BIN" "$SCRIPT_DIR/check-android-lib.sh" \
            "$BUILD_DIR/stripped/libseekserve.so" "$(most_bytes "$ABI")"
    fi
}

for ABI in "${ABIS[@]}"; do
    build_abi "$ABI"
done

# The checksum of a file but for its build id, which follows the debug symbols
# and so the folders of the machine: the rest is the same from any of them.
code_sha256() {
    local copy
    copy="$(mktemp "${TMPDIR:-/tmp}/seekserve-hash.XXXXXXXX")"
    "$NDK_BIN/llvm-objcopy" --remove-section .note.gnu.build-id "$1" "$copy"
    (sha256sum "$copy" 2> /dev/null || shasum -a 256 "$copy") | cut -d' ' -f1
    rm -f "$copy"
}

echo ""
echo "=== Android Build Complete ==="
for ABI in "${ABIS[@]}"; do
    STRIPPED="$PROJECT_DIR/build/android-$ABI/stripped/libseekserve.so"
    echo "  $ABI: $STRIPPED"
    echo "    $(wc -c < "$STRIPPED" | tr -d ' ') bytes, $(gzip -9c "$STRIPPED" | wc -c | tr -d ' ') compressed"
    echo "    code sha256 $(code_sha256 "$STRIPPED")"
done
