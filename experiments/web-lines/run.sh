#!/bin/bash
# Runs the browser test on a virtual Mac: run.sh <part>. Parts: rehearsal, full-1, full-2.
# It types into the app in front, installs browsers and starts them, so it refuses any other Mac.
# It only writes lines. report.sh reads them, in a step of its own, also when this one was cut off.
set -euo pipefail
case "$(sysctl -n hw.model)" in VirtualMac*) ;; *) echo "Only for a virtual Mac that nobody works on."; exit 2 ;; esac
part=${1:?rehearsal, full-1 or full-2}
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
work=${RUNNER_TEMP:-$(mktemp -d)}/web-lines
mac="macOS $(sw_vers -productVersion)"
major=$(sw_vers -productVersion | cut -d. -f1)
before=0b98add45030bb7a69c16ef695beddb9f4e84006
reviewed=13fb79f891769f5f9496a350b12e57429db1fba3
mkdir -p "$work"
log=$work/lines.log
: > "$log"
say() { echo "$(date +%H:%M:%S) $*"; }
# Chrome brings a new version of itself along while it runs. All versions of the code have to see the
# same browser, so nobody can change these programs any more.
for app in "Google Chrome" "Microsoft Edge"; do
  [ ! -d "/Applications/$app.app" ] || sudo chflags -R schg "/Applications/$app.app"
done
# Every line also goes out at once, so that it is there even if this Mac is lost.
tail -n +1 -f "$log" &
trap 'sleep 1; kill '$!' 2> /dev/null || true' EXIT

# The browsers of each part. A job may take 45 minutes, so the full run is divided. What is compared
# with each other stays in one job.
steps=
case $part in
  rehearsal)
    steps=0,2,7,8,12,17
    older="chrome safari obsidian" now="chrome edge-dev edge electron safari obsidian" ;;
  full-1) older="chrome safari" now="chrome safari" ;;
  full-2)
    older=obsidian now="edge electron obsidian"
    [ "$major" -lt 27 ] || now="edge-dev obsidian" ;;
  *) echo "There is no part $part."; exit 2 ;;
esac

echo "$steps" > "$work/steps"

say "Downloads"
(
  cd "$here"
  npm ci --no-audit --no-fund --loglevel=error
  # The package brings no program along. This one fetches it and checks its sum.
  npx --no install-electron
  npm run --silent build
) > "$work/npm.log" 2>&1 &
npm=$!
# Chromium 161. Microsoft names the sums at https://edgeupdates.microsoft.com/api/products. Chrome beta
# has only an address whose file changes.
[[ $now != *edge-dev* ]] || (
  curl -fsSL --retry 3 --max-time 300 -o "$work/edge-dev.pkg" \
    https://msedge.sf.dl.delivery.mp.microsoft.com/filestreamingservice/files/4e3ee476-4ea9-4d25-8e2a-7d86e3fa0e36/MicrosoftEdgeDev-161.0.4465.0.pkg
  printf '%s  %s\n' dc6af45589046050ec5021108ed3a1d21ed5368cbc2547c868f6a973a901c29a "$work/edge-dev.pkg" | shasum -a 256 -c -
  sudo installer -pkg "$work/edge-dev.pkg" -target /
) > "$work/edge-dev.log" 2>&1 &
edge_dev=$!
# Obsidian is free for every purpose and needs no account. The released app is used as it is.
[[ $now != *obsidian* ]] || (
  curl -fsSL --retry 3 --max-time 300 -o "$work/obsidian.dmg" \
    https://github.com/obsidianmd/obsidian-releases/releases/download/v1.16.2/Obsidian-1.16.2.dmg
  printf '%s  %s\n' fbe15c03e21526a54c8a770de4abbb3fa8b9771bdb8db5a6084c6b0ec50ec81c "$work/obsidian.dmg" | shasum -a 256 -c -
  mkdir "$work/image"
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/image" "$work/obsidian.dmg"
  cp -R "$work/image/Obsidian.app" /Applications/
  hdiutil detach -quiet "$work/image" || true
) > "$work/obsidian.log" 2>&1 &
obsidian=$!

