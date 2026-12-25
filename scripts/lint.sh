#!/bin/sh
# Every rule that a machine can check without running tests. Run it before each commit.
# The parts run side by side and all of them report, so one run shows everything to repair.
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/pim-lint.XXXXXX")
trap 'rm -rf "$out"' EXIT
check() {
    name=$1
    shift
    { "$@" > "$out/$name" 2>&1 || echo "$*" > "$out/$name.failed"; } &
}
check repo python3 scripts/check-repo.py
check issues python3 scripts/check-issues.py
check benchmarks python3 scripts/check-model-benchmarks.py
check bundle python3 scripts/check-bundle.py
for name in issues model-benchmarks diagnostics bundle repo; do
    check "test-$name" python3 "scripts/test-check-$name.py"
done
check rustfmt cargo fmt --all -- --check
check clippy cargo clippy --all-targets --locked --offline --quiet -- -D warnings
if [ "$(uname -s)" = Darwin ]; then
    check ui sh scripts/check-ui.sh
    check format swift format lint --parallel --strict --recursive Package.swift Sources Tests scripts
fi
wait
failed=0
for command in "$out"/*.failed; do
    [ -e "$command" ] || continue
    failed=1
    cat "${command%.failed}" >&2
    echo "failed: $(cat "$command")" >&2
done
if [ "$failed" = 0 ]; then echo 'Lint passed'; fi
exit "$failed"
