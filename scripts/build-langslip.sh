#!/bin/sh
# Regenerate the checked-in, offline Smart Fix library and its attribution.
set -eu
cd "$(dirname "$0")/.."
revision=47c0f46fb1ea3b1d0207695eb256147960c7e5cd
sha256=3c30014c07c3462b2d97a7d75577d12f8b4d3ead688d5c4c7203c31376da053b
dir="$PWD/.build/langslip/$revision"
out="$PWD/Sources/TypingAssistantCore/Resources/Langslip"
mkdir -p "$dir" "$out"
if [ ! -f "$dir/src.tar.gz" ]; then
  curl --fail --silent --show-error --location --retry 3 \
    "https://codeload.github.com/tanawat011/langslip/tar.gz/$revision" -o "$dir/src.tar.gz.part"
  printf '%s  %s\n' "$sha256" "$dir/src.tar.gz.part" | shasum -a 256 -c -
  mv "$dir/src.tar.gz.part" "$dir/src.tar.gz"
fi
printf '%s  %s\n' "$sha256" "$dir/src.tar.gz" | shasum -a 256 -c -
tar -xzf "$dir/src.tar.gz" --strip-components 1 -C "$dir"
cd "$dir"
cat >entry.ts <<'EOF'
import { fix } from "./src/index.ts";
globalThis.layoutSpans = (text: string) =>
  fix(text, {layout: "kedmanee-mac", normalize: false}).spans;
EOF
bun build --no-install ./entry.ts --format=iife --target=browser --minify --outfile "$out/langslip.js"
cp LICENSE "$out/LICENSE.txt"
cp NOTICE.md "$out/NOTICE.md"
