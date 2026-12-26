#!/usr/bin/env bash
# The loopback suites listed in RESUME.md. Unfiltered CTest can start DHT.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tests="$(cd "${1:-$root/build/slim}/tests" && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/seekserve-offline.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
export TMPDIR="$PWD/"
"$tests/seekserve-unit-tests"
"$tests/seekserve-capi-tests" --gtest_filter='-CApiTest.CreateWithNullConfig:CApiTest.CreateWithEmptyConfig:CApiTest.CreateWithInvalidJson'
"$tests/seekserve-integration-tests" --gtest_filter='HttpRangeServer*:StressTest.*:TrackerCas.*:HybridTorrent.*:EngineStreaming*:EngineShare*:EngineFileShare*:EngineResumeData*:PrivateMagnet.*:MultiFileTorrent.*:LoopbackSocks5.*:PassengerLeads.*:Mp4Index.*:StuckBlocks*:Reannounce.*:UploadTap*'
