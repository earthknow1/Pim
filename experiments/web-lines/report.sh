#!/bin/sh
# Prints the record and the verdicts of the lines that run.sh has written so far.
here=$(cd "$(dirname "$0")" && pwd)
work=${RUNNER_TEMP:?}/web-lines
steps=$(cat "$work/steps" 2> /dev/null)
echo "The record"
python3 "$here/record.py" "$work/lines.log" || true
echo "The judge. Each Mac has two jobs in the full run, and only their logs together decide."
exec python3 "$here/judge.py" ${steps:+--steps=$steps} "$work/lines.log"