say "Builds"
cd "$root"
sh scripts/build-rust.sh > "$work/rust.log" 2>&1 || { tail -30 "$work/rust.log"; exit 1; }
PIM_ISOLATED_MAC=1 sh scripts/prepare-test-display.sh
tree=$work/tree
mkdir -p "$tree"
# Puts one version of the code into the build folder, with this probe as its only test. Files that
# are equal keep their dates, so the next build is short.
place() { # <commit> <before or now>
  local source=$work/source
  rm -rf "$source"
  mkdir -p "$source"
  git archive "$1" | tar -x -C "$source"
  local tests=$source/Tests/TypingAssistantCoreTests
  find "$tests" -name '*.swift' -delete
  cp "$here/Probe/WebLinesProbe.swift" "$here/Probe/$2/Rule.swift" "$tests/"
  rsync -rlp --checksum --delete --exclude /.build "$source/" "$tree/"
  mkdir -p "$tree/.build"
  rsync -a "$root/.build/rust" "$tree/.build/"
}
build() {
  # With CI set, a warning would end the build of older code.
  (cd "$tree" && env -u CI swift build --build-tests) > "$work/build.log" 2>&1 || {
    grep -E "error:" "$work/build.log" | sort -u | head -30
    exit 1
  }
}
say "Build before"
place "$before" before
build
say "The other programs"
wait "$npm" || { cat "$work/npm.log"; exit 1; }
wait "$edge_dev" || { cat "$work/edge-dev.log"; exit 1; }
wait "$obsidian" || { cat "$work/obsidian.log"; exit 1; }
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

write_cases() { # <code> <browser>
  CODE=$1 BROWSER=$2 STEPS=$steps python3 - "$here" <<'PY'
import json, os, sys
sys.path.insert(0, sys.argv[1])
sys.dont_write_bytecode = True
import cases
steps = os.environ["STEPS"].split(",") if os.environ["STEPS"] else None
print(json.dumps([
    way for way in cases.ways()
    if os.environ["BROWSER"] in way["browsers"] and os.environ["CODE"] in way["code"]
    and (steps is None or way["step"] in steps)
]))
PY
}

port=9420
try() { # <code> <browser>
  local code=$1 browser=$2 program arguments note=null server address
  port=$((port + 1))
  address="http://127.0.0.1:$port/"
  local profile=$work/profile-$port
  local flags="\"--user-data-dir=$profile\", \"--no-first-run\", \"--no-default-browser-check\", \"--use-mock-keychain\", \"--window-size=1100,800\", \"--window-position=40,60\""
  arguments="[$flags, \"$address\"]"
  case $browser in
    chrome) program=$chrome ;;
    edge-dev) program="/Applications/Microsoft Edge Dev.app/Contents/MacOS/Microsoft Edge Dev" ;;
    edge) program="/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge" ;;
    electron)
      program=$here/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron
      arguments="[\"$here/electron\", \"$address\"]" ;;
    safari) program=/Applications/Safari.app/Contents/MacOS/Safari arguments="[\"$address\"]" ;;
    obsidian)
      program=/Applications/Obsidian.app/Contents/MacOS/Obsidian arguments="[]"
      sh "$here/vault.sh" "$work/vault"
      note="\"$work/vault/Note.md\"" ;;
  esac
  say "$code in $browser"
  write_cases "$code" "$browser" > "$work/cases.json"
  cat > "$work/job.json" <<JSON
{"mac": "$mac", "code": "$code", "browser": "$browser", "address": "$address", "program": "$program",
 "arguments": $arguments, "cases": "$work/cases.json", "log": "$log", "minutes": 20, "note": $note}
JSON
  python3 "$here/server.py" "$port" &
  server=$!
  # A browser that asks too early shows an error page, and Electron never asks again.
  for _ in $(seq 150); do nc -z 127.0.0.1 "$port" 2> /dev/null && break; sleep 0.2; done
  # A browser that does not work must not end the run of the others. The judge sees what is missing.
  # The probe is the only test in this folder.
  (cd "$tree" && PIM_WEB_LINES=$work/job.json env -u CI swift test --skip-build --no-parallel) \
    > "$work/test.log" 2>&1 || say "$code in $browser ended with an error"
  grep -v "^LINE" "$work/test.log" | tail -15 || true
  kill "$server" 2> /dev/null || true
  wait "$server" 2> /dev/null || true
}
plan() { echo "LINE {\"kind\": \"plan\", \"mac\": \"$mac\", \"code\": \"$1\", \"browser\": \"$2\"}" >> "$log"; }
for browser in $older; do plan before "$browser"; done
[[ $older != *chrome* ]] || plan reviewed chrome
for browser in $now; do plan now "$browser"; done

for browser in $older; do try before "$browser"; done
if [[ $older == *chrome* ]]; then
  say "Build reviewed"
  place "$reviewed" before
  build
  try reviewed chrome
fi
say "Build now"
place HEAD now
build
for browser in $now; do try now "$browser"; done
