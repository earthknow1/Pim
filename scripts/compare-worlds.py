#!/usr/bin/env python3
"""Compares how the random worlds of the tests end before and after a change.

compare-worlds.py <before>... -- <after>...

Each file is one run with PIM_TEXT_OUT. Some seeds depend on the timing of the machine and end in more
than one way, so give several runs for each side. Let both builds run at the same moment: a machine
that is busy with something else changes dozens of seeds, and then it does so on both sides. A seed
counts as new when a run after the change ends in a way that no run before it did. The text, the
selection, the keyboard and the clipboard count apart from what Pim says, because the turn in which a
cancelled command ends decides its words.
"""

import sys
from collections import defaultdict

# Without a prefix of these a part of the line tells what Pim said.
PLACES = ("keyboard ", "clipboard ", "field ", "second field ", "other app ", "fault ")


def endings(paths):
    found = defaultdict(lambda: defaultdict(int))
    for path in paths:
        with open(path, encoding="utf-8") as lines:
            for line in lines:
                seed, *parts = line.rstrip("\n").split(" | ")
                places = [part for part in parts if part.startswith(PLACES)]
                words = [part for part in parts if not part.startswith(PLACES)]
                found[seed][(" | ".join(places), " | ".join(words))] += 1
    return found


def main(arguments):
    if arguments.count("--") != 1:
        sys.exit(__doc__)
    split = arguments.index("--")
    before, after = endings(arguments[:split]), endings(arguments[split + 1 :])
    if not before or before.keys() != after.keys():
        sys.exit(f"error: not the same seeds, {len(before)} before and {len(after)} after")
    unsteady = sum(len(found) > 1 for found in before.values())
    texts, words = [], []
    for seed, known in before.items():
        if {ending[0] for ending in after[seed]} - {ending[0] for ending in known}:
            texts.append(seed)
        elif after[seed].keys() - known.keys():
            words.append(seed)
    print(
        f"{len(before)} seeds, {unsteady} end in more than one way before. "
        f"New: {len(texts)} in the text, {len(words)} only in the words"
    )
    for seed in texts + words:
        print(f"{seed}, {'text' if seed in texts else 'words'}")
        for side, found in (("before", before[seed]), ("after ", after[seed])):
            for ending, count in found.items():
                print(f"  {side} {count}x {' | '.join(ending)}")
    return 1 if texts or words else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
