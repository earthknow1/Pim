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
TA_QUICK_NATIVE=1 swift test --no-parallel --skip-build --filter nativePickersKeepTheSelection \
    --event-stream-output-path "$TA_SWIFT_TEST_RESULTS/picker.jsonl" --event-stream-version 0
python3 scripts/check-diagnostics.py --require-swift-test \
    "$TA_SWIFT_TEST_RESULTS/picker.jsonl" \
    "Tests/TypingAssistantCoreTests/QuickActionsTests.swift#nativePickersKeepTheSelectionAndUseTheChosenOptions"
TA_AI_RESULT_SMOKE=1 swift test --no-parallel --skip-build --filter nativeLongResultScrolls \
    --event-stream-output-path "$TA_SWIFT_TEST_RESULTS/scroll.jsonl" --event-stream-version 0
python3 scripts/check-diagnostics.py --require-swift-test \
    "$TA_SWIFT_TEST_RESULTS/scroll.jsonl" \
    "Tests/TypingAssistantCoreTests/AIResultAppearanceTests.swift#nativeLongResultScrollsAndClosesWithoutActivatingSource"
