#!/bin/sh
# Build and sign dist/Pim Keyboard.app. Nothing is installed or registered.
set -eu
cd "$(dirname "$0")/.."
sign_identity=${CODE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ { print $2; exit }')}
if { [ -z "$sign_identity" ] || [ "$sign_identity" = - ]; } && [ "${ALLOW_ADHOC_SIGNING:-}" != 1 ]; then
  echo "error: refusing ad-hoc signing; install an Apple Development certificate, set CODE_SIGN_IDENTITY, or set ALLOW_ADHOC_SIGNING=1" >&2
  exit 1
fi
python3 scripts/check-bundle.py
rust_notices="$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html"
if [ ! -s "$rust_notices" ]; then
  echo "error: no Rust standard library notices at $rust_notices; use the official rustup toolchain" >&2
  exit 1
fi
build=$(sh scripts/build-number.sh)
commit=$(sh scripts/source-identity.sh)
sdk_version=$(xcrun --sdk macosx --show-sdk-version)
sh scripts/build-rust.sh release
# Name the SDK for the reason given in scripts/build-app.sh.
swift build -c release --product PimKeyboard \
  -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$sdk_version"
binary_dir=$(swift build -c release --show-bin-path)

# Assemble apart from dist, so a failed build leaves the last good app alone.
stage=$(mktemp -d "$PWD/.build/keyboard.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app_dir="$stage/Pim Keyboard.app"
iconset="$stage/AppIcon.iconset"
swift scripts/generate-icon.swift "$iconset"
sh scripts/assemble-keyboard.sh "$app_dir" "$binary_dir" "$iconset" "${sign_identity:--}" "$build" "$commit"

final="$PWD/dist/Pim Keyboard.app"
mkdir -p dist
if [ -e "$final" ] || [ -L "$final" ]; then
  [ ! -L "$final" ] && [ "$(plutil -extract CFBundleIdentifier raw "$final/Contents/Info.plist")" = dev.earthknow.inputmethod.PimKeyboard ] || exit 1
  mv "$final" "$(mktemp -d "$PWD/.build/previous-keyboard.XXXXXX")/Pim Keyboard.archived"
fi
mv "$app_dir" "$final"
printf '%s\n' "$final"
