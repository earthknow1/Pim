#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
python3 scripts/check-model-benchmarks.py
sh scripts/build-app.sh
info="dist/Pim.app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$info")
build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$info")
dmg="Pim-$version-$build.dmg"
stage=$(mktemp -d "$PWD/.build/dmg.XXXXXX")
trap '/usr/bin/trash "$stage"' EXIT
ditto "dist/Pim.app" "$stage/Pim.app"
ln -s /Applications "$stage/Applications"
hdiutil create -ov -volname "Pim" -srcfolder "$stage" -format UDZO "dist/$dmg"
hdiutil verify "dist/$dmg"
(cd dist && shasum -a 256 "$dmg" > "$dmg.sha256")
printf '%s\n' "dist/$dmg"
