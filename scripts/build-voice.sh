#!/bin/sh
# Only the native MLX SDK and Metal kernels are used from the pinned wheel.
# No Python installation, cached model or user's virtual environment is required.
set -eu
cd "$(dirname "$0")/.."
if [ "$(uname -m)" != arm64 ]; then exit 0; fi
app=$1/Contents
identity=$2
version=0.32.5
directory=".build/voice/$version"
wheel="$directory/metal.whl"
hash=c662c3543b9c5da2cbe121269cdf099d14447a48dac2d4d3e96965df3629c787
url="https://files.pythonhosted.org/packages/82/9f/de0f97f5f59cef6335c5a22ce9f262da0f1743f70e7ab080286f5fb3bdee/mlx_metal-$version-py3-none-macosx_14_0_arm64.whl"
mkdir -p "$directory" "$app/Frameworks" "$app/Helpers" "$app/Resources"
if [ "${3:-}" != --locked ]; then
  exec /usr/bin/lockf -k "$directory/build.lock" sh scripts/build-voice.sh "$1" "$identity" --locked
fi
if [ ! -f "$wheel" ]; then
  curl --fail --silent --show-error --location --retry 3 "$url" -o "$wheel.part"
  printf '%s  %s\n' "$hash" "$wheel.part" | shasum -a 256 -c -
  mv "$wheel.part" "$wheel"
fi
printf '%s  %s\n' "$hash" "$wheel" | shasum -a 256 -c -
unzip -oq "$wheel" -d "$directory"
cp "$directory/mlx_metal-$version.dist-info/licenses/LICENSE" "$app/Resources/MLX-LICENSE.txt"
# MLX looks beside its dylib. The actual data must live in Resources for code signing.
cp "$directory/mlx/lib/mlx.metallib" "$app/Resources/"
ln -sfn ../Resources/mlx.metallib "$app/Frameworks/mlx.metallib"
for library in libjaccl.dylib libmlx.dylib; do
  cp "$directory/mlx/lib/$library" "$app/Frameworks/"
  codesign --force --sign "$identity" --options runtime "$app/Frameworks/$library"
done
# The hardened runtime loads only libraries of the same team. An ad hoc build has no team.
entitlements=
if codesign -dvv "$app/Frameworks/libmlx.dylib" 2>&1 | grep -qx 'TeamIdentifier=not set'; then
  entitlements=native/voice/adhoc.entitlements
fi
xcrun clang++ -std=c++20 -O3 -fobjc-arc -mmacosx-version-min=14.0 \
  -I"$directory/mlx/include" -L"$directory/mlx/lib" -lmlx -framework Foundation \
  -Wl,-rpath,@executable_path/../Frameworks native/voice/main.mm -o "$app/Helpers/PimLomasub"
codesign --force --sign "$identity" --options runtime \
  ${entitlements:+--entitlements "$entitlements"} \
  --identifier dev.earthknow.TypingAssistant.Lomasub \
  "$app/Helpers/PimLomasub"
