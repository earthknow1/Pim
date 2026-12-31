#!/bin/sh
# Exercise release entry points with an isolated install and a local recording gh.
set -eu
project=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin" "$fixture/repo/scripts" "$fixture/repo/Resources"
cat > "$fixture/bin/gh" <<'STUB'
#!/bin/sh
case "$1 $2" in
  "auth status") exit 0 ;;
  "release create") printf '%s\n' "$@" > "$GH_CAPTURE" ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$fixture/bin/gh"
export PATH="$fixture/bin:/usr/bin:/bin"
export GH_CAPTURE="$fixture/publish-args"
cd "$fixture/repo"
cp "$project/scripts/release.sh" "$project/scripts/source-identity.sh" scripts/
cp "$project/Resources/Info.plist" Resources/
git init -q -b main
git add -- Resources scripts
git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
git clone -q --bare . "$fixture/origin.git"
git remote add origin "$fixture/origin.git"

bundle="dist/Pim.app/Contents"
mkdir -p "$bundle"
cp Resources/Info.plist "$bundle/Info.plist"
plist=/usr/libexec/PlistBuddy
version=$("$plist" -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
"$plist" -c 'Set :CFBundleVersion 1' "$bundle/Info.plist"
"$plist" -c "Add :TACommitHash string $(git rev-parse --short HEAD)" "$bundle/Info.plist"
asset="Pim-$version-1.dmg"
(cd dist && echo fixture > "$asset" && shasum -a 256 "$asset" > "$asset.sha256")

sh scripts/release.sh --publish > "$fixture/preview"
grep -Fq "gh release create \"v$version\"" "$fixture/preview"
test ! -e "$GH_CAPTURE"
sh scripts/release.sh --publish --confirm-publish > "$fixture/confirmed"
test "$(sed -n '3p' "$GH_CAPTURE")" = "v$version"
grep -Fxq "dist/$asset" "$GH_CAPTURE"
grep -Fxq "dist/$asset.sha256" "$GH_CAPTURE"
grep -Fxq "Pim $version" "$GH_CAPTURE"
grep -Fxq -- '--prerelease' "$GH_CAPTURE"

# A version already on the remote cannot be published again.
rm "$GH_CAPTURE"
git --git-dir="$fixture/origin.git" tag "v$version" HEAD
if sh scripts/release.sh --publish --confirm-publish > "$fixture/duplicate" 2>&1; then exit 1; fi
grep -Fq "FAIL: tag v$version is absent on origin" "$fixture/duplicate"
test ! -e "$GH_CAPTURE"
for invalid in 0.3.0-build.1 01.3.0 0.3; do
  "$plist" -c "Set :CFBundleShortVersionString $invalid" "$bundle/Info.plist"
  if sh scripts/release.sh --publish --confirm-publish > "$fixture/invalid" 2>&1; then exit 1; fi
  grep -Fq 'MAJOR.MINOR.PATCH' "$fixture/invalid"
  test ! -e "$GH_CAPTURE"
done
"$plist" -c 'Set :CFBundleShortVersionString 99.98.97' "$bundle/Info.plist"
if sh scripts/release.sh --publish --confirm-publish > "$fixture/stale" 2>&1; then exit 1; fi
grep -Fq 'differs from Resources/Info.plist' "$fixture/stale"
test ! -e "$GH_CAPTURE"
echo 'Release version, preview, confirmation and duplicate tag checks passed.'

# Run the real install and verification logic against a private application directory.
# Use real ditto archives. Stub process discovery, signing, launch and the lifecycle log.
export HOME="$fixture/home" TMPDIR="$fixture/tmp"
mkdir -p "$HOME/Applications" "$TMPDIR"
"$plist" -c "Set :CFBundleShortVersionString $version" "$bundle/Info.plist"
backups="$HOME/Library/Application Support/TypingAssistant/Backups"
app="$HOME/Applications/Pim.app"
legacy="$HOME/Applications/Typing Assistant.app"
sed -e 's|^legacy="/Applications/|legacy="$HOME/Applications/|' \
    -e 's|^app="/Applications/|app="$HOME/Applications/|' \
    -e 's|^lsregister=.*|lsregister=/usr/bin/true|' \
    -e 's|^  quit_all$|  :|' \
    -e 's|/usr/bin/trash |trash |g' scripts/release.sh > scripts/install-fixture.sh
grep -Fxq 'app="$HOME/Applications/Pim.app"' scripts/install-fixture.sh
grep -Fxq 'legacy="$HOME/Applications/Typing Assistant.app"' scripts/install-fixture.sh
printf 'exit 0\n' > scripts/package-app.sh
cat > "$fixture/bin/stub" <<'STUB'
#!/bin/sh
set -eu
case "${0##*/}" in
  date)
    if [ "$1" = '+%Y%m%d-%H%M%S' ]; then echo 20260101-120000; else exec /bin/date "$@"; fi ;;
  pgrep) test -f "$HOME/launched" && echo 4242 ;;
  ps) echo "$(cat "$HOME/launched")/Contents/MacOS/TypingAssistant" ;;
  codesign) echo 'designated => fixture' ;;
  trash)
    case "$1" in
      "$HOME/Applications/Pim.app"|"$HOME/Applications/Typing Assistant.app"|"$TMPDIR"/typing-assistant-release.*/extract)
        mv "$1" "$(mktemp -d "$TMPDIR/trash.XXXXXX")/" ;;
      *) exit 1 ;;
    esac ;;
  open) echo "$1" > "$HOME/launched" ;;
  log) echo "lifecycle pid=4242 build=$(git rev-list --count HEAD) commit=$(git rev-parse --short HEAD) accessibilityTrusted=true eventTap=${TAP:-true}" ;;
