#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sh scripts/lint.sh
TA_REQUIRE_MODELS=1 sh scripts/test-rust.sh
