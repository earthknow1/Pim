#!/bin/sh
# Prints the commit a build comes from: <short> when the build inputs match HEAD, otherwise
# <short>-dirty.<fp>, where <fp> hashes tracked changes plus untracked and ignored input files.
set -eu
cd "$(dirname "$0")/.."
# The fingerprint must not depend on locale, diff configuration or index refreshes.
export LC_ALL=C
inputs="Package.swift Cargo.toml Cargo.lock rust/src rust/tests Sources Resources scripts native/local-model native/voice"
short=$(git rev-parse --short HEAD)

# Finder metadata is ignored by .gitignore and never compiled, so it never makes a build dirty.
changes=$(
  {
    git --no-optional-locks status --porcelain --untracked-files=all -- $inputs
    git ls-files --others --ignored --exclude-standard -- $inputs
  } | grep -Ev '(^|/)\.DS_Store"?$' || :
)
if [ -z "$changes" ]; then
  printf '%s\n' "$short"
  exit 0
fi

payload=$(mktemp "${TMPDIR:-/tmp}/source-identity.XXXXXX")
trap 'rm -f "$payload"' EXIT
{
  git --no-optional-locks diff HEAD --no-ext-diff --no-textconv --binary --no-color --full-index \
    --no-renames --diff-algorithm=myers -U3 -O/dev/null --no-relative --src-prefix=a/ \
    --dst-prefix=b/ -- $inputs
  {
    git ls-files -z --others --exclude-standard -- $inputs
    git ls-files -z --others --ignored --exclude-standard -- $inputs
  } | sort -z -u | xargs -0 sh -ec '
    for path do
      case "$path" in .DS_Store | */.DS_Store) continue ;; esac
      printf "%s\000%s\000" "$path" "$(wc -c < "$path" | tr -d " ")"
      cat "$path"
    done' sh
} > "$payload"
fp=$(shasum -a 256 < "$payload" | cut -c1-7)
printf '%s-dirty.%s\n' "$short" "$fp"
