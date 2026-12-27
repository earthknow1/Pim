#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sh scripts/test-rust.sh
developer_dir=$(xcode-select -p)
run_swift_tests() {
    report=$1
    shift
    if [ -n "${TA_SWIFT_TEST_RESULTS:-}" ]; then
        mkdir -p "$TA_SWIFT_TEST_RESULTS"
        set -- --event-stream-output-path "$TA_SWIFT_TEST_RESULTS/$report.jsonl" \
            --event-stream-version 0 "$@"
    fi
    if [ -d "$developer_dir/Library/Developer/Frameworks/Testing.framework" ]; then
        swift test --no-parallel --disable-xctest \
            -Xswiftc -F -Xswiftc "$developer_dir/Library/Developer/Frameworks" \
            -Xlinker -rpath -Xlinker "$developer_dir/Library/Developer/Frameworks" \
            -Xlinker -rpath -Xlinker "$developer_dir/Library/Developer/usr/lib" "$@"
    else
        swift test --no-parallel "$@"
    fi
}

# The tutorial waits for its redesign, so its practice cases run only on request.
# Launch routing, permission setup, real keyboard conversion and Settings stay active.
tutorial='\.(?:tutorial\w*|bothWordsCanBeFixedWhateverKeyboardIsOn|thePracticeBeginsWithAWordThatTheReaderKnows|thePracticeFixesWhatTheShortcutWouldFix|theFirstRunIsTheTwoWordsAndSkipLeavesThem|voiceOverHearsTheWordTheResultAndTheKeys|tabLeavesThePracticeField|theFirstRunWorksWithTheKeyboardAlone|settingsOrQuittingEndThePracticeWithoutAskingForThePermission)\('

if [ "$#" -gt 0 ] && [ "$1" = "--tutorial" ]; then
    shift
    run_swift_tests swift --filter "$tutorial" "$@"
elif [ "$#" -eq 0 ]; then
    if [ "${TA_UI_RULES_CHECKED:-0}" != 1 ]; then
        sh scripts/check-ui.sh
    fi
    # Native menu tracking can stop the test runner's next asynchronous case.
    # Run the entire Settings window fixture in its own process, using the same build.
    settings=settingsNativeWindowPreservesLayoutAndInteraction
    echo "Skipping tutorial cases. Run them with: sh scripts/test.sh --tutorial"
    run_swift_tests swift --skip "$settings" --skip "$tutorial"
    run_swift_tests settings --skip-build --filter "$settings"
    if [ -n "${TA_SWIFT_TEST_RESULTS:-}" ]; then
        python3 scripts/check-diagnostics.py --require-swift-test \
            "$TA_SWIFT_TEST_RESULTS/settings.jsonl" \
            "Tests/TypingAssistantCoreTests/SettingsLayoutTests.swift#$settings"
    fi
else
    run_swift_tests swift "$@"
fi