esac
STUB
chmod +x "$fixture/bin/stub"
for command in date pgrep ps codesign trash open log; do ln -s stub "$fixture/bin/$command"; done

expect_blocked() {
  if sh scripts/install-fixture.sh "$@" > "$fixture/blocked" 2>&1; then
    echo "unexpected success outside primary main: $*" >&2
    exit 1
  fi
  grep -Fq -- '--allow-worktree' "$fixture/blocked"
}

git switch -qc feature
expect_blocked
expect_blocked --allow-downgrade
expect_blocked --quit
sh scripts/install-fixture.sh --no-install
git worktree add -q "$fixture/linked main" main
cp scripts/install-fixture.sh scripts/package-app.sh "$fixture/linked main/scripts/"
(
  cd "$fixture/linked main"
  expect_blocked
  expect_blocked --quit
  sh scripts/install-fixture.sh --no-install
)
git switch -q --detach
expect_blocked
test ! -e "$app"
sh scripts/install-fixture.sh --allow-worktree > "$fixture/trial"
grep -Fxq installed "$fixture/trial"
mv "$app" "$fixture/trial.app"
mv "$HOME/launched" "$fixture/trial-launch"
git -C "$fixture/linked main" switch -q --detach
git switch -q main
echo 'Blocked feature, detached HEAD and linked main installs. Explicit trial passed.'

# First install has no archive, even if the environment already has a variable called zip.
touch "$HOME/unrelated.zip"
zip="$HOME/unrelated.zip" sh scripts/install-fixture.sh > "$fixture/first"
test -f "$HOME/unrelated.zip"
test -d "$app"
rm "$HOME/launched"
printf 'old app\n' > "$app/Contents/marker"
if TAP=false sh scripts/install-fixture.sh > "$fixture/failure" 2>&1; then exit 1; fi
grep -Fq 'rollback:' "$fixture/failure"
failed_zip=$(sed -n 's/^archive verified: //p' "$fixture/failure")
test -f "$failed_zip"
sh scripts/install-fixture.sh --verify > "$fixture/recheck"
test -f "$failed_zip"
rm "$HOME/launched"
sh scripts/install-fixture.sh > "$fixture/success"
grep -Fxq installed "$fixture/success"
success_zip=$(sed -n 's/^archive verified: //p' "$fixture/success")
test -n "$success_zip"
test "$success_zip" != "$failed_zip"
test ! -e "$success_zip"
test -f "$failed_zip"
test "$(find "$backups" -name '*.zip' -type f | wc -l | tr -d ' ')" = 1
ditto -x -k "$failed_zip" "$fixture/recovered"
grep -Fxq 'old app' "$fixture/recovered/Pim.app/Contents/marker"
echo 'Successful upgrade removed only its own ZIP. Failed upgrade kept a restorable ZIP.'

