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
# Keep trailing blank lines visible through command substitution.
sysroot=$("${RUSTC:-rustc}" --print sysroot 2>/dev/null && printf .) || sysroot=
newline='
'
sysroot=${sysroot%.}
sysroot=${sysroot%"$newline"}
case "$sysroot" in
  '' | [!/]* | *"$newline"* | *"$(printf '\r')"*)
    echo 'error: rustc --print sysroot must return one absolute path' >&2
    exit 1
    ;;
esac
toml_escape() { printf '%s\n' "$1" | LC_ALL=C sed 's/["\\]/\\&/g'; }
# Panic locations name the toolchain folder, with rust-src installed, and the vendored crates.
# Both are inside the user's home.
toml_sysroot=$(toml_escape "$sysroot")
toml_root=$(toml_escape "$(pwd -P)")
set -- --locked --offline --target-dir "$target_dir" \
  --config "build.rustflags=[\"--remap-path-prefix=$toml_sysroot=/rust\", \"--remap-path-prefix=$toml_root=/pim\"]"
if [ "$profile" = release ]; then set -- "$@" --release; fi
cargo build "$@"
if [ "$(uname -s)" = Darwin ]; then
  # The pipeline reports awk's status. Send otool's success marker separately on fd 3.
  inspected=$(
    exec 3>&1
    { xcrun otool -l "$target_dir/$profile/libtyping_assistant_core.a" && echo ok >&3; } |
      awk '
        $1 == "cmd" { legacy = ($2 == "LC_VERSION_MIN_MACOSX") }
        $1 == "minos" || (legacy && $1 == "version") {
          if ($2 !~ /^[0-9]+([.][0-9]+)?([.][0-9]+)?$/) invalid = 1
          split($2, v, "[.]")
          if (v[1] + 0 > 14 || (v[1] + 0 == 14 && (v[2] + 0 || v[3] + 0))) newer = 1
          seen = 1
        }
        END {
          if (!seen || invalid) {
            print "error: missing or invalid macOS deployment version in Rust library"
            exit 1
          }
          if (newer) {
            print "error: Rust library requires macOS newer than 14; use the official rustup toolchain"
            exit 1
          }
        }
      ' >&2
  )
  if [ "$inspected" != ok ]; then
    echo 'error: failed to inspect Rust library with otool' >&2
    exit 1
  fi
fi
# ponytail: one active Cargo profile; build Debug and Release sequentially.
archive="$target_dir/$profile/libtyping_assistant_core.a"
checksum=$(shasum -a 256 < "$archive")
digest=${checksum%% *}
case "$digest" in *[![:xdigit:]]*) digest='' ;; esac
if [ "${#digest}" -ne 64 ]; then
  echo 'error: shasum returned an invalid SHA-256 digest' >&2
  exit 1
fi
library_dir="$PWD/.build/rust/lib"
mkdir -p "$library_dir"
library="$library_dir/libtyping_assistant_core.a"
if ! cmp -s "$archive" "$library"; then
  cp "$archive" "$library"
fi
# A changed header rebuilds the C bridge and makes SwiftPM relink Rust-only changes.
identity="#define TA_RUST_BUILD_ID \"$digest\""
header="$library_dir/RustBuildIdentity.h"
if [ "$(cat "$header" 2>/dev/null || :)" != "$identity" ]; then
  printf '%s\n' "$identity" > "$header"
fi
