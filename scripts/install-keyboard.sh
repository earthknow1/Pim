#!/bin/sh
# Copy the signed dist/Pim Keyboard.app into this user's Input Methods folder.
# An earlier Pim Keyboard moves to an archive. Nothing is registered, enabled or selected.
set -eu
cd "$(dirname "$0")/.."
id=dev.earthknow.inputmethod.PimKeyboard
name="Pim Keyboard.app"
new="$PWD/dist/$name"
folder="$HOME/Library/Input Methods"
installed="$folder/$name"
store="$HOME/Library/Application Support/Pim Keyboard"
fail() {
  echo "error: $*" >&2
  exit 1
}
[ "$#" = 0 ] || fail "usage: sh scripts/install-keyboard.sh"
[ "$(id -u)" != 0 ] || fail "run this as the user who will type with Pim Keyboard, without sudo"

# A real folder, signed by the given team with our identifier. A symlink never counts.
is_ours() {
  [ ! -L "$1" ] && [ -d "$1" ] &&
    [ "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" = "$id" ] &&
    codesign --verify --strict --deep \
      -R="identifier \"$id\" and anchor apple generic and certificate leaf[subject.OU] = \"$2\"" "$1"
}

[ -d "$new" ] || fail "no $new; run sh scripts/build-keyboard.sh first"
team=$(codesign -dvv "$new" 2>&1 | sed -n 's/^TeamIdentifier=//p')
case $team in
  '' | *[!A-Z0-9]*) fail "$new has no signing team; build it with an Apple Development certificate" ;;
esac
is_ours "$new" "$team" || fail "$new is not a validly signed Pim Keyboard"
[ -x "$new/Contents/MacOS/PimKeyboard" ] || fail "$new has no executable"

for path in "$folder" "$store" "$store/Archive"; do
  [ ! -L "$path" ] || fail "$path is a symbolic link; nothing was changed"
done
if [ -e "$installed" ] || [ -L "$installed" ]; then
  is_ours "$installed" "$team" ||
    fail "$installed is not a Pim Keyboard signed by team $team; move it away yourself, nothing was changed"
  if diff -rq "$new" "$installed" >/dev/null 2>&1; then
    echo "Already installed: $installed"
    exit 0
  fi
fi

mkdir -p "$folder" "$store/Archive"
# Copy and check outside Input Methods, so macOS never sees half an app.
stage=$(mktemp -d "$store/install.XXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "$new" "$stage/$name"
is_ours "$stage/$name" "$team" || fail "the copy in $stage is damaged; nothing was changed"

archive=
if [ -d "$installed" ]; then
  # Without the .app ending, macOS does not take the archive for a second Pim Keyboard.
  archive="$store/Archive/Pim Keyboard $(date +%Y%m%d-%H%M%S)-$$.archived"
  mv "$installed" "$archive"
  echo "Archived the earlier version: $archive"
  echo "To go back, move Pim Keyboard.app out of Input Methods, then move the archive to: $installed"
fi
if ! mv -n "$stage/$name" "$installed" || ! is_ours "$installed" "$team"; then
  [ -z "$archive" ] || [ -e "$installed" ] || mv "$archive" "$installed"
  fail "could not install $installed; check that folder and the archive before trying again"
fi

echo "Installed: $installed"
if pgrep -u "$(id -u)" -x PimKeyboard >/dev/null; then
  echo "The earlier Pim Keyboard is still running. Log out and in to use this version."
fi
echo "Next, one step at a time:"
for step in register enable select; do echo "  swift scripts/keyboard-source.swift $step"; done
