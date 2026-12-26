#!/usr/bin/env bash
# Sourced by media-build.sh, inside its isolated work directory.
# shellcheck shell=bash
# shellcheck disable=SC2154
set -euo pipefail

upstream=https://raw.githubusercontent.com/media-kit/libmpv-android-video-build/fe8c3ac1a91c09aa6fb1deccbc833f1bafa54768/buildscripts
fetch default.sh d5b84c3398fc673c6210f6b0559a163d5c1e1c146b1dc52eab211c3ad0ba09ce "$upstream/flavors/default.sh"
fetch dash_base_url_escape.patch 625b8c09f356fcf60850a18856736d9b96055674102177d4faf739f50bd8dd7d "$upstream/patches/ffmpeg/dash_base_url_escape.patch"
fetch hls_mp4_seek.patch a8f5445db1e2d0fec936b1b885d98fbd07d3d989b951b8b60c20a29d6f49edfd "$upstream/patches/ffmpeg/hls_mp4_seek.patch"
fetch ffmpeg-6.0.tar.xz 57be87c22d9b49c112b6d24bc67d42508660e6b718b3db89c44e47e289137082 \
    https://ffmpeg.org/releases/ffmpeg-6.0.tar.xz
fetch libxml2-2.10.3.tar.xz 5d2cc3d78bec3dbe212a9d7fa629ada25a7da928af432c93060ff5c17ee28a9c \
    https://download.gnome.org/sources/libxml2/2.10/libxml2-2.10.3.tar.xz
fetch mbedtls.tar.gz 1b899f355022e8d02c4d313196a0a16af86c5a692456fa99d302915b8cf0320a \
    https://codeload.github.com/Mbed-TLS/mbedtls/tar.gz/v3.4.0
fetch dav1d.tar.gz 88669c6113ddfda068f03bf8e864e4e6a1ea2e2480afec86d1bf91a8c600e79d \
    https://codeload.github.com/videolan/dav1d/tar.gz/1.2.0
fetch freetype.tar.gz a683f1091aee95d2deaca9292d976f87415610b8ae1ea186abeebcb08e83ab12 \
    https://codeload.github.com/freetype/freetype/tar.gz/VER-2-13-0
fetch fribidi.tar.gz 2e9e859876571f03567ac91e5ed3b5308791f31cda083408c2b60fa1fe00a39d \
    https://codeload.github.com/fribidi/fribidi/tar.gz/v1.0.12
fetch harfbuzz.tar.gz a58446480a2216b0f01f897c635e18e75faf3d40a3b8ee953ce72cf77c9118ac \
    https://codeload.github.com/harfbuzz/harfbuzz/tar.gz/7.2.0
fetch libass-0.17.1.tar.xz f0da0bbfba476c16ae3e1cfd862256d30915911f7abaa1b16ce62ee653192784 \
    https://github.com/libass/libass/releases/download/0.17.1/libass-0.17.1.tar.xz

unpack() {
    mkdir "$1"
    tar -xf "$lab/cache/$2" -C "$1" --strip-components=1
}

