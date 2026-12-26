#!/usr/bin/env bash
# Run after media-build.sh, passing the printed working directory.
set -euo pipefail
audit="$(cd "$(dirname "$0")" && pwd)/media-audit.py"
cd "${1:?pass the work directory printed by media-build.sh}"
reference=(lib/*/libmpv.so)
abi="${reference[0]#lib/}"
abi="${abi%/*}"
jar="$abi.jar"
if [[ "$abi" == arm64-v8a ]]; then jar=media.jar; fi
test -f "candidate/$abi/libmpv.so"
test -f candidate/unstripped/libmpv.so
test -f "prefix/$abi/lib/libmpv.so"
grep -Fq 'es && ctx_flags ? EGL_CONTEXT_FLAGS_KHR' mpv/video/out/opengl/egl_helpers.c
python3 - "$abi" <<'PY'
from pathlib import Path
import sys
binary = Path('candidate', sys.argv[1], 'libmpv.so').read_bytes()
version = Path('mpv/VERSION').read_bytes().strip()
if b'mpv ' + version not in binary:
    raise SystemExit('mpv version contaminated by another checkout')
if bytes(Path.cwd()) in binary:
    raise SystemExit('libmpv embeds a local build path')
PY
check() {
    python3 "$audit" "lib/$abi" "$1" "prefix/$abi/lib"
}
expect_failure() {
    if check "$1" >"$2" 2>&1 || ! grep -Fq "$3" "$2"; then
        cat "$2" >&2
        exit 1
    fi
    echo "Expected failure: $3"
}
mkdir -p "control/$abi" control/unstripped
cp "lib/$abi/"*.so "control/$abi"/
cp "prefix/$abi/lib/libmpv.so" control/unstripped/
expect_failure "control/$abi" original.log 'no reduction'

# The size alone would pass. The component manifest must describe the
# actual release file, even when the baseline and candidate expose mpv_*.
cp "candidate/$abi"/*.so "control/$abi"/
cp candidate/unstripped/libmediakitandroidhelper.so control/unstripped/
expect_failure "control/$abi" mismatch.log 'Stripped binary does not match'
check "candidate/$abi"

# Run the actual build entry point with damaged local copies. Neither
# negative control may write anything to the APK staging directory.
repo="$(cd "$(dirname "$audit")/.." && pwd)"
python3 -B "$repo/scripts/media-symbols-test.py"
sandbox="$(mktemp -d "$PWD/check cache.XXXXXXXX")"
trap 'rm -rf "$sandbox"' EXIT
lab="$sandbox/build/media-lab"
mkdir -p "$sandbox/scripts" "$lab/cache" "$lab/compiled"
cp "$repo"/scripts/media-{build,codecs}.sh "$repo/scripts/media-symbols.py" "$audit" "$sandbox/scripts/"
ln -s "$repo/external" "$sandbox/external"
reject_cache() {
    if bash "$sandbox/scripts/media-build.sh" "$abi" "$sandbox/apk" >"$1" 2>&1 ||
        [[ -d "$sandbox/apk" ]] || ! grep -Fq "$2" "$1"; then
        cat "$1" >&2
        exit 1
    fi
    echo "Expected failure: $2"
}
# Zero means unlimited parallelism to Ninja, which can overload a build Mac.
SEEKSERVE_JOBS=0 reject_cache invalid-jobs.log 'SEEKSERVE_JOBS must be a positive integer'
printf 'damaged\n' >"$lab/cache/$jar"
reject_cache damaged-source.log 'SHA256 mismatch'
rm "$lab/cache/$jar"
for name in "$jar" "${abi%-v8a}-symbols.bin" mpv.tar.gz java-vm.patch meson.whl; do
    ln -s "$repo/build/media-lab/cache/$name" "$lab/cache/$name"
done
# This is a private copy. The working Gradle cache remains intact.
python3 - "$sandbox" "$abi" <<'PY'
import hashlib, platform, sys
from pathlib import Path
root = Path(sys.argv[1])
digest = hashlib.sha256()
for path in ('scripts/media-build.sh', 'scripts/media-codecs.sh', 'scripts/media-symbols.py',
             'external/media_kit/patches/0001-android-egl.patch'):
    digest.update((root / path).read_bytes())
host = platform.system().lower() + '-x86_64'
cache = root / 'build/media-lab/compiled' / (host + '-' + sys.argv[2] + '-' + digest.hexdigest())
cache.mkdir()
payload = Path('candidate/unstripped/libmpv.so').read_bytes()
(cache / 'sha256').write_text(hashlib.sha256(payload).hexdigest())
(cache / 'libmpv.so').write_bytes(payload[:-1])
PY
reject_cache damaged-player.log 'Invalid local build cache'

# Repair only the private cache and prove a cache hit stages the exact same
# binaries from a checkout path containing spaces, for the selected ABI.
compiled=("$lab"/compiled/*/libmpv.so)
cp candidate/unstripped/libmpv.so "${compiled[0]}"
bash "$sandbox/scripts/media-build.sh" "$abi" "$sandbox/apk" >cached-build.log 2>&1 || {
    cat cached-build.log >&2
    exit 1
}
grep -Fq "Reusing local $abi player" cached-build.log
for lib in libmpv.so libmediakitandroidhelper.so; do
    cmp "candidate/$abi/$lib" "$sandbox/apk/$lib"
done
echo "Verified byte-identical $abi cache staging"
cached_work="$(sed -n 's/^Working directory: //p' cached-build.log)"
test -s "$cached_work/audit.txt"
if [[ "$(ls -A "$cached_work")" != audit.txt ]]; then
    echo "Unexpected duplicates after cache staging" >&2
    du -sk "$cached_work"/* "$cached_work" >&2
    exit 1
fi
echo "Verified warm staging retains only the audit"
