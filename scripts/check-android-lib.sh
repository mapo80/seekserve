#!/usr/bin/env bash
# Whether a slim libseekserve.so is what it must be: it shows the C API and
# nothing else, loads on the devices with 16 KB pages, asks the system only
# for its own libraries, has no WebRTC, no path of the machine that built it,
# and has not grown.
#
#   ./scripts/check-android-lib.sh <stripped libseekserve.so> [largest size in bytes]
set -euo pipefail

lib=$1
most=${2:-0}
project="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
bin="${NDK_BIN:?source scripts/android-toolchain.sh first}"
failed=0
bad() { echo "  FAILED: $*" >&2; failed=1; }

wanted="$(grep -oE '\bss_[a-z_]+\(' "$project/seekserve-capi/include/seekserve_c.h" | tr -d '(' | sort -u)"
shown="$("$bin/llvm-nm" -D --defined-only "$lib" | awk '{print $3}' | sort -u)"
[ "$wanted" = "$shown" ] || bad "exports differ from seekserve_c.h: $(diff <(echo "$wanted") <(echo "$shown") | grep '^[<>]' | head -5 | tr '\n' ' ')"

"$bin/llvm-readelf" -lW "$lib" | awk '$1 == "LOAD" {print $NF}' | while read -r align; do
    [ $((align)) -ge 16384 ] || exit 1
done || bad "a segment is not aligned to 16 KB"

others="$("$bin/llvm-readelf" -d "$lib" | sed -nE 's/.*NEEDED.*\[(.*)\]/\1/p' | grep -vE '^lib(c|m|dl|log)\.so$' || true)"
[ -z "$others" ] || bad "needs $others"

text="$("$bin/llvm-strings" -n 8 "$lib")"
# (libtorrent's settings name a STUN server in any case.)
grep -qiE 'usrsctp|libdatachannel|libjuice' <<< "$text" && bad "WebRTC is in it"
grep -qF -e "$HOME/" -e "$project" <<< "$text" && bad "a path of this machine is in it"

size="$(wc -c < "$lib" | tr -d ' ')"
if [ "$most" -gt 0 ] && [ "$size" -gt "$most" ]; then
    bad "$size bytes, more than $most: say why and raise the limit in build-android.sh, or find what came in"
fi

[ "$failed" -eq 0 ] && echo "  checks: $(wc -l <<< "$shown" | tr -d ' ') functions, 16 KB pages, $size bytes"
exit "$failed"
