#!/usr/bin/env bash
# Run the platform-independent aggregation code on the JVM.
set -euo pipefail
test_dir="$(cd "$(dirname "$0")" && pwd)"
studio="/Applications/Android Studio.app/Contents"
compiler=(kotlinc)
if [ -d "$studio" ]; then
    export JAVA_HOME="${JAVA_HOME:-$studio/jbr/Contents/Home}"
    export PATH="$JAVA_HOME/bin:$PATH"
    compiler=(bash "$studio/plugins/Kotlin/kotlinc/bin/kotlinc")
fi
scratch="$(mktemp -d "${TMPDIR:-/tmp}/seekserve-tally.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
(
    echo 'package org.seekserve.playerlab'
    sed -n '/^internal class FdTally/,$p' "$test_dir/../android/MainActivity.kt"
) > "$scratch/Counter.kt"
"${compiler[@]}" "$scratch/Counter.kt" "$test_dir/FdTallyTest.kt" -include-runtime -d "$scratch/test.jar"
java -jar "$scratch/test.jar"
