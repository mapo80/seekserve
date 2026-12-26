#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VCPKG_DIR="${VCPKG_ROOT:-$HOME/vcpkg}"
BUILD_TYPE="${1:-debug}"

case "$BUILD_TYPE" in
    debug|slim|release|asan|tsan) ;;
    *) echo "Usage: $0 [debug|slim|release|asan|tsan]" >&2; exit 1 ;;
esac
WEBTORRENT="${SEEKSERVE_ENABLE_WEBTORRENT:-OFF}"
if [ "$BUILD_TYPE" = slim ] && [ "$WEBTORRENT" = ON ]; then
    echo "ERROR: WebTorrent requires a non-slim preset." >&2
    exit 1
fi

echo "=== SeekServe Setup ==="
echo "Project dir: $SCRIPT_DIR"
echo "Build type:  $BUILD_TYPE"
echo ""

# --- 1. System dependencies (macOS) ---
if [[ "$(uname)" == "Darwin" ]]; then
    echo "[1/6] Checking system dependencies..."
    for tool in cmake ninja git; do
        if ! command -v "$tool" &>/dev/null; then
            echo "  Installing $tool via Homebrew..."
            brew install "$tool"
        else
            echo "  $tool: OK ($(command -v "$tool"))"
        fi
    done
else
    echo "[1/6] Checking system dependencies..."
    for tool in cmake ninja git; do
        if ! command -v "$tool" &>/dev/null; then
            echo "  ERROR: $tool not found. Install it and retry."
            exit 1
        else
            echo "  $tool: OK"
        fi
    done
fi

# --- 2. vcpkg ---
echo ""
echo "[2/6] Setting up vcpkg at $VCPKG_DIR..."
if [ ! -f "$VCPKG_DIR/vcpkg" ]; then
    if [ ! -d "$VCPKG_DIR" ]; then
        echo "  Cloning vcpkg (full clone, required for baselines)..."
        git clone https://github.com/microsoft/vcpkg.git "$VCPKG_DIR"
    else
        # Ensure it's not shallow
        if git -C "$VCPKG_DIR" rev-parse --is-shallow-repository 2>/dev/null | grep -q true; then
            echo "  Unshallowing existing vcpkg clone..."
            git -C "$VCPKG_DIR" fetch --unshallow
        fi
    fi
    echo "  Bootstrapping vcpkg..."
    "$VCPKG_DIR/bootstrap-vcpkg.sh" -disableMetrics
else
    echo "  vcpkg already bootstrapped."
fi
export VCPKG_ROOT="$VCPKG_DIR"

# --- 3. Match the Android build: try_signal is the only required dependency. ---
echo ""
echo "[3/6] Initializing git submodules..."
cd "$SCRIPT_DIR"
git submodule update --init extern/libtorrent
git -C extern/libtorrent submodule update --init deps/try_signal

# --- 4. WebTorrent deps (libdatachannel) ---
echo ""
echo "[4/6] WebTorrent..."
# Off unless asked: it goes around the SOCKS5 proxy, and takes OpenSSL in the
# place of BoringSSL.
echo "  WebTorrent: $WEBTORRENT"
if [ "$WEBTORRENT" = "ON" ]; then
    git -C extern/libtorrent submodule update --init --recursive deps/libdatachannel
fi
if [ "$WEBTORRENT" = "ON" ] && [ ! -f "extern/libtorrent/deps/libdatachannel/CMakeLists.txt" ]; then
    echo "  ERROR: libdatachannel NOT found. Nested submodule init may have failed. Try:"
    echo "    git -C extern/libtorrent submodule update --init --recursive deps/libdatachannel"
    exit 1
fi

# --- 5. CMake configure ---
echo ""
echo "[5/6] CMake configure (preset: $BUILD_TYPE)..."
rm -rf "$SCRIPT_DIR/build/$BUILD_TYPE"

# Keep the preset as the source of truth. setup also builds tests in Release.
cmake --preset "$BUILD_TYPE" \
    -DCMAKE_TOOLCHAIN_FILE="$VCPKG_DIR/scripts/buildsystems/vcpkg.cmake" \
    -DSEEKSERVE_ENABLE_WEBTORRENT="$WEBTORRENT" \
    -DSEEKSERVE_BUILD_TESTS=ON

# --- 6. Build ---
echo ""
echo "[6/6] Building..."
cmake --build "$SCRIPT_DIR/build/$BUILD_TYPE" -- -j "$(sysctl -n hw.ncpu 2>/dev/null || nproc)"

echo ""
echo "=== Build complete ==="
echo "Demo:  $SCRIPT_DIR/build/$BUILD_TYPE/seekserve-demo/seekserve-demo"
echo "Tests: $SCRIPT_DIR/build/$BUILD_TYPE/tests/seekserve-unit-tests"
echo ""
echo "Usage:"
echo "  ./build/$BUILD_TYPE/seekserve-demo/seekserve-demo <torrent-file-or-magnet>"
