#!/bin/sh
set -eu
umask 077
cd "$(dirname "$0")"
root="$HOME/Library/Application Support/Pim Voice Lab"
if [ "${1:-}" = "--long" ]; then
  shift
  name="Pim Voice Reader"
  identifier="dev.earthknow.PimVoiceReader"
  pack="$root/long-v1/prompts.json"
  python3 -B -c 'import corpus; corpus.prompts(corpus.LONG, corpus.ARTICLES_SHA)'
else
  name="Pim Voice Lab"
  identifier="dev.earthknow.PimVoiceLab"
  pack="$root/v1/prompts.json"
  python3 -B -c 'import corpus; corpus.prompts()'
fi
app="$root/$name.app"
contents="$app/Contents"
if [ ! -x "$contents/MacOS/Recorder" ] || [ Recorder.swift -nt "$app" ] || [ Record.command -nt "$app" ] || ! cmp -s "$pack" "$contents/Resources/prompts.json"; then
  mkdir -p "$contents/MacOS" "$contents/Resources"
  swiftc -parse-as-library -O Recorder.swift -o "$contents/MacOS/Recorder"
  cp "$pack" "$contents/Resources/prompts.json"
  cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$identifier</string>
  <key>CFBundleExecutable</key><string>Recorder</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>NSMicrophoneUsageDescription</key><string>อัดเฉพาะตอนกดเริ่มอัด เพื่อวัดความแม่นยำของ Pim ใน Mac เครื่องนี้</string>
</dict></plist>
PLIST
  codesign --force --sign - "$app"
  touch "$app"
fi
codesign --verify --strict "$app"
if [ "${1:-}" != "--build-only" ]; then open "$app"; fi
