#!/bin/sh
# Assemble, sign and check a new Pim Keyboard.app from binaries that are already built.
# build-keyboard.sh and build-app.sh both call this, so the standalone app and the copy inside
# Pim.app cannot drift apart. Nothing is compiled, installed or registered.
set -eu
cd "$(dirname "$0")/.."
if [ "$#" != 6 ]; then
  echo 'usage: sh scripts/assemble-keyboard.sh <new app> <binary folder> <iconset> <signing identity> <build> <commit>' >&2
  exit 2
fi
app_dir=$1
binary_dir=$2
iconset=$3
sign_identity=$4
build=$5
commit=$6
resources="$app_dir/Contents/Resources"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
sdk_version=$(xcrun --sdk macosx --show-sdk-version)
# Without -p this refuses an existing app, so no file of an earlier build can stay in it.
mkdir "$app_dir"
mkdir -p "$app_dir/Contents/MacOS" "$resources"
cp "$binary_dir/PimKeyboard" "$app_dir/Contents/MacOS/PimKeyboard"
if ! xcrun vtool -show-build "$app_dir/Contents/MacOS/PimKeyboard" | awk -v sdk="$sdk_version" '$1 == "sdk" && $2 == sdk { found = 1 } END { exit !found }'; then
  echo "error: expected LC_BUILD_VERSION sdk $sdk_version in PimKeyboard" >&2
  exit 1
fi
cp Resources/PimKeyboard-Info.plist "$app_dir/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $version" \
  -c "Add :CFBundleVersion string $build" -c "Add :TACommitHash string $commit" \
  "$app_dir/Contents/Info.plist"
cp LICENSE NOTICE Resources/THIRD_PARTY_NOTICES.md "$resources/"
cp "$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html" "$resources/Rust-COPYRIGHT-library.html"
ditto "$binary_dir/TypingAssistant_TypingAssistantCore.bundle" "$resources/TypingAssistant_TypingAssistantCore.bundle"
iconutil -c icns "$iconset" -o "$resources/AppIcon.icns"
# The input menu shows this one at 16 points, with a second image for Retina displays.
tiffutil -cathidpicheck "$iconset/icon_16x16.png" "$iconset/icon_16x16@2x.png" -out "$resources/PimKeyboard.tiff"
# SwiftPM's debug symbols list every object file by its path in the builder's home folder.
xcrun strip -S "$app_dir/Contents/MacOS/PimKeyboard"
codesign --force --sign "$sign_identity" --identifier dev.earthknow.inputmethod.PimKeyboard \
  --options runtime "$app_dir"
codesign --verify --strict --deep "$app_dir"
python3 scripts/check-bundle.py --keyboard "$app_dir"