# A rename must back up the original name, refuse collisions and launch only Pim.
ditto "$app" "$legacy"
if sh scripts/install-fixture.sh > "$fixture/conflict" 2>&1; then exit 1; fi
grep -Fq 'both ' "$fixture/conflict"
test -d "$legacy"
mv "$app" "$fixture/aside"
echo "$legacy" > "$HOME/launched"
echo legacy > "$legacy/Contents/marker"
sh scripts/install-fixture.sh > "$fixture/migration"
test ! -e "$legacy"
test -d "$app"
sh scripts/install-fixture.sh --verify
migration_zip=$(sed -n 's/^migration backup retained: //p' "$fixture/migration")
ditto -x -k "$migration_zip" "$fixture/rollback"
grep -Fxq legacy "$fixture/rollback/Typing Assistant.app/Contents/marker"
"$plist" -c 'Set :TACommitHash stale' "$app/Contents/Info.plist"
if sh scripts/install-fixture.sh --verify > "$fixture/mismatch" 2>&1; then exit 1; fi
grep -Fq 'does not match HEAD' "$fixture/mismatch"
echo 'Rename preserved a restorable legacy bundle and rejected collisions and stale builds.'

# A matching build and commit must not conceal the wrong version in Settings.
"$plist" -c "Set :TACommitHash $(git rev-parse --short HEAD)" "$app/Contents/Info.plist"
"$plist" -c 'Set :CFBundleShortVersionString 99.98.97' "$app/Contents/Info.plist"
if sh scripts/install-fixture.sh --verify > "$fixture/wrong-version" 2>&1; then
  echo "verification accepted an installed version that differs from HEAD" >&2
  exit 1
fi
grep -Fq 'does not match HEAD' "$fixture/wrong-version"
"$plist" -c "Set :CFBundleShortVersionString $version" "$app/Contents/Info.plist"

# The local version belongs to the commit, not to the number of package attempts.
commit_fixture() {
  git add -- Resources/Info.plist
  git -c user.name=Fixture -c user.email=fixture@example.invalid commit --allow-empty -qm "$1"
}
commit_fixture "unchanged version"
printf 'echo called >> "$HOME/packaged"\n' > scripts/package-app.sh
if sh scripts/install-fixture.sh > "$fixture/unchanged" 2>&1; then
  echo "installation accepted a new commit without a version bump" >&2
  exit 1
fi
grep -Fq 'bump' "$fixture/unchanged"
test ! -e "$HOME/packaged"
test -d "$app"
echo 'Unchanged local versions and mismatched installed versions were rejected.'

# Check numeric ordering across 9 -> 10 and the reset of lower components.
"$plist" -c 'Set :CFBundleShortVersionString 2.9.9' Resources/Info.plist
commit_fixture "set test baseline"
for pair in patch:2.9.10 minor:2.10.0 major:3.0.0; do
  part=${pair%:*}
  next=${pair#*:}
  sh scripts/install-fixture.sh --bump "$part" > "$fixture/bump"
  sh scripts/install-fixture.sh --bump "$part" > "$fixture/retry"
  cmp "$fixture/bump" "$fixture/retry"
  test "$("$plist" -c 'Print :CFBundleShortVersionString' Resources/Info.plist)" = "$next"
  git diff --cached --quiet
  if sh scripts/install-fixture.sh > "$fixture/dirty" 2>&1; then exit 1; fi
  grep -Fq 'commit the version bump' "$fixture/dirty"
  commit_fixture "bump $part"
  cp Resources/Info.plist "$bundle/Info.plist"
  "$plist" -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$bundle/Info.plist"
  "$plist" -c "Add :TACommitHash string $(git rev-parse --short HEAD)" "$bundle/Info.plist"
  sh scripts/install-fixture.sh > "$fixture/installed"
  sh scripts/install-fixture.sh --verify > "$fixture/verified"
  grep -Fq "version $next build" "$fixture/verified"
  # An installed trial passes for no release, and keeps none away.
  "$plist" -c "Set :CFBundleVersion $(git rev-list --count HEAD).2" "$app/Contents/Info.plist"
  if sh scripts/install-fixture.sh --verify > "$fixture/trial" 2>&1; then exit 1; fi
  sh scripts/install-fixture.sh > "$fixture/reinstalled"
  grep -Fq "version $next build" "$fixture/reinstalled"
done
"$plist" -c 'Set :CFBundleShortVersionString 2.99.99' Resources/Info.plist
if sh scripts/install-fixture.sh --bump patch > "$fixture/edited" 2>&1; then exit 1; fi
grep -Fq 'version already edited' "$fixture/edited"
test "$("$plist" -c 'Print :CFBundleShortVersionString' Resources/Info.plist)" = "2.99.99"
commit_fixture "regressed version"
if sh scripts/install-fixture.sh > "$fixture/regressed" 2>&1; then exit 1; fi
grep -Fq 'must be newer' "$fixture/regressed"
echo 'Local PATCH, MINOR and MAJOR bumps, retries and downgrade checks passed.'
