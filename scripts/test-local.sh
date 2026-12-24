#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
for check in issues model-benchmarks diagnostics bundle; do
    python3 "scripts/test-check-$check.py"
done
python3 scripts/check-issues.py
python3 scripts/check-model-benchmarks.py
python3 scripts/check-bundle.py
TA_REQUIRE_MODELS=1 sh scripts/test-rust.sh
if [ "$(uname -s)" = Darwin ]; then
    sh scripts/check-ui.sh
    swift format lint --strict --recursive Package.swift Sources Tests
fi
