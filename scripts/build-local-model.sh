#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
revision=1579b02545274244eb159d204218d8dfab37baf0
sha256=4dbb399c78926173db017bf6305c2293193d6701def327ecb886790ec8016862
directory="$PWD/.build/local-model/$revision"
archive="$directory/source.tar.gz"
source="$directory/source"
mkdir -p "$directory"
if [ "${2:-}" != --locked ]; then
  # The source and CMake tree are shared even when callers package separate app bundles.
  exec /usr/bin/lockf -k "$directory/build.lock" sh scripts/build-local-model.sh "$1" --locked
fi
if [ ! -d "$source" ]; then
  curl --fail --silent --show-error --location --retry 3 \
    "https://codeload.github.com/ggml-org/llama.cpp/tar.gz/$revision" -o "$archive.part"
  printf '%s  %s\n' "$sha256" "$archive.part" | shasum -a 256 -c -
  mv "$archive.part" "$archive"
  staged=$(mktemp -d "$directory/source.XXXXXX")
  tar -xzf "$archive" --strip-components 1 -C "$staged"
  mv "$staged" "$source"
fi
cmake_command() {
  if command -v cmake >/dev/null 2>&1; then
    cmake "$@"
  elif command -v uv >/dev/null 2>&1; then
    uv tool run --from cmake==4.5.1 cmake "$@"
  else
    echo 'CMake is required to build the bundled local model runtime.' >&2
    return 1
  fi
}
cmake_command -S native/local-model -B "$directory/build" \
  -DLLAMA_SOURCE="$source" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
cmake_command --build "$directory/build" --target TypingAssistantModel --parallel 6
mkdir -p "$1/Contents/Helpers" "$1/Contents/Resources"
cp "$directory/build/TypingAssistantModel" "$1/Contents/Helpers/TypingAssistantModel"
cp "$source/LICENSE" "$1/Contents/Resources/llama.cpp-LICENSE.txt"
cp "$source/licenses/LICENSE-jsonhpp" "$1/Contents/Resources/llama.cpp-jsonhpp-LICENSE.txt"
