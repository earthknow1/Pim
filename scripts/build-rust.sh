#!/bin/sh
# Build the static engine for the host architecture used by SwiftPM.
set -eu
cd "$(dirname "$0")/.."
profile=${1:-debug}
case "$profile" in debug | release) ;; *) echo 'usage: sh scripts/build-rust.sh [debug|release]' >&2; exit 2 ;; esac
command -v cargo >/dev/null 2>&1 || {
  echo 'error: current stable Rust is required; install it from https://rustup.rs' >&2
  exit 1
}
target_dir="$PWD/.build/rust/target"
if [ "$(uname -s)" = Darwin ]; then
  # Match Package.swift; a newer precompiled standard library cannot be lowered by this flag.
  export MACOSX_DEPLOYMENT_TARGET=14.0
fi
# Panic locations name the toolchain folder, with rust-src installed, and the vendored crates.
# Both are inside the user's home.
set -- --locked --offline --target-dir "$target_dir" \
  --config "build.rustflags=['--remap-path-prefix=$("${RUSTC:-rustc}" --print sysroot)=/rust', '--remap-path-prefix=$(pwd -P)=/pim']"
if [ "$profile" = release ]; then set -- "$@" --release; fi
cargo build "$@"
if [ "$(uname -s)" = Darwin ] && xcrun otool -l "$target_dir/$profile/libtyping_assistant_core.a" \
  | awk '$1 == "minos" && $2 + 0 > 14.0 { newer = 1 } END { exit !newer }'; then
  echo 'error: Rust library requires macOS newer than 14; use the official rustup toolchain' >&2
  exit 1
fi
# ponytail: one active Cargo profile; build Debug and Release sequentially.
library_dir="$PWD/.build/rust/lib"
mkdir -p "$library_dir"
library="$library_dir/libtyping_assistant_core.a"
if ! cmp -s "$target_dir/$profile/libtyping_assistant_core.a" "$library"; then
  cp "$target_dir/$profile/libtyping_assistant_core.a" "$library"
fi
# A changed header rebuilds the C bridge and makes SwiftPM relink Rust-only changes.
identity="#define TA_RUST_BUILD_ID \"$(shasum -a 256 "$library" | cut -d ' ' -f 1)\""
header="$library_dir/RustBuildIdentity.h"
if [ "$(cat "$header" 2>/dev/null || :)" != "$identity" ]; then
  printf '%s\n' "$identity" > "$header"
fi
