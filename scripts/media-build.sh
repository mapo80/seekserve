#!/usr/bin/env bash
# Android player build. Called by Gradle with an ABI and an absolute output directory.
set -euo pipefail

# Same build budget as scripts/build-android.sh. Zero would allow unlimited jobs.
jobs="${SEEKSERVE_JOBS:-2}"
if [[ ! "$jobs" =~ ^[1-9][0-9]*$ ]]; then
    echo "SEEKSERVE_JOBS must be a positive integer" >&2
    exit 1
fi

abi="${1:-arm64-v8a}"
dest="${2:-}"
case "$abi" in
    arm64-v8a)
        cc=aarch64-linux-android28-clang
        triple=aarch64-linux-android
        cpu=armv8-a
        jar=media.jar
        digest=4363dfa5d3d415b91c1f16f6fb90c3fe59a77dfd3f9b824d2b24b492d6b09df9 ;;
    armeabi-v7a)
        cc=armv7a-linux-androideabi28-clang
        triple=arm-linux-androideabi
        cpu=armv7-a
        jar="$abi.jar"
        digest=8ead114fc5a43348d89dc0eb8f41823e549b15115c29f73ee26973f973620995 ;;
    x86_64)
        cc=x86_64-linux-android28-clang
        triple=x86_64-linux-android
        cpu=generic
        jar="$abi.jar"
        digest=90268cd15f0766e07fb8e427388c621161177c9eb343c544f327bd63232bb236 ;;
    *) echo "Unsupported ABI $abi" >&2; exit 1 ;;
esac
root="$(cd "$(dirname "$0")/.." && pwd)"
lab="$root/build/media-lab"
mkdir -p "$lab/cache"
case "$(uname -s)" in
    Darwin) host=darwin-x86_64 ;;
    Linux) host=linux-x86_64 ;;
    *) echo "Use a Mac or Linux x86_64 host" >&2; exit 1 ;;
esac
revision=28.2.13676358
bin=
for ndk in "${ANDROID_NDK_HOME:-}" "${ANDROID_HOME:-}/ndk/$revision" \
           "$HOME/Library/Android/sdk/ndk/$revision" "$HOME/Android/Sdk/ndk/$revision" \
           "${SEEKSERVE_TOOLCHAIN_DIR:-$root/build/toolchain}/android-ndk-r28c"; do
    if grep -qs "^Pkg.Revision *= *$revision\$" "$ndk/source.properties"; then
        bin="$ndk/toolchains/llvm/prebuilt/$host/bin"
        break
    fi
done
if [[ ! -x "$bin/$cc" ]]; then
    echo "Install NDK $revision or run scripts/android-toolchain.sh" >&2
    exit 1
fi
export PATH="$bin:$PATH" LC_ALL=C SOURCE_DATE_EPOCH=1759590720
for tool in curl python3 unzip tar patch ninja pkg-config; do command -v "$tool" >/dev/null; done
work="$(mktemp -d "$lab/build.XXXXXXXX")"
echo "Working directory: $work"
cd "$work"
mkdir -p "candidate/$abi" candidate/unstripped

sha256() {
    python3 - "$@" <<'PY'
import hashlib, sys
digest = hashlib.sha256()
for path in sys.argv[1:]:
    with open(path, 'rb') as f:
        for block in iter(lambda: f.read(1024 * 1024), b''):
            digest.update(block)
print(digest.hexdigest())
PY
}

# Only archives of libraries, headers and tools. Refuse unexpected revisions.
fetch() {
    local file="$lab/cache/$1" hash=$2 url=$3
    if [[ ! -f "$file" ]]; then
        curl --fail --location --silent --show-error --retry 3 --max-time 600 \
            -o "$work/$1" "$url"
        file="$work/$1"
    fi
    if [[ "$(sha256 "$file")" != "$hash" ]]; then
        echo "SHA256 mismatch for $file" >&2
        exit 1
    fi
    if [[ "$file" != "$lab/cache/$1" ]]; then mv "$file" "$lab/cache/$1"; fi
}
release=https://github.com/media-kit/libmpv-android-video-build/releases/download/v1.1.7
echo '{ global: Java_*; JNI_*; MediaKitAndroidHelper*; local: *; };' >helper.map
link="--threads=$jobs,--gc-sections,--icf=safe,--pack-dyn-relocs=android+relr,--use-android-relr-tags,-z,max-page-size=16384"
"$cc" -std=c11 -shared -fPIC -Oz -Wall -Wextra -Werror \
    -flto=thin -fvisibility=hidden -ffunction-sections -fdata-sections \
    "-Wl,--version-script=helper.map,$link,-soname,libmediakitandroidhelper.so,--no-undefined" \
    "$root/external/media_kit/media_kit_libs_android_video/android/src/main/cpp/helper.c" \
    -o candidate/unstripped/libmediakitandroidhelper.so

publish() {
    for file in candidate/unstripped/*.so; do
        llvm-strip --strip-all "$file" -o "candidate/$abi/${file##*/}"
    done
    python3 "$root/scripts/media-audit.py" "lib/$abi" "candidate/$abi" "prefix/$abi/lib" | tee audit.txt
    if [[ -n "$dest" ]]; then
        mkdir -p "$dest"
        cp "candidate/$abi/"*.so "$dest/"
    fi
    echo "Verified: ${dest:-$work/candidate/$abi}"
}

# The local player cache is separate from the verified source downloads.
# Build keys include every pinned input hash, the NDK revision and the EGL fix.
# Strip and audit the result again on every use. The helper is always rebuilt.
recipe="$(sha256 "$root/scripts/media-build.sh" "$root/scripts/media-codecs.sh" \
    "$root/scripts/media-symbols.py" "$root/external/media_kit/patches/0001-android-egl.patch")"
