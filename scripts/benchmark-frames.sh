#!/usr/bin/env bash
# Decode the first six seconds of synthetic video over the real SDK.
# Optional second executable for a comparison with the same fixtures.
# --outage checks the frame at selection and at 50.125 s with and without a stall.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
outage=0
outage_failures=0
if [[ "${1:-}" == --outage ]]; then outage=1; shift; fi
if [ "$#" = 0 ]; then set -- "$root/build/slim/tests/seekserve-integration-tests"; fi
for bin in "$@"; do test -x "$bin" || { echo "Missing $bin" >&2; exit 1; }; done
tmp="$(mktemp -d "${TMPDIR:-/tmp}/seekserve-frames.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT
unset BENCH_HANDOFF BENCH_PREPARE BENCH_SEEKS
ffmpeg -nostdin -v error -f lavfi -i testsrc2=size=960x540:rate=24 -t 65 -an \
    -c:v libx264 -preset ultrafast -b:v 2200k -g 48 -threads 4 "$tmp/tail.mp4"
ffmpeg -nostdin -v error -i "$tmp/tail.mp4" -c copy -movflags +faststart "$tmp/fast.mp4"
ffmpeg -nostdin -v error -i "$tmp/tail.mp4" -c copy "$tmp/film.mkv"

run_case() {
    local exe="$1" file="$2" mode="$3" iteration="$4"
    local -a options=()
    case "$mode" in
        prepared) options=(BENCH_PREPARE=1) ;;
        handoff) options=(BENCH_HANDOFF=1) ;;
    esac
    if ! env "${options[@]+"${options[@]}"}" BENCH_FILE="$tmp/$file" "$exe" \
        --gtest_also_run_disabled_tests --gtest_filter=StreamingFrames.DISABLED_Decode \
        > "$tmp/log" 2>&1; then
        tail -20 "$tmp/log" >&2
        echo "Failed $exe $file $mode $iteration" >&2
        return 1
    fi
    awk '/^FRAME / {print $NF}' "$tmp/log" > "$tmp/actual"
    cmp "$tmp/$file.hash" "$tmp/actual"
    printf '%s %s %s %s %s\n' "$exe" "$file" "$mode" "$iteration" "$(grep '^TIMING ' "$tmp/log")"
}

run_outage() {
    local exe="$1" file="$2" mode="$3" iteration="$4" piece="$5" status=0
    BENCH_FAULT="$mode" BENCH_TARGET_PIECE="$piece" BENCH_FILE="$tmp/$file" "$exe" \
        --gtest_also_run_disabled_tests --gtest_filter=StreamingFrames.DISABLED_DecodeDuringOutage \
        > "$tmp/log" 2>&1 || status=$?
    # The control and the interrupted seek both open at zero first.
    awk '/^FRAME / {print $NF}' "$tmp/log" > "$tmp/actual"
    awk -v mode="$mode" 'NR == 1 || (NR == 4 && mode != "select")' "$tmp/$file.seeks" > "$tmp/expected"
    # A cached target can arrive before restoration. Retain the failed
    # trial, finish every other comparison and return failure at the end.
    if ! cmp "$tmp/expected" "$tmp/actual" >&2 || (( status != 0 )); then
        echo "Failed $exe $file $mode $iteration (test exit $status)" >&2
        cat "$tmp/log" >&2
        outage_failures=$((outage_failures + 1))
        return 0
    fi
    awk -v exe="$exe" -v file="$file" -v i="$iteration" '/^FAULT / {print exe, file, i, $0}' "$tmp/log"
}

for file in fast.mp4 film.mkv tail.mp4; do
    ffmpeg -nostdin -v error -threads 1 -i "$tmp/$file" -frames:v 144 -an -threads 1 \
        -f framehash -hash sha256 - | awk '!/^#/ {print $NF}' > "$tmp/$file.hash"
    test "$(wc -l < "$tmp/$file.hash")" -eq 144
    # Independent reference, decoded locally through each timestamp.
    # The HTTP decoder seeks via the container index instead.
    for target in 0 31.375 8.625 50.125 17.625; do
        ffmpeg -nostdin -v error -threads 1 -i "$tmp/$file" -ss "$target" -frames:v 1 -an \
            -threads 1 -f framehash -hash sha256 - | awk '!/^#/ {print $NF}'
    done > "$tmp/$file.seeks"
    test "$(wc -l < "$tmp/$file.seeks")" -eq 5
    if (( outage )); then
        # The generated container can move the packet between pieces.
        # Locate the preceding keyframe with the local demuxer.
        piece=$(ffprobe -v error -select_streams v:0 -show_entries packet=pts_time,pos,flags \
            -of csv=p=0 "$tmp/$file" | awk -F, '$3 ~ /K/ && $1 <= 50.125 {p = int($2/524288)}
                END {if (p < 1) exit 1; print p}')
        for i in 1 2 3; do
            for mode in clear select seek; do
                if (( i % 2 )); then
                    for bin in "$@"; do run_outage "$bin" "$file" "$mode" "$i" "$piece"; done
                else
                    for ((j=$#; j>0; j--)); do run_outage "${!j}" "$file" "$mode" "$i" "$piece"; done
                fi
            done
        done
        continue
    fi
    for bin in "$@"; do
        for i in 1 2 3; do
            if ! BENCH_SEEKS=1 BENCH_FILE="$tmp/$file" "$bin" --gtest_also_run_disabled_tests \
                --gtest_filter=StreamingFrames.DISABLED_Decode > "$tmp/log" 2>&1; then
                tail -25 "$tmp/log" >&2
                exit 1
            fi
            awk '/^FRAME / {print $NF}' "$tmp/log" > "$tmp/actual"
            cmp "$tmp/$file.seeks" "$tmp/actual"
            grep '^TIMING ' "$tmp/log" | sed "s/^/$file seeks $i /"
        done
    done
    for mode in cold prepared handoff; do
        for ((i=1; i<=3; i++)); do
            for bin in "$@"; do run_case "$bin" "$file" "$mode" "$i"; done
        done
    done
done

if (( outage_failures )); then
    echo "$outage_failures outage trial(s) failed" >&2
    exit 1
fi
