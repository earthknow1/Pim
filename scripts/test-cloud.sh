#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
if [ "${1:-}" = --results ] && [ "$#" = 2 ]; then
    id=$2
elif [ "$#" = 0 ]; then
    # Grok automatically pushes dirty changes. Only submit reviewed remote commits.
    changes=$(git status --porcelain --untracked-files=all)
    if [ -n "$changes" ]; then
        echo "Dirty checkout. Use a clean checkout of the reviewed remote commit." >&2
        exit 1
    fi
    branch=$(git symbolic-ref --short HEAD)
    sha=$(git rev-parse HEAD)
    remote=$(git ls-remote --exit-code origin "refs/heads/$branch")
    [ "${remote%%[[:space:]]*}" = "$sha" ] || { echo "HEAD must match origin/$branch" >&2; exit 1; }
    job=$(grok cloud send --model "${PIM_GROK_MODEL:-default}" --format json -m "Test only on an isolated macOS VM. Verify Darwin first. Target commit: $sha. If HEAD differs, git fetch --no-tags origin $sha and git worktree add --detach a new temporary directory at $sha, then run from that directory. If origin cannot fetch, fetch that exact SHA from the public https://github.com/earthknow1/Pim.git without credentials. Verify git rev-parse HEAD equals $sha and checkout is clean before testing. Stop if verification fails. No edits, commits, pushes or PRs. Use synthetic data only. Ensure stable rustup Rust with clippy and rustfmt is available. Run PIM_TEST_SMALL_DISPLAY=1 PIM_ISOLATED_MAC=1 sh scripts/test-isolated.sh with a 20 minute timeout. Report SHA, OS, display, test counts, failures and skipped checks. Do not change display requirements or tests if a check fails. Check Accessibility trust without requesting permissions. End with PIM_TEST_PASS only on exit 0 and all suites executed, otherwise PIM_TEST_FAIL.")
    echo "$job" >&2
    id=$(printf '%s' "$job" | python3 -c 'import json,sys; print(json.load(sys.stdin)["bcId"])')
    [ -n "$id" ] || exit 1
else
    echo "Usage: $0 [--results bc-ID]" >&2
    exit 2
fi
echo "Resume with: sh scripts/test-cloud.sh --results $id" >&2
for attempt in $(seq 1 120); do
    state=$(grok cloud get "$id" | python3 -c 'import json,sys; print(json.load(sys.stdin)["status"])')
    case "$state" in
        FINISHED|FAILED|ERROR|CANCELLED|KILLED|STOPPED) break ;;
        *) echo "$state" >&2; sleep 15 ;;
    esac
done
report=$(grok cloud transcript --stdout "$id")
printf '%s\n' "$report" | python3 -c '
import json, sys
messages = [json.loads(line) for line in sys.stdin if line.strip()]
texts = [item["text"] for msg in messages if msg.get("role") == "assistant"
         for item in msg["message"]["content"] if item.get("type") == "text"]
print(texts[-1] if texts else "No assistant report")
sys.exit(0 if texts and texts[-1].strip().endswith("PIM_TEST_PASS") else 1)'
[ "$state" = FINISHED ]