compiled="$lab/compiled/$host-$abi-$recipe"
if [[ -f "$compiled/libmpv.so" ]]; then
    cp "$compiled/libmpv.so" candidate/unstripped/
    if [[ "$(sha256 candidate/unstripped/libmpv.so)" != "$(cat "$compiled/sha256")" ]]; then
        echo "Invalid local build cache. Remove $compiled to rebuild." >&2
        exit 1
    fi
    echo "Reusing local $abi player"
fi

fetch "$jar" "$digest" "$release/default-$abi.jar"
python3 "$root/scripts/media-symbols.py" "$release/debug-symbols-default.zip" \
    "$lab/cache/${abi%-v8a}-symbols.bin" "$abi"
fetch mpv.tar.gz 678889728708141e97d283b2a7ef9953aa3102127a4c2aacefaf1adcb211915d \
    https://codeload.github.com/mpv-player/mpv/tar.gz/78d43740f52db817d98bcf24fb30a76ab6fa13ff
fetch java-vm.patch 7184d1b1d52c2877b623fad23ad5cacf0e528311c15f64376fcf68de44602259 \
    https://raw.githubusercontent.com/media-kit/libmpv-android-video-build/fe8c3ac1a91c09aa6fb1deccbc833f1bafa54768/buildscripts/patches/mpv/mpv_lavc_set_java_vm.patch
fetch meson.whl 77706e2368a00d789c097632ccf4fc39251fba56d03e1e1b262559a3c7a08f5b \
    https://files.pythonhosted.org/packages/55/a6/47b9353c331318a13eb050887eacfd61eb075746285f9baf7ef7de6ae235/meson-1.5.2-py3-none-any.whl

unzip -q "$lab/cache/$jar" "lib/$abi/*"
# Standalone builds retain the patched source for media-test.sh, even on a hit.
# Gradle needs only the audited pair when the compiled player already exists.
if [[ ! -f candidate/unstripped/libmpv.so || -z "$dest" ]]; then
    mkdir mpv
    tar -xf "$lab/cache/mpv.tar.gz" -C mpv --strip-components=1
    (cd mpv && patch -p1 < "$lab/cache/java-vm.patch" &&
        patch -p1 < "$root/external/media_kit/patches/0001-android-egl.patch")
fi
if [[ -f candidate/unstripped/libmpv.so ]]; then
    publish
    if [[ -n "$dest" ]]; then
        # The cold build retains all source and relinking materials. Only
        # remove our new staging copies after both libraries were delivered.
        rm -rf "${work:?}"/{candidate,lib,prefix,helper.map}
    fi
    exit 0
fi
unzip -q "$lab/cache/meson.whl" -d tools
# Meson's git describe must never pick up the parent SeekServe repository.
export PYTHONPATH="$work/tools" GIT_CEILING_DIRECTORIES="$work"
echo '{ global: mpv_*; av_jni_*; Java_*; JNI_*; local: *; };' >mpv.map
if [[ "$abi" == x86_64 ]] && ! command -v nasm >/dev/null; then
    echo "Install nasm for FFmpeg x86_64 assembly" >&2
    exit 1
fi
cat >cross.txt <<EOF
[built-in options]
buildtype = 'release'
wrap_mode = 'nodownload'
c_args = ['-Oz', '-ffunction-sections', '-fdata-sections']
cpp_args = ['-Oz', '-ffunction-sections', '-fdata-sections']
[binaries]
c = '$cc'
cpp = '$cc++'
ar = 'llvm-ar'
nm = 'llvm-nm'
strip = 'llvm-strip'
pkg-config = 'pkg-config'
[host_machine]
system = 'android'
cpu_family = '${triple%%-*}'
cpu = '${cc%%-*}'
endian = 'little'
EOF
(
    # shellcheck source=./scripts/media-codecs.sh
    source "$root/scripts/media-codecs.sh"
)
# Cross-compilation environment changes were intentionally scoped to the subshell.
# shellcheck disable=SC2031
export PKG_CONFIG_LIBDIR="$work/stage/lib/pkgconfig" PKG_CONFIG_PATH=""
python3 - <<'PYCODE'
from pathlib import Path
stage = Path('stage').resolve()
for pc in stage.glob('lib/pkgconfig/*.pc'):
    pc.write_text(pc.read_text().replace('../stage', str(stage).replace(' ', r'\ ')))
PYCODE
echo 'Compiling mpv'
cat >link.txt <<EOF
[built-in options]
c_link_args = ['-Wl,--version-script=$work/mpv.map,$link']
EOF
python3 -m mesonbuild.mesonmain setup out mpv --cross-file cross.txt --cross-file link.txt \
    --prefer-static --default-library shared -Dgpl=false -Dlibmpv=true -Dlua=disabled \
    -Dcplayer=false -Diconv=disabled -Dvulkan=disabled -Dlibplacebo=disabled \
    -Dmanpage-build=disabled -Db_lto=true -Db_lto_mode=thin -Db_lundef=true >configure.log 2>&1 || {
    tail -30 configure.log >&2
    exit 1
}
ninja -C out -j"$jobs" >ninja.log 2>&1 || { tail -30 ninja.log >&2; exit 1; }
cp -L out/libmpv.so candidate/unstripped/
publish

# Only complete, audited builds can be reused by a second app or a clean Gradle run.
mkdir -p "$lab/compiled" player
cp candidate/unstripped/libmpv.so player/
sha256 player/libmpv.so >player/sha256
python3 - "$compiled" <<'PY'
import errno, os, sys
try:
    os.rename('player', sys.argv[1])
except OSError as e:
    if e.errno not in (errno.ENOTEMPTY, errno.EEXIST):
        raise
PY
