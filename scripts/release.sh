#!/bin/sh
# Keep a verified rollback ZIP until the installed app passes its lifecycle checks.
# Modes and rollback are described in scripts/README.md.
set -eu
cd "$(dirname "$0")/.."

app="/Applications/Pim.app"
legacy="/Applications/Typing Assistant.app"
previous="$app"
if [ -d "$legacy" ]; then previous="$legacy"; fi
previous_name=${previous##*/}
exe="$app/Contents/MacOS/TypingAssistant"
dist="dist/Pim.app"
bundle_id=dev.earthknow.TypingAssistant
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
backups="$HOME/Library/Application Support/TypingAssistant/Backups"
work=$(mktemp -d "${TMPDIR:-/tmp}/typing-assistant-release.XXXXXX")
# Printed on any failure or interrupt once the installed app has been quit or moved.
hint=""

cleanup() {
  status=$?
  # A leftover extracted backup is a runnable copy with the same bundle identifier.
  if [ -d "$work/extract" ]; then
    "$lsregister" -u "$work/extract/$previous_name" 2>/dev/null || :
    /usr/bin/trash "$work/extract" 2>/dev/null || :
  fi
  rm -f "$work"/* 2>/dev/null || :
  rmdir "$work" 2>/dev/null || :
  if [ "$status" != 0 ] && [ -n "$hint" ]; then printf '%s\n' "$hint" >&2; fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage() {
  echo "usage: sh scripts/release.sh [--allow-downgrade] [--allow-worktree] | --bump patch|minor|major | --dry-run | --no-install | --quit [--allow-worktree] | --verify | --requirement <app> | --publish [--confirm-publish]" >&2
  exit 2
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || :; }

version_at() {
  git show "$1:Resources/Info.plist" | plutil -extract CFBundleShortVersionString raw -o - -
}

valid_version() {
  awk -v v="$1" 'BEGIN { exit v !~ /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/ }'
}

# Base the bump on the commit, so retrying the same command cannot bump twice.
bump_version() {
  case "$1" in patch|minor|major) ;; *) usage ;; esac
  base=$(version_at HEAD)
  valid_version "$base" || die "expected MAJOR.MINOR.PATCH in HEAD"
  next=$(echo "$base" | awk -F. -v part="$1" '{
    if (part == "major") print ($1 + 1) ".0.0"
    else if (part == "minor") print $1 "." ($2 + 1) ".0"
    else print $1 "." $2 "." ($3 + 1)
  }')
  current=$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)
  if [ "$current" != "$next" ]; then
    [ "$current" = "$base" ] || die "version already edited to $current; expected $base or $next"
    # Keep the source plist's formatting and all unrelated edits intact.
    NEXT="$next" /usr/bin/perl -0777 -pi -e '
      s{(<key>CFBundleShortVersionString</key>\s*<string>)[0-9.]+(</string>)}{${1}$ENV{NEXT}$2}
    ' Resources/Info.plist
    [ "$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)" = "$next" ] \
      || die "could not update Resources/Info.plist"
  fi
  echo "version: $next"
}

require_bump() {
  valid_version "$2" || die "invalid previous version '$2'"
  awk -v v="$1" -v old="$2" 'BEGIN {
    split(v, a, /[.]/); split(old, b, /[.]/)
    for (i = 1; i <= 3; i++) if (a[i] != b[i]) exit !(a[i] > b[i])
    exit 1
  }' || die "bump CFBundleShortVersionString before installing a new commit ($1 must be newer than $2)"
}

# Only the `designated =>` line: codesign writes the path-specific `Executable=` line to stderr.
requirement() {
  codesign -d -r- "$1" > "$work/requirement" 2>/dev/null || return 1
  line=$(grep '^designated => ' "$work/requirement" | head -n 1 || :)
  if [ -z "$line" ] || [ "$line" = "designated => " ]; then return 1; fi
  printf '%s\n' "$line"
}

# One "<pid> <executable path>" line per running Pim, whatever its bundle path.
instances() {
  for pid in $(pgrep -x TypingAssistant || :); do
    path=$(ps -o comm= -p "$pid" || :)
    if [ -n "$path" ]; then printf '%s %s\n' "$pid" "$path"; fi
  done
}

registered() {
  "$lsregister" -dump > "$work/lsregister-dump"
  awk -v id="$bundle_id" '
    /^-----/ { path = "" }
    /^path:/ { path = $0; sub(/^path:[ ]+/, "", path); sub(/ \(0x[0-9a-f]+\)$/, "", path) }
    /^identifier:/ {
      value = $0; sub(/^identifier:[ ]+/, "", value)
      if (value == id && path != "") print path
    }' "$work/lsregister-dump" | sort -u
}

# Waits for a PID to exit, $2 ticks of half a second.
wait_gone() {
  ticks=0
  while kill -0 "$1" 2>/dev/null; do
    if [ "$ticks" -ge "$2" ]; then return 1; fi
    sleep 0.5
    ticks=$((ticks + 1))
  done
}

# Upgrading a legacy build may leave its Ollama child; only stop that child, never a service.
# Current builds use Apple Translation and do not start a child process.
quit_all() {
  for pid in $(pgrep -x TypingAssistant || :); do
    : > "$work/children"
    for child in $(pgrep -P "$pid" || :); do
      name=$(ps -o comm= -p "$child" || :)
      if [ -n "$name" ]; then printf '%s\t%s\n' "$child" "$(basename "$name")" >> "$work/children"; fi
    done
    kill -TERM "$pid" 2>/dev/null || continue
    wait_gone "$pid" 20 || die "Pim (pid $pid) is still running 10 s after SIGTERM; quit it from the menu bar, then run again"
    while IFS="$(printf '\t')" read -r child name; do
      if wait_gone "$child" 10; then continue; fi
      now=$(ps -o comm= -p "$child" || :)
      if [ "$name" = ollama ] && [ -n "$now" ] && [ "$(basename "$now")" = ollama ]; then
        kill -TERM "$child" 2>/dev/null || :
      fi
    done < "$work/children"
    echo "quit: pid $pid"
  done
}

# Exactly one instance, running from /Applications.
check_instances() {
  instances > "$work/instances"
  while read -r pid path; do
    [ "$path" = "$previous/Contents/MacOS/TypingAssistant" ] || die "Unexpected Pim process: $path (pid $pid); quit it first"
  done < "$work/instances"
  [ "$(wc -l < "$work/instances" | tr -d ' ')" -le 1 ] || die "more than one Pim runs from /Applications"
}

# Prints installed or failed. Expected build and commit come from $1 (a bundle path).
verify() {
  expected_version=$(plist "$1" CFBundleShortVersionString)
  build=$(plist "$1" CFBundleVersion)
  commit=$(plist "$1" TACommitHash)
  pid=""
  line=""
  deadline=$(($(date +%s) + 20))
  while :; do
    instances > "$work/instances"
    if [ "$(wc -l < "$work/instances" | tr -d ' ')" = 1 ] && [ "$(cut -d ' ' -f 2- "$work/instances")" = "$exe" ]; then
      pid=$(cut -d ' ' -f 1 "$work/instances")
      log show --last 15m --predicate "subsystem == \"$bundle_id\" AND category == \"lifecycle\" AND processIdentifier == $pid" > "$work/lifecycle" 2>&1 || :
      line=$(grep "lifecycle pid=$pid " "$work/lifecycle" | tail -n 1 || :)
      if [ -n "$line" ]; then break; fi
    else
      pid=""
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then break; fi
    sleep 1
  done
  reason=""
  if [ -z "$pid" ]; then
    reason="expected exactly one Pim process, running from /Applications"
  elif [ "$(plist "$app" CFBundleShortVersionString)" != "$expected_version" ] ||
       [ "$(plist "$app" CFBundleVersion)" != "$build" ] || [ "$(plist "$app" TACommitHash)" != "$commit" ]; then
    reason="/Applications does not match version $expected_version build $build commit $commit"
  elif [ -z "$line" ]; then
    reason="no lifecycle line from pid $pid in the last 15 minutes. Open Pim Settings to refresh the status, then run --verify again."
  else
    case $line in
      *"build=$build commit=$commit accessibilityTrusted=true eventTap=true"*) ;;
      *) reason="pid $pid logged: ${line#*lifecycle }" ;;
    esac
  fi
  if [ -n "$reason" ]; then
    echo failed
    die "$reason"
  fi
  echo "verified: pid $pid version $(plist "$app" CFBundleShortVersionString) build $build commit $commit accessibilityTrusted=true eventTap=true"
  echo installed
}

# Guard modes that touch /Applications: only the primary checkout on refs/heads/main.
require_primary_checkout() {
  [ "$allow_worktree" != 1 ] || return 0
  git_dir=$(git rev-parse --absolute-git-dir 2>/dev/null) \
    || die "cannot determine the Git directory; pass --allow-worktree to override"
  common_dir=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
    || die "cannot determine the Git common directory; pass --allow-worktree to override"
  [ "$git_dir" = "$common_dir" ] \
    || die "refusing to run in a linked Git worktree; pass --allow-worktree to override"
  branch=$(git symbolic-ref --quiet HEAD 2>/dev/null) \
    || die "refusing to run on a detached HEAD; check out refs/heads/main or pass --allow-worktree"
  [ "$branch" = refs/heads/main ] \
    || die "refusing to run on $branch; check out refs/heads/main or pass --allow-worktree"
}

dry_run() {
  echo "version: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
  echo "build: $(git rev-list --count HEAD)"
  echo "source identity: $(sh scripts/source-identity.sh)"
  echo "branch: $(git rev-parse --abbrev-ref HEAD)"
  if [ -d "$previous" ]; then
    echo "installed: $previous $(plist "$previous" CFBundleShortVersionString) build $(plist "$previous" CFBundleVersion) commit $(plist "$previous" TACommitHash)"
    echo "installed $(requirement "$previous" || echo "designated => (none)")"
  else
    echo "installed: none"
  fi
  instances > "$work/instances"
  while read -r pid path; do echo "running: pid $pid $path"; done < "$work/instances"
  registered > "$work/registered"
  while IFS= read -r path; do echo "registered: $path"; done < "$work/registered"
}

install() {
  zip=""
  for path in "$app" "$legacy"; do
    [ ! -L "$path" ] || die "refusing to replace symlink: $path"
    if [ -e "$path" ] && [ "$(plist "$path" CFBundleIdentifier)" != "$bundle_id" ]; then
      die "another application already occupies $path"
    fi
  done
  if [ -d "$app" ] && [ -d "$legacy" ]; then
    die "both $app and $legacy exist; keep only the intended installation before upgrading"
  fi
  version=$(version_at HEAD)
  valid_version "$version" || die "expected MAJOR.MINOR.PATCH in HEAD"
  [ "$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)" = "$version" ] \
    || die "commit the version bump with the task before installing"
  if [ "$allow_downgrade" != 1 ] && git rev-parse --verify --quiet HEAD^ >/dev/null; then
    require_bump "$version" "$(version_at HEAD^)"
  fi
  build=$(git rev-list --count HEAD)
  check_instances
  if [ -d "$previous" ] && [ "$allow_downgrade" != 1 ]; then
    installed_build=$(plist "$previous" CFBundleVersion)
    installed_build=${installed_build%%.*} # A trial is 371.2.
    installed_commit=$(plist "$previous" TACommitHash)
    case $installed_build in
      '' | *[!0-9]*) die "installed build '$installed_build' is not a number; pass --allow-downgrade to replace it" ;;
    esac
    [ "$installed_build" -le "$build" ] || die "installed build $installed_build is newer than $build; pass --allow-downgrade to replace it"
    git merge-base --is-ancestor "${installed_commit%%-dirty*}" HEAD 2>/dev/null \
      || die "installed commit $installed_commit is not an ancestor of HEAD; pass --allow-downgrade to replace it"
    if [ "${installed_commit%%-dirty*}" != "$(git rev-parse --short HEAD)" ]; then
      require_bump "$version" "$(plist "$previous" CFBundleShortVersionString)"
    fi
  fi
  sh scripts/package-app.sh
  [ "$(plist "$dist" CFBundleShortVersionString)" = "$version" ] || die "packaged version differs from HEAD"
  check_instances

  if [ -d "$previous" ]; then
    requirement "$previous" > "$work/requirement-installed" || die "cannot read the installed designated requirement; nothing was changed"
    requirement "$dist" > "$work/requirement-dist" || die "cannot read the new designated requirement; nothing was changed"
    if ! cmp -s "$work/requirement-installed" "$work/requirement-dist"; then
      cat >&2 <<EOF
error: the new build is signed with a different identity, so macOS would not trust it for Accessibility.
installed $(cat "$work/requirement-installed")
new       $(cat "$work/requirement-dist")
Nothing was changed. To change the certificate on purpose:
  1. sh scripts/release.sh --quit
  2. /usr/bin/trash "$previous"
  3. ditto "$dist" "$app"
  4. open "$app"
  5. In System Settings > Privacy & Security > Accessibility, remove Pim and add it again.
     From macOS 27.3 this is System & App Protection Override. Remove Pim with -, add it with +
     and choose Override System Protections. With Choose Apps the last step fails.
  6. Open Pim Settings and wait for Granted. If shortcuts failed to start, click Retry.
  7. sh scripts/release.sh --verify
EOF
      exit 1
    fi
  fi

  if [ -d "$previous" ]; then
    hint="nothing in /Applications changed; start the installed app again with: open \"$previous\""
  fi
  quit_all

  if [ -d "$previous" ]; then
    mkdir -p "$backups"
    # A retry can start in the same second. Never reuse a failed install's archive.
    zip="$backups/${previous_name%.app}-$(plist "$previous" CFBundleShortVersionString)-$(plist "$previous" CFBundleVersion)-$(plist "$previous" TACommitHash)-$(date +%Y%m%d-%H%M%S)-${work##*.}.zip"
    (umask 077; set -C; : > "$zip") || die "cannot reserve a new backup archive: $zip"
    ditto -c -k --keepParent "$previous" "$zip" || die "cannot write the backup archive $zip"
    mkdir "$work/extract"
    ditto -x -k "$zip" "$work/extract" || die "cannot extract the backup archive $zip"
    codesign --verify --strict --deep "$work/extract/$previous_name" || die "the backup archive does not verify: $zip"
    diff -rq "$work/extract/$previous_name" "$previous" > "$work/archive-diff" 2>&1 || :
    if [ -s "$work/archive-diff" ]; then
      cat "$work/archive-diff" >&2
      die "the backup archive differs from the installed app: $zip"
    fi
    "$lsregister" -u "$work/extract/$previous_name" 2>/dev/null || :
    /usr/bin/trash "$work/extract"
    echo "archive verified: $zip"
    hint="rollback: sh scripts/release.sh --quit; /usr/bin/trash \"$app\"; ditto -x -k \"$zip\" /Applications; open \"$previous\""
    /usr/bin/trash "$previous"
  fi

  ditto "$dist" "$app"
  codesign --verify --strict "$app" || die "the installed copy does not verify"
  registered > "$work/registered"
  while IFS= read -r path; do
    if [ "$path" != "$app" ]; then "$lsregister" -u "$path" 2>/dev/null || :; fi
  done < "$work/registered"
  open "$app"
  verify "$dist"
  hint=""
  if [ "$previous" = "$legacy" ]; then
    echo "migration backup retained: $zip"
  elif [ -n "$zip" ]; then
    rm -f "$zip" || die "installed successfully but could not remove the temporary backup: $zip"
  fi
}

publish() {
  version=$(plist "$dist" CFBundleShortVersionString)
  build=$(plist "$dist" CFBundleVersion)
  commit=$(plist "$dist" TACommitHash)
  identity=$(sh scripts/source-identity.sh)
  head=$(git rev-parse HEAD)
  if ! valid_version "$version"; then
    die "expected a release version in MAJOR.MINOR.PATCH format, got '$version'"
  fi
  [ "$version" = "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)" ] \
    || die "dist version $version differs from Resources/Info.plist; rebuild the app before publishing"
  tag="v$version"
  dmg="dist/Pim-$version-$build.dmg"
  failures=0
  result() {
    if [ "$1" = 0 ]; then echo "ok: $2"; else echo "FAIL: $2"; failures=$((failures + 1)); fi
  }
  case $commit in '' | *-dirty*) status=1 ;; *) status=0 ;; esac
  result "$status" "dist bundle commit has no -dirty: '${commit}'"
  case $identity in *-dirty*) status=1 ;; *) status=0 ;; esac
  result "$status" "source identity has no -dirty (covers untracked and ignored inputs): $identity"
  if [ "$commit" = "$identity" ] && [ "$build" = "$(git rev-list --count HEAD)" ]; then status=0; else status=1; fi
  result "$status" "dist bundle was built from HEAD: build $build commit $commit"
  if [ -f "$dmg" ] && (cd dist && shasum -a 256 -c "${dmg#dist/}.sha256") > "$work/checksum" 2>&1; then
    status=0
  else
    status=1
  fi
  result "$status" "DMG matches its checksum: $dmg"
  remote=$(git ls-remote origin refs/heads/main 2>/dev/null | cut -f 1 || :)
  if [ "$remote" = "$head" ]; then status=0; else status=1; fi
  result "$status" "origin/main equals HEAD $head (origin/main is ${remote:-unknown})"
  remote_tag=$(git ls-remote --tags origin "refs/tags/$tag" 2>/dev/null || echo unknown)
  if [ -z "$remote_tag" ]; then status=0; else status=1; fi
  result "$status" "tag $tag is absent on origin"
  if gh auth status > /dev/null 2>&1; then status=0; else status=1; fi
  result "$status" "gh is authenticated"
  notes="$work/release-notes.md"
  printf 'Pim %s build %s, built from %s.\n' "$version" "$build" "$commit" > "$notes"
  echo "command: gh release create \"$tag\" \"$dmg\" \"$dmg.sha256\" --target $head --prerelease --title \"Pim $version\" --notes-file \"$notes\""
  [ "$failures" = 0 ] || die "$failures publish precondition(s) failed; nothing was published"
  if [ "$confirm" != 1 ]; then
    echo "not published: pass --confirm-publish to run the command"
    return
  fi
  gh release create "$tag" "$dmg" "$dmg.sha256" --target "$head" --prerelease \
    --title "Pim $version" --notes-file "$notes"
}

mode=install
allow_downgrade=0
allow_worktree=0
confirm=0
target=""
# Exactly one mode: a second one is an error, so `--dry-run --quit` never quits anything.
set_mode() {
  [ "$mode" = install ] || usage
  mode=$1
}
while [ $# -gt 0 ]; do
  case $1 in
    --bump)
      [ $# -ge 2 ] || usage
      set_mode bump
      target=$2
      shift
      ;;
    --dry-run) set_mode dry-run ;;
    --no-install) set_mode no-install ;;
    --quit) set_mode quit ;;
    --verify) set_mode verify ;;
    --publish) set_mode publish ;;
    --confirm-publish) confirm=1 ;;
    --allow-downgrade) allow_downgrade=1 ;;
    --allow-worktree) allow_worktree=1 ;;
    --requirement)
      [ $# -ge 2 ] || usage
      set_mode requirement
      target=$2
      shift
      ;;
    *) usage ;;
  esac
  shift
done
if [ "$confirm" = 1 ] && [ "$mode" != publish ]; then usage; fi
if [ "$allow_downgrade" = 1 ] && [ "$mode" != install ]; then usage; fi
if [ "$allow_worktree" = 1 ] && [ "$mode" != install ] && [ "$mode" != quit ]; then usage; fi

case $mode in
  bump) bump_version "$target" ;;
  dry-run) dry_run ;;
  no-install) sh scripts/package-app.sh ;;
  quit) require_primary_checkout; quit_all ;;
  verify)
    if [ "$(plist "$app" CFBundleShortVersionString)" != "$(version_at HEAD)" ] ||
       [ "$(plist "$app" CFBundleVersion)" != "$(git rev-list --count HEAD)" ] ||
       [ "$(plist "$app" TACommitHash)" != "$(git rev-parse --short HEAD)" ]; then
      echo failed
      die "$app does not match HEAD"
    fi
    verify "$app" ;;
  requirement) requirement "$target" || die "no designated requirement for $target" ;;
  publish) publish ;;
  install) require_primary_checkout; install ;;
esac
