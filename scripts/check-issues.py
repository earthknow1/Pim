#!/usr/bin/env python3
"""Validate the tracked local Markdown issue tracker."""

import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path


SLUG = r"[a-z0-9]+(?:-[a-z0-9]+)*"
ISSUE = re.compile(rf"\.scratch/({SLUG})/issues/([0-9]{{2,}})-{SLUG}\.md")
HEADING = re.compile(r"^ {0,3}(#{1,6})[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$")
FENCE = re.compile(r"^ {0,3}(\x60{3,}|~{3,})(.*)$")
TRIAGE = {"needs-triage", "needs-info", "ready-for-agent", "ready-for-human", "wontfix"}


def markdown_lines(content):
    """Yield document lines outside fenced code."""
    fence = None
    for line in content.splitlines():
        marker = FENCE.fullmatch(line)
        if fence:
            if (
                marker
                and marker[1][0] == fence[0]
                and len(marker[1]) >= len(fence)
                and not marker[2].strip()
            ):
                fence = None
        elif marker:
            fence = marker[1]
            yield line
        else:
            yield line


def content_errors(content):
    lines = [line for line in markdown_lines(content) if line.strip()]
    headings = [heading.groups() for line in lines if (heading := HEADING.fullmatch(line))]
    first = HEADING.fullmatch(lines[0]) if lines else None
    if not first or first[1] != "#" or sum(level == "#" for level, _ in headings) != 1:
        yield "expected one H1 title at the start"
    metadata = [
        line for line in lines if line.lstrip().startswith(("Status:", "Resolution:"))
    ]
    body_start = next(
        (i for i, line in enumerate(lines[1:], 1) if HEADING.fullmatch(line)), len(lines)
    )
    if len(metadata) != 1 or metadata[0] not in lines[1:body_start]:
        yield "expected exactly one Status or Resolution before the first body section"
    elif metadata[0] != "Resolution: closed" and metadata[0] not in {
        f"Status: {label}" for label in TRIAGE
    }:
        yield "expected a canonical Status or Resolution: closed"

    comments = [index for index, (_, title) in enumerate(headings) if title == "Comments"]
    if comments and (
        len(comments) != 1
        or headings[comments[0]][0] != "##"
        or any(len(level) <= 2 for level, _ in headings[comments[0] + 1 :])
    ):
        yield "expected one final H2 section named Comments"


def failures(root):
    tracked = subprocess.check_output(
        ["git", "ls-files", "-z", "--", ":(glob).scratch/*/issues/**"], cwd=root
    )
    numbers = defaultdict(dict)
    paths = sorted({Path(raw.decode()) for raw in tracked.split(b"\0") if raw})
    for path in paths:
        if path.suffix.lower() != ".md":
            continue
        match = ISSUE.fullmatch(path.as_posix())
        if not match:
            yield path, "expected .scratch/<feature-slug>/issues/<NN>-<slug>.md"
            continue
        feature, raw_number = match.groups()
        number = int(raw_number)
        if number == 0 or raw_number != f"{number:02d}":
            yield path, "expected an issue number written as 01, 02, …, 100"
        if number in numbers[feature]:
            yield path, f"duplicate issue number, also used by {numbers[feature][number]}"
        else:
            numbers[feature][number] = path
        try:
            content = (root / path).read_text(encoding="utf-8")
        except (OSError, UnicodeError) as error:
            yield path, f"cannot read issue: {error}"
            continue
        for error in content_errors(content):
            yield path, error
    for issues in numbers.values():
        if 1 not in issues:
            yield issues[min(issues)], "issue numbering must start at 01"


def main():
    root = Path(__file__).resolve().parent.parent
    invalid = list(failures(root))
    for path, error in invalid:
        print(f"{path}: {error}", file=sys.stderr)
    return bool(invalid)


if __name__ == "__main__":
    sys.exit(main())