# Use a clean staging tree. In particular, never overwrite the reference
# FFmpeg libraries whose registration tables are checked by media-audit.py.
mkdir -p stage/include/libxml2 stage/lib/pkgconfig
cp prefix/"$abi"/lib/{libmbed*,libdav1d}.a stage/lib/
cp prefix/"$abi"/lib/pkgconfig/*.pc stage/lib/pkgconfig/
python3 - <<'PY'
from pathlib import Path
import re
for pc in Path('stage/lib/pkgconfig').glob('*.pc'):
    s = re.sub(r'-L/home/runner/\S+', '', pc.read_text())
    pc.write_text(s.replace('/usr/local', '../stage'))
PY

# Use matching public headers for upstream static Mbed TLS and dav1d.
unpack dav1d dav1d.tar.gz
unpack mbedtls mbedtls.tar.gz
cp -R dav1d/include/dav1d mbedtls/include/{mbedtls,psa} stage/include/
sed 's/@DAV1D_API_VERSION_MAJOR@/6/g; s/@DAV1D_API_VERSION_MINOR@/9/g; s/@DAV1D_API_VERSION_PATCH@/0/g' \
    stage/include/dav1d/version.h.in >stage/include/dav1d/version.h

make_tool="$(command -v gmake || command -v make)"
export PKG_CONFIG_PATH="" PKG_CONFIG_LIBDIR="$work/stage/lib/pkgconfig"
export CC="$cc" CXX="$cc++" AR=llvm-ar RANLIB=llvm-ranlib NM=llvm-nm STRIP=llvm-strip
flags='-Oz -flto=thin -ffunction-sections -fdata-sections -fPIC'

echo 'Compiling libxml2'
unpack xml libxml2-2.10.3.tar.xz
(cd xml && CFLAGS="$flags" ./configure --host="$triple" \
    --disable-shared --enable-static --with-minimum --with-threads --with-tree \
    --without-lzma --without-python && "$make_tool" -j"$jobs" libxml2.la) >xml.log 2>&1
cp xml/.libs/libxml2.a stage/lib/
cp -R xml/include/libxml stage/include/libxml2/

echo 'Compiling FFmpeg'
unpack av ffmpeg-6.0.tar.xz
# Read the exact, pinned component selection as data. Never execute the
# upstream shell script. Keep the 6 V4L2 decoders despite --disable-autodetect.
selection=()
while read -r option _; do
    case "$option" in
        --enable-*|--disable-*|--pkg-config-flags=--static) selection+=("$option") ;;
    esac
done <"$lab/cache/default.sh"
(
    cd av
    patch -p1 <"$lab/cache/dash_base_url_escape.patch"
    patch -p1 <"$lab/cache/hls_mp4_seek.patch"
    ff_flags="$flags"
    if [[ "$abi" == armeabi-v7a ]]; then ff_flags="$flags -mfpu=neon -mcpu=cortex-a8"; fi
    ./configure --disable-debug --disable-autodetect --enable-v4l2-m2m --enable-zlib \
        --enable-pic --nm=llvm-nm --strip=llvm-strip --optflags=-Oz \
        --target-os=android --enable-cross-compile --cross-prefix="$triple-" \
        --ar=llvm-ar --cc="$cc" --ranlib=llvm-ranlib --arch="${triple%%-*}" --cpu="$cpu" \
        --pkg-config=pkg-config --extra-ldflags="-L../stage/lib" \
        --extra-cflags="-I../stage/include $ff_flags" "${selection[@]}"
    "$make_tool" -j"$jobs"
) >ffmpeg.log 2>&1
for d in libav{util,codec,format,filter} libsw{resample,scale}; do
    cp "av/$d/$d.a" stage/lib/
    mkdir -p "stage/include/$d"
    cp av/"$d"/*.h "stage/include/$d/"
done

# Use an absolute, space-free prefix for libtool and pkg-config, even for
# checkouts under a directory like "My Projects". Only a symlink lives there.
scratch="$(mktemp -d "${TMPDIR:-/tmp}/seekserve-fonts.XXXXXXXX")"
trap 'rm -f "$scratch/stage"; rmdir "$scratch"' EXIT
mkdir fonts
ln -s "$work/fonts" "$scratch/stage"
export PKG_CONFIG_LIBDIR="$scratch/stage/lib/pkgconfig"
font_library() {
    local src=$1
    shift
    echo "Compiling $src"
    unpack "$src" "$src.tar.gz"
    env -u CC -u CXX python3 -m mesonbuild.mesonmain setup "$src-build" "$src" \
        --prefix "$scratch/stage" --libdir lib --cross-file cross.txt --default-library static \
        -Db_lto=true -Db_lto_mode=thin "$@" >"$src.log" 2>&1
    ninja -C "$src-build" -j"$jobs" install >>"$src.log" 2>&1
}
font_library freetype -Dzlib=system -Dpng=disabled -Dbzip2=disabled -Dbrotli=disabled -Dharfbuzz=disabled
font_library fribidi -Dtests=false -Ddocs=false -Dbin=false
font_library harfbuzz -Dtests=disabled -Ddocs=disabled -Dutilities=disabled -Dfreetype=enabled
echo 'Compiling libass'
unpack ass libass-0.17.1.tar.xz
(cd ass && CFLAGS="$flags" ./configure --host="$triple" --prefix="$scratch/stage" \
    --with-pic --disable-asm --enable-static --disable-shared --disable-require-system-font-provider \
    && "$make_tool" -j"$jobs" install) >libass.log 2>&1
cp fonts/lib/{libfreetype,libfribidi,libharfbuzz,libass}.a stage/lib/
cp -R fonts/include/ass stage/include/
