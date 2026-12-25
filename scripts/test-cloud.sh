#!/bin/sh
# Limit Grok Cloud test jobs per day and keep one active job per Mac.
# State: PIM_TEST_CLOUD_STATE (default ~/.local/state/pim/test-cloud); limit: PIM_CLOUD_DAILY_LIMIT (default 4).
set -eu
cd "$(dirname "$0")/.."

job_status() {
    grok cloud get "$1" | python3 -c '
import json, sys
status = json.load(sys.stdin).get("status")
if not isinstance(status, str) or not status:
    raise SystemExit(1)
print(status)
' 2>/dev/null
}

active_file=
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

    # Share one limit and one active job across agent sessions on this Mac.
    state_dir=${PIM_TEST_CLOUD_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/pim/test-cloud}
    daily_limit=${PIM_CLOUD_DAILY_LIMIT:-4}
    case "$daily_limit" in
        ''|*[!0-9]*|0)
            echo 'PIM_CLOUD_DAILY_LIMIT must be a positive integer.' >&2
            exit 2
            ;;
    esac
    umask 077
    mkdir -p "$state_dir"
    active_file="$state_dir/active"
    lock="$state_dir/lock"
    cleanup() {
        [ "$(cat "$lock/pid" 2>/dev/null || true)" = "$$" ] || return 0
        rm -f "$lock/pid"
        rmdir "$lock" 2>/dev/null || true
    }
    if ! mkdir "$lock" 2>/dev/null; then
        holder=$(cat "$lock/pid" 2>/dev/null || true)
        if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
            echo "Another test-cloud.sh run is already supervising a cloud job (pid $holder)." >&2
            if [ -s "$active_file" ]; then
                active=$(cat "$active_file")
                echo "Active job: $active" >&2
                echo "Resume with: sh scripts/test-cloud.sh --results $active" >&2
            fi
            exit 1
        fi
        rm -f "$lock/pid"
        rmdir "$lock" 2>/dev/null || true
        if ! mkdir "$lock" 2>/dev/null; then
            echo "Could not acquire state lock at $lock." >&2
            exit 1
        fi
    fi
    echo $$ > "$lock/pid"
    trap cleanup 0
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP

    if [ -s "$active_file" ]; then
        active=$(cat "$active_file")
        if active_state=$(job_status "$active"); then
            case "$active_state" in
                FINISHED|FAILED|ERROR|CANCELLED|KILLED|STOPPED)
                    rm -f "$active_file"
                    ;;
                *)
                    echo "A Grok Cloud test job is already active ($active: $active_state)." >&2
                    echo "Resume with: sh scripts/test-cloud.sh --results $active" >&2
                    exit 1
                    ;;
            esac
        else
            echo "Could not verify the active Grok Cloud job ($active); refusing to submit another." >&2
            echo "Resume with: sh scripts/test-cloud.sh --results $active" >&2
            exit 1
        fi
    fi

    today=$(date +%Y-%m-%d)
    count=0
    if [ -r "$state_dir/count" ]; then
        read -r day count < "$state_dir/count" || true
        if [ "${day:-}" != "$today" ]; then
            count=0
        fi
    fi
    case "${count:-0}" in
        ''|*[!0-9]*) count=0 ;;
    esac
    if [ "$count" -ge "$daily_limit" ]; then
        echo "Daily Grok Cloud test limit reached ($count/$daily_limit for $today)." >&2
        echo 'Set PIM_CLOUD_DAILY_LIMIT to raise it or wait until tomorrow.' >&2
        exit 1
    fi

    if ! job=$(grok cloud send --model "${PIM_GROK_MODEL:-default}" --format json -m "Test only on an isolated macOS VM. Verify Darwin first. Target commit: $sha. If HEAD differs, git fetch --no-tags origin $sha and git worktree add --detach a new temporary directory at $sha, then run from that directory. If origin cannot fetch, fetch that exact SHA from the public https://github.com/earthknow1/Pim.git without credentials. Verify git rev-parse HEAD equals $sha and checkout is clean before testing. Stop if verification fails. No edits, commits, pushes or PRs. Use synthetic data only. Ensure stable rustup Rust with clippy and rustfmt is available. Run PIM_TEST_SMALL_DISPLAY=1 PIM_ISOLATED_MAC=1 sh scripts/test-isolated.sh with a 20 minute timeout. Report SHA, OS, display, test counts, failures and skipped checks. Do not change display requirements or tests if a check fails. Check Accessibility trust without requesting permissions. End with PIM_TEST_PASS only on exit 0 and all suites executed, otherwise PIM_TEST_FAIL."); then
        if [ -n "${job:-}" ]; then
            printf '%s\n' "$job" >&2
            if printf '%s' "$job" | grep -Eqi '429|quota|rate[ -]?limit'; then
                echo 'Grok Cloud quota or rate limit reached; not submitting more jobs.' >&2
            fi
        fi
        echo 'Grok Cloud did not accept the test job; no job recorded.' >&2
        exit 1
    fi
    echo "$job" >&2
    if ! id=$(printf '%s' "$job" | python3 -c '
import json, sys
job = json.load(sys.stdin)["bcId"]
if not isinstance(job, str) or not job:
    raise SystemExit(1)
print(job)
' 2>/dev/null); then
        echo 'Could not read the Grok Cloud job id; no job recorded.' >&2
        exit 1
    fi
    printf '%s\n' "$id" > "$active_file"
    count=$((count + 1))
    printf '%s %s\n' "$today" "$count" > "$state_dir/count.tmp.$$"
    mv "$state_dir/count.tmp.$$" "$state_dir/count"
else
    echo "Usage: $0 [--results bc-ID]" >&2
    exit 2
fi

echo "Resume with: sh scripts/test-cloud.sh --results $id" >&2
state=
for attempt in $(seq 1 120); do
    if ! state=$(job_status "$id"); then
        echo "Could not read status for Grok Cloud job $id (possibly 429 quota or connection failure); stopping." >&2
        echo "Resume with: sh scripts/test-cloud.sh --results $id" >&2
        exit 1
    fi
    case "$state" in
        FINISHED|FAILED|ERROR|CANCELLED|KILLED|STOPPED) break ;;
    esac
    echo "$state" >&2
    [ "$attempt" -eq 120 ] || sleep 15
done
case "$state" in
    FINISHED|FAILED|ERROR|CANCELLED|KILLED|STOPPED) ;;
    *)
        echo "Timed out waiting for Grok Cloud job $id." >&2
        echo "Resume with: sh scripts/test-cloud.sh --results $id" >&2
        exit 1
        ;;
esac
if [ -n "$active_file" ] && [ -s "$active_file" ] && [ "$(cat "$active_file")" = "$id" ]; then
    rm -f "$active_file"
fi
if ! report=$(grok cloud transcript --stdout "$id"); then
    echo "Could not fetch the transcript for Grok Cloud job $id." >&2
    exit 1
fi
printf '%s\n' "$report" | python3 -c '
import json, sys
messages = [json.loads(line) for line in sys.stdin if line.strip()]
texts = [item["text"] for msg in messages if msg.get("role") == "assistant"
         for item in msg["message"]["content"] if item.get("type") == "text"]
print(texts[-1] if texts else "No assistant report")
sys.exit(0 if texts and texts[-1].strip().endswith("PIM_TEST_PASS") else 1)'
[ "$state" = FINISHED ]
