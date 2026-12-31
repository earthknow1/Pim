#!/bin/sh
# Prints the number of the next build: the commits of HEAD, or for a trial 371.2 with PIM_TRIAL=2.
# A second trial of the same commit once needed an empty commit, 19 of them on one day.
set -eu
cd "$(dirname "$0")/.."
trial=${PIM_TRIAL:-}
case $trial in *[!0-9]* | 0*) echo "error: PIM_TRIAL is '$trial'; use a number from 1" >&2; exit 64 ;; esac
echo "$(git rev-list --count HEAD)${trial:+.$trial}"
