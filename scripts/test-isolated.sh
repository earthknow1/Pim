#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sh scripts/prepare-test-display.sh
export TA_REQUIRE_MODELS=1
TA_SWIFT_TEST_RESULTS=$(mktemp -d)
export TA_SWIFT_TEST_RESULTS
sh scripts/test.sh
python3 scripts/check-diagnostics.py --swift-results \
    "$TA_SWIFT_TEST_RESULTS/swift.jsonl" "$TA_SWIFT_TEST_RESULTS/settings.jsonl"
TA_QUICK_NATIVE=1 swift test --no-parallel --skip-build --filter nativePickersKeepTheSelection
TA_AI_RESULT_SMOKE=1 swift test --no-parallel --skip-build --filter nativeLongResultScrolls
