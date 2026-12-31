#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
sign_identity=${CODE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ { print $2; exit }')}
# Ad-hoc signatures change with every build, so macOS stops trusting the app for Accessibility.
if { [ -z "$sign_identity" ] || [ "$sign_identity" = - ]; } && [ "${ALLOW_ADHOC_SIGNING:-}" != 1 ]; then
  echo "error: refusing ad-hoc signing; install an Apple Development certificate, set CODE_SIGN_IDENTITY, or set ALLOW_ADHOC_SIGNING=1" >&2
  exit 1
fi
# A new pinned version needs its licences read before anything is built.
python3 scripts/check-bundle.py
rust_notices="$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html"
if [ ! -s "$rust_notices" ]; then
  echo "error: no Rust standard library notices at $rust_notices; use the official rustup toolchain" >&2
  exit 1
fi
build=$(sh scripts/build-number.sh)
commit=$(sh scripts/source-identity.sh)
# Without --sdk, xcrun can pick the Command Line Tools SDK, which Xcode cannot look up.
sdk_version=$(xcrun --sdk macosx --show-sdk-version)
sh scripts/build-rust.sh release
# SwiftPM's swiftbuild engine defaults the executable's SDK version to the 14.0 deployment
# target, forcing macOS 26+ into legacy macOS 15 compatibility rendering without Liquid Glass.
swift build -c release \
  -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$sdk_version"
binary_dir=$(swift build -c release --show-bin-path)
app_dir="$PWD/dist/Pim.app"
mkdir -p "$app_dir/Contents/MacOS"
mkdir -p "$app_dir/Contents/Resources"
cp "$binary_dir/TypingAssistant" "$app_dir/Contents/MacOS/TypingAssistant"
if ! xcrun vtool -show-build "$app_dir/Contents/MacOS/TypingAssistant" | awk -v sdk="$sdk_version" '$1 == "sdk" && $2 == sdk { found = 1 } END { exit !found }'; then
  echo "error: expected LC_BUILD_VERSION sdk $sdk_version in $app_dir/Contents/MacOS/TypingAssistant" >&2
  exit 1
fi
cp Resources/Info.plist "$app_dir/Contents/Info.plist"
cp LICENSE NOTICE Resources/THIRD_PARTY_NOTICES.md "$app_dir/Contents/Resources/"
cp "$rust_notices" "$app_dir/Contents/Resources/Rust-COPYRIGHT-library.html"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$app_dir/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :TACommitHash string $commit" "$app_dir/Contents/Info.plist"
ditto "$binary_dir/TypingAssistant_TypingAssistantCore.bundle" "$app_dir/Contents/Resources/TypingAssistant_TypingAssistantCore.bundle"
swift scripts/generate-icon.swift .build/AppIcon.iconset
iconutil -c icns .build/AppIcon.iconset -o "$app_dir/Contents/Resources/AppIcon.icns"
sh scripts/build-local-model.sh "$app_dir"
sh scripts/build-voice.sh "$app_dir" "${sign_identity:--}"
cp "$binary_dir/PimOCR" "$app_dir/Contents/Helpers/PimOCR"
# SwiftPM's debug symbols list every object file by its path in the builder's home folder.
xcrun strip -S "$app_dir/Contents/MacOS/TypingAssistant" "$app_dir/Contents/Helpers/PimOCR"
codesign --force --sign "${sign_identity:--}" --identifier dev.earthknow.TypingAssistant.OCR \
  --options runtime "$app_dir/Contents/Helpers/PimOCR"
codesign --force --sign "${sign_identity:--}" --identifier dev.earthknow.TypingAssistant.LocalModel \
  --options runtime "$app_dir/Contents/Helpers/TypingAssistantModel"
# The build above made PimKeyboard too. Assemble its app from those files, never from dist, and
# replace the copy of an earlier build only once the new one is signed and checked.
stage=$(mktemp -d "$PWD/.build/keyboard.XXXXXX")
trap 'rm -rf "$stage"' EXIT
sh scripts/assemble-keyboard.sh "$stage/Pim Keyboard.app" "$binary_dir" .build/AppIcon.iconset \
  "${sign_identity:--}" "$build" "$commit"
keyboard="$app_dir/Contents/Helpers/Pim Keyboard.app"
if [ -e "$keyboard" ] || [ -L "$keyboard" ]; then
  mv "$keyboard" "$(mktemp -d "$PWD/.build/previous-keyboard.XXXXXX")/Pim Keyboard.archived"
fi
mv "$stage/Pim Keyboard.app" "$keyboard"
codesign --force --sign "${sign_identity:--}" --identifier dev.earthknow.TypingAssistant \
  --options runtime --entitlements Resources/Pim.entitlements "$app_dir"
codesign --verify --strict --deep "$app_dir"
python3 scripts/check-bundle.py "$app_dir"
if [ -z "${CODE_SIGN_IDENTITY:-}" ] && [ "${sign_identity:--}" != - ]; then
  signature=$(codesign -dvv "$app_dir" 2>&1)
  if ! printf '%s\n' "$signature" | grep -q '^Authority=Apple Development:'; then
    echo "error: the app signature does not use an Apple Development authority" >&2
    exit 1
  fi
fi
# Pim refuses to start a helper that lacks the hardened runtime or comes from another team.
team=$(codesign -dvv "$app_dir" 2>&1 | grep '^TeamIdentifier=')
for code in "$app_dir" "$app_dir"/Contents/Helpers/*; do
  details=$(codesign -dvv "$code" 2>&1)
  case $details in
    *'flags='*'runtime)'*"$team"*) ;;
    *)
      echo "error: expected the hardened runtime and $team in $code" >&2
      exit 1
      ;;
  esac
done
printf '%s\n' "$app_dir"
