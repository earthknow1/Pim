#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
developer_dir=$(xcode-select -p)
report=$1
shift
if [ -n "${TA_SWIFT_TEST_RESULTS:-}" ]; then
    mkdir -p "$TA_SWIFT_TEST_RESULTS"
    set -- --event-stream-output-path "$TA_SWIFT_TEST_RESULTS/$report.jsonl" \
        --event-stream-version 0 "$@"
fi
# A test that names its settings in a new way would fill ~/Library/Preferences again, five weeks unseen.
named='[.-][0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}\.plist$'
settings() { ls "$HOME/Library/Preferences" | grep -E "$named" | grep -v '^com\.' | LC_ALL=C sort || true; }
before=$(mktemp "${TMPDIR:-/tmp}/pim-settings.XXXXXX")
trap 'rm -f "$before"' EXIT
settings > "$before"
status=0
if [ -d "$developer_dir/Library/Developer/Frameworks/Testing.framework" ]; then
    swift test --no-parallel --disable-xctest \
        -Xswiftc -F -Xswiftc "$developer_dir/Library/Developer/Frameworks" \
        -Xlinker -rpath -Xlinker "$developer_dir/Library/Developer/Frameworks" \
        -Xlinker -rpath -Xlinker "$developer_dir/Library/Developer/usr/lib" "$@" || status=$?
else
    swift test --no-parallel "$@" || status=$?
fi
left=$(settings | LC_ALL=C comm -13 "$before" -)
if [ -n "$left" ]; then
    echo "error: these tests left settings in ~/Library/Preferences; name each suite with TestSettings.suite:" >&2
    echo "$left" | sed -E "s/$named//" | sort | uniq -c >&2
    [ "$status" != 0 ] || status=1
fi
exit "$status"
