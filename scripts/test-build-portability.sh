#!/usr/bin/env bash
# Offline smoke tests. Real CMake presets, no compiler, git checkout or download.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/seekserve-portable.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/Seek Serve"
export HOME="$tmp/other user" VCPKG_ROOT="$tmp/custom vcpkg" PATH="$tmp/bin:$PATH"
export ANDROID_HOME="$tmp/Android SDK" ANDROID_NDK_HOME="$tmp/old NDK"
export SEEKSERVE_TOOLCHAIN_DIR="$tmp/toolchain"
unset SEEKSERVE_ENABLE_WEBTORRENT
mkdir -p "$repo/extern/libtorrent" "$repo/scripts" "$tmp/bin"
cp "$root"/{CMakePresets.json,setup.sh,vcpkg.json} "$repo/"
cp "$root/scripts/android-toolchain.sh" "$repo/scripts/"
cp "$root/scripts/vcpkg-toolchain.cmake" "$repo/scripts/"
cp "$root/cmake/slim.cmake" "$repo/"
cat > "$repo/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.21)
project(Probe NONE)
set(options "${SEEKSERVE_ENABLE_WEBTORRENT};${SEEKSERVE_BUILD_DEMO};${SEEKSERVE_BUILD_TESTS};${SEEKSERVE_BUILD_CAPI}")
file(WRITE "${CMAKE_BINARY_DIR}/probe" "${ORIGIN}:${SEEKSERVE_SLIM}")
if(SEEKSERVE_SLIM)
    include(slim.cmake)
    get_directory_property(link_options LINK_OPTIONS)
    file(WRITE "${CMAKE_BINARY_DIR}/link-options" "${link_options}")
endif()
CMAKE
for dir in "$VCPKG_ROOT" "$HOME/vcpkg"; do
    mkdir -p "$dir/scripts/buildsystems"
    echo "set(ORIGIN \"$dir\")" > "$dir/scripts/buildsystems/vcpkg.cmake"
    touch "$dir/vcpkg" "$dir/bootstrap-vcpkg.sh"
    chmod +x "$dir/vcpkg" "$dir/bootstrap-vcpkg.sh"
done
cat > "$tmp/bin/git" <<'MOCK'
#!/bin/sh
echo "$*" >> "$HOME/git.log"
MOCK
printf '#!/bin/sh\nexit 1\n' > "$tmp/bin/curl"
cp "$tmp/bin/curl" "$tmp/bin/brew"
cat > "$tmp/bin/uname" <<'MOCK'
#!/bin/sh
case "$1" in
    -m) echo "$ARCH" ;;
    *) echo "${HOST_OS:-Darwin}" ;;
esac
MOCK
chmod +x "$tmp/bin/"*
export ARCH=arm64 HOST_OS=Darwin

failed=0
check() {
    local name=$1
    shift
    if "$@"; then echo "PASS $name"; else echo "FAIL $name"; failed=1; fi
}
cd "$repo"
cmake --preset slim >/dev/null
check preset_custom_root grep -Fxq "$VCPKG_ROOT:ON" build/slim/probe
(unset VCPKG_ROOT; cmake --preset debug >/dev/null)
check preset_default_root grep -Fxq "$HOME/vcpkg:" build/debug/probe

# These are NDK LTO passes. Keep them out of desktop and Debug builds.
cmake --preset slim -B "build/android slim" -DANDROID=ON -DANDROID_PLATFORM_LEVEL=28 \
    -DCMAKE_BUILD_TYPE=MinSizeRel >/dev/null
cmake --preset slim -B "build/android debug" -DANDROID=ON >/dev/null
for flag in -flto -enable-merge-functions -machine-outliner-reruns=4 -outliner-benefit-threshold=48; do
    check "android_slim_$flag" grep -Fq -- "$flag" "build/android slim/link-options"
done
if grep -Eq -- 'merge-functions|outliner|flto' "build/android debug/link-options" build/slim/link-options; then
    echo "FAIL debug_link_options"; failed=1
else
    echo "PASS debug_link_options"
fi
cd "$tmp"
bash "$repo/setup.sh" slim >/dev/null
check setup_slim grep -Fxq "$VCPKG_ROOT:ON" "$repo/build/slim/probe"
check slim_only_try_signal grep -q 'submodule update --init deps/try_signal$' "$HOME/git.log"
if grep -Eq -- '--recursive|--force' "$HOME/git.log"; then
    echo "FAIL slim_submodule_scope"; failed=1
else
    echo "PASS slim_submodule_scope"
fi
mkdir -p "$repo/extern/libtorrent/deps/libdatachannel"
touch "$repo/extern/libtorrent/deps/libdatachannel/CMakeLists.txt"
SEEKSERVE_ENABLE_WEBTORRENT=ON bash "$repo/setup.sh" debug >/dev/null
check webtorrent_dependencies grep -q -- '--recursive deps/libdatachannel$' "$HOME/git.log"
mkdir -p "$repo/build/typo"
touch "$repo/build/typo/keep"
if bash "$repo/setup.sh" typo >/dev/null 2>&1; then
    echo "FAIL setup_unknown_preset"; failed=1
else
    echo "PASS setup_unknown_preset"
fi
check setup_preserves_files test -f "$repo/build/typo/keep"

revision=28.2.13676358
sdk="$ANDROID_HOME/ndk/$revision"
fake_ndk() {
    local bin="$1/toolchains/llvm/prebuilt/$2/bin"
    mkdir -p "$bin" "$1/build/cmake"
    echo "Pkg.Revision = $revision" > "$1/source.properties"
    touch "$1/build/cmake/android.toolchain.cmake" "$bin"/{clang,llvm-strip,llvm-nm,llvm-readelf,llvm-objcopy,llvm-strings}
    chmod +x "$bin/"*
}
linux_ndk="$ANDROID_NDK_HOME"
fake_ndk "$linux_ndk" linux-x86_64
fake_ndk "$sdk" darwin-x86_64
fake_ndk "$sdk" linux-x86_64
for ARCH in arm64 x86_64; do
    selected="$(source "$repo/scripts/android-toolchain.sh"; echo "$NDK_BIN")"
    check "darwin_$ARCH" test "$selected" = "$sdk/toolchains/llvm/prebuilt/darwin-x86_64/bin"
done
HOST_OS=Linux
selected="$(source "$repo/scripts/android-toolchain.sh"; echo "$NDK_BIN")"
check linux_x86_64 test "$selected" = "$linux_ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"

# Reject the whole request before installing tools or compiling a valid first
# ABI. A caller must never mistake an incomplete packaging run for success.
cp "$root/scripts/build-android.sh" "$repo/scripts/"
printf '%s\n' 'echo "entered toolchain" >&2' 'exit 44' > "$repo/scripts/android-toolchain.sh"
abi_request() {
    local outcome=0
    SEEKSERVE_ANDROID_ABIS="$1" bash "$repo/scripts/build-android.sh" > "$tmp/build.log" 2>&1 || outcome=$?
    test "$outcome" = "$2"
}
check reject_32_bit_before_download abi_request 'arm64-v8a armeabi-v7a' 1
check reject_unknown_before_download abi_request 'x64' 1
check reject_whitespace_only abi_request '    ' 1
check arm64_by_default abi_request '' 44
check both_64_bit_targets abi_request 'arm64-v8a x86_64' 44
exit "$failed"
