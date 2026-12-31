#!/bin/sh
# Puts the hooks into this clone. All of its worktrees share them. Run it again when a hook or check-repo.py changes.
set -eu
cd "$(dirname "$0")/../.."
hooks=$(git rev-parse --path-format=absolute --git-common-dir)/hooks
mkdir -p "$hooks"
for hook in pre-commit pre-push; do
    install -m 755 "scripts/hooks/$hook" "$hooks/$hook"
done
install -m 644 scripts/check-repo.py "$hooks/check-repo.py"
echo "Hooks installed in $hooks"
