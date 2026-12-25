#!/usr/bin/env bash
# The tools of the Android build, the same on every machine: this NDK and this
# vcpkg, downloaded when they are not there. Nothing is installed outside
# SEEKSERVE_TOOLCHAIN_DIR (build/toolchain by default).
#
#   ./scripts/android-toolchain.sh          # prepares them and says where
#   source scripts/android-toolchain.sh     # from bash: sets ANDROID_NDK_HOME, VCPKG_ROOT
#
# What is already on the machine is used if it is the right one:
#   NDK    ANDROID_NDK_HOME, then the SDK's folders
#   vcpkg  VCPKG_ROOT, then ~/vcpkg
if [ -z "${BASH_VERSION:-}" ]; then
    # zsh, the shell of macOS, does not say where a sourced file is.
    echo "ERROR: source this from bash, or run ./scripts/android-toolchain.sh" >&2
    return 1 2> /dev/null || exit 1
fi
set -euo pipefail

NDK_REVISION=28.2.13676358
NDK_RELEASE=r28c
# From Google's repository2-3.xml.
NDK_SHA1_LINUX=a7b54a5de87fecd125a17d54f73c446199e72a64
NDK_SHA1_DARWIN=fc20a6bf15a30fb3428c9b60a7308793a362dc6d

_project="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
_toolchain="${SEEKSERVE_TOOLCHAIN_DIR:-$_project/build/toolchain}"
# The versions of the dependencies: the same commit vcpkg.json takes them from.
VCPKG_BASELINE="$(sed -nE 's/.*"builtin-baseline": *"([0-9a-f]+)".*/\1/p' "$_project/vcpkg.json")"

export CURL_HOME="$_project/scripts/curl"
# git too waits for ever on a connection that went quiet.
export GIT_HTTP_LOW_SPEED_LIMIT=20000 GIT_HTTP_LOW_SPEED_TIME=20

# Runs a command until it works, five times at most, each for ten minutes at
# most where there is `timeout` (macOS has none).
_retry() {
    local n limit=()
    command -v timeout > /dev/null && limit=(timeout 600)
    for n in 1 2 3 4 5; do
        ${limit[@]+"${limit[@]}"} "$@" && return
        echo "  failed ($n of 5): $*" >&2
        sleep $((n * 3))
    done
    return 1
}

_need_tools() {
    local missing=() tool
    for tool in cmake ninja git curl zip unzip tar make perl pkg-config; do
        command -v "$tool" > /dev/null || missing+=("$tool")
    done
    command -v cc > /dev/null || missing+=("a C compiler (cc)")
    [ ${#missing[@]} -eq 0 ] && return
    echo "ERROR: missing: ${missing[*]}" >&2
    echo "  Debian, Ubuntu: apt-get install build-essential cmake ninja-build git curl zip unzip tar perl pkg-config ca-certificates" >&2
    echo "  macOS:          xcode-select --install; brew install cmake ninja pkg-config" >&2
    return 1
}

_is_our_ndk() {
    [ -n "$1" ] && grep -qs "^Pkg.Revision *= *$NDK_REVISION\$" "$1/source.properties"
}

_find_ndk() {
    local dir
    for dir in "${ANDROID_NDK_HOME:-}" \
               "${ANDROID_HOME:-/nonexistent}/ndk/$NDK_REVISION" \
               "$HOME/Library/Android/sdk/ndk/$NDK_REVISION" \
               "$HOME/Android/Sdk/ndk/$NDK_REVISION" \
               "$_toolchain/android-ndk-$NDK_RELEASE"; do
        if _is_our_ndk "$dir"; then echo "$dir"; return; fi
    done
}

_download_ndk() {
    local host sha1 zip="$_toolchain/ndk.zip" found
    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64) host=linux; sha1=$NDK_SHA1_LINUX ;;
        Darwin-*)     host=darwin; sha1=$NDK_SHA1_DARWIN ;;
        *) echo "ERROR: Google has no NDK for $(uname -s) on $(uname -m): use an x86_64 machine or container (docker/android.Dockerfile)" >&2
           return 1 ;;
    esac
    echo "Downloading the NDK $NDK_RELEASE ($host)..." >&2
    mkdir -p "$_toolchain"
    curl -fL --no-progress-meter -C - -o "$zip" "https://dl.google.com/android/repository/android-ndk-$NDK_RELEASE-$host.zip" >&2
    found="$( (sha1sum "$zip" 2> /dev/null || shasum -a 1 "$zip") | cut -d' ' -f1)"
    if [ "$found" != "$sha1" ]; then
        rm -f "$zip"
        echo "ERROR: the NDK downloaded is not the one expected ($found)" >&2
        return 1
    fi
    unzip -q -o "$zip" -d "$_toolchain"
    rm -f "$zip"
}

_has_baseline() {
    [ -x "$1/bootstrap-vcpkg.sh" ] && git -C "$1" cat-file -e "$VCPKG_BASELINE^{commit}" 2> /dev/null
}

_prepare_vcpkg() {
    local dir
    for dir in "${VCPKG_ROOT:-}" "$HOME/vcpkg" "$_toolchain/vcpkg"; do
        if [ -n "$dir" ] && _has_baseline "$dir"; then VCPKG_ROOT="$dir"; break; fi
        dir=""
    done
    if [ -z "$dir" ]; then
        VCPKG_ROOT="$_toolchain/vcpkg"
        echo "Cloning vcpkg at ${VCPKG_BASELINE:0:10}..." >&2
        rm -rf "$VCPKG_ROOT"
        # That commit alone, not hundreds of MB of history. vcpkg looks at a few
        # older versions of its ports too: with --filter git gets each of them
        # when it is asked.
        git init --quiet "$VCPKG_ROOT"
        git -C "$VCPKG_ROOT" remote add origin https://github.com/microsoft/vcpkg.git
        # One thread: under the emulation of x86_64 git may stop on more.
        _retry git -C "$VCPKG_ROOT" -c pack.threads=1 fetch --quiet --depth 1 --filter=blob:none origin "$VCPKG_BASELINE"
        git -C "$VCPKG_ROOT" checkout --quiet FETCH_HEAD
    fi
    [ -x "$VCPKG_ROOT/vcpkg" ] || _retry "$VCPKG_ROOT/bootstrap-vcpkg.sh" -disableMetrics >&2
}

_need_tools
if [ -n "${ANDROID_NDK_HOME:-}" ] && ! _is_our_ndk "$ANDROID_NDK_HOME"; then
    echo "ANDROID_NDK_HOME is not the NDK $NDK_REVISION: not used" >&2
fi
_ndk="$(_find_ndk)"
if [ -z "$_ndk" ]; then
    _download_ndk
    _ndk="$(_find_ndk)"
fi
_prepare_vcpkg

export ANDROID_NDK_HOME="$_ndk" VCPKG_ROOT
export VCPKG_DISABLE_METRICS=1
NDK_BIN="$(echo "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin)"

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "NDK:   $ANDROID_NDK_HOME"
    echo "vcpkg: $VCPKG_ROOT"
fi
