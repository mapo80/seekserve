#!/bin/sh
# Exercise the Linux channel with Flutter's own values and GLib event loop.
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d "${TMPDIR:-/tmp}/media-kit-linux.XXXXXX")
trap 'rm -rf "$d"' EXIT
flutter_root=${FLUTTER_ROOT:-$(dirname "$(dirname "$(readlink -f "$(command -v flutter)")")")}
engine="$flutter_root/engine/src"
test -f "$engine/flutter/shell/platform/linux/fl_value.cc" || {
  echo "Set FLUTTER_ROOT to a Flutter SDK with engine sources" >&2
  exit 1
}
for h in flutter_linux/flutter_linux gtk/gtk epoxy/egl epoxy/glx gdk/gdkwayland gdk/gdkx mpv/client mpv/render mpv/render_gl; do
  mkdir -p "$d/${h%/*}"
  touch "$d/$h.h"
done
case $("${CXX:-c++}" --version) in
  *clang*) null_warning=-Wno-null-conversion ;;
  *) null_warning=-Wno-conversion-null ;;
esac
for name in output render; do
  "${CXX:-c++}" -std=c++17 -Wall -Wextra -Werror "$null_warning" -Wno-unused-parameter \
    -DFLUTTER_LINUX_COMPILATION -I"$d" -I"$engine" -Ilinux \
    "test/linux/${name}_test.cc" $(pkg-config --cflags --libs gio-2.0) -o "$d/$name-test"
  G_DEBUG=fatal-warnings "$d/$name-test"
done
