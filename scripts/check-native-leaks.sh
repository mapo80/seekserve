#!/usr/bin/env bash
# Offline macOS probe. Use a regular build, not a sanitizer runtime.
# ./scripts/check-native-leaks.sh build/slim
set -euo pipefail

if [[ "$(uname -s)" != Darwin || ! -x /usr/bin/leaks ]]; then
    echo "This check needs macOS /usr/bin/leaks." >&2
    exit 1
fi
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build="$(cd "${1:-$root/build/slim}" && pwd)"
# Like test-offline.sh, write fixtures on the host's temporary volume.
# Contention in a concurrent build tree can stall the disk reader itself.
out="$(mktemp -d "${TMPDIR:-/tmp}/seekserve-leaks.XXXXXX")"
echo "Leak reports: $out"
cd "$out"
export TMPDIR="$out/"

probe() {
    local name=$1 suite=$2 repeat=$3 filter=$4 log="$1.log" result=0 passed
    local -a tests
    IFS=: read -r -a tests <<< "$filter"
    local count=${#tests[@]}
    # leaks can succeed while the child reports a gtest failure or runs
    # zero tests. Require every requested test in every iteration as well.
    /usr/bin/leaks --noContent --atExit -- "$build/tests/seekserve-$suite-tests" \
        --gtest_color=no --gtest_filter="$filter" --gtest_repeat="$repeat" >"$log" 2>&1 || result=$?
    passed=$(grep -Ec "^\\[  PASSED  \\] $count tests?\\.$" "$log" || true)
    if [[ $result != 0 || $passed != "$repeat" ]] ||
       ! grep -Eq '^Process [0-9]+: 0 leaks for 0 total leaked bytes\.' "$log"; then
        echo "FAILED $name ($passed/$repeat iterations). See $out/$log" >&2
        grep -E 'FAILED|total leaked bytes|ROOT LEAK' "$log" >&2 || true
        return 1
    fi
    echo "PASS $name ($repeat × $count tests)"
    grep -E 'Physical footprint|total leaked bytes' "$log"
}

# Keep filters explicit. Some other tests can start public discovery.
probe capi capi 10 \
    'CApiTest.CreateAndDestroyEngine:CApiTest.AFileShareOpensAFileOfTheSavePathOnly'
probe ranges integration 10 \
    'HttpRangeServerWaitTest.StopEndsAWaitingResponse:HttpRangeServerWaitTest.FreshRangesAfterFourCancelledReads:PassengerLeads.ScatteredRangesOnDisk'
probe outage integration 3 \
    'PassengerLeads.CachedSeeksDuringOutageAndPendingRangeRecovers'
