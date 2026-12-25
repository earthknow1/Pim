"""Prints what the judge does not read: `python3 record.py <log>...`.

How Pim's rule answered next to what came out, whether two answers of the browser about one element
are equal, how long things took, and every question of the rule with its answer.
"""

import collections
import json
import sys

import cases
import judge


def ending(line):
    return "; ".join(f"{e['status']} by {e['method']} after {e['ms']} ms" for e in line.get("ended", []))


def main(paths):
    acts, times, equal = [], collections.defaultdict(list), collections.Counter()
    for line in judge.entries(paths):
        if line["kind"] == "act":
            acts.append(line)
        elif line["kind"] == "time":
            times[line["mac"], line["code"], line["browser"]].append((line["ms"], line["case"]))
        elif line["kind"] in ("start", "browser", "void", "stopped"):
            print(json.dumps(line, ensure_ascii=False))
    print("\n| Mac | Code | Browser | Cases | Seconds | Slowest |\n|---|---|---|---|---|---|")
    for place, own in sorted(times.items()):
        slowest = max(own)
        print(f"| {' | '.join(place)} | {len(own)} | {sum(ms for ms, _ in own) / 1000:.0f} | {slowest[1]}, {slowest[0] / 1000:.1f} s |")
    print("\n| Mac | Browser | Case | Act | Rule | ms | Questions | Count and range | Before | After | Notices | Ended |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for line in acts:
        rule = line["rule"]
        if not isinstance(rule, dict):
            continue
        same = rule["same"]
        equal[line["mac"], line["browser"], same.get("equal"), same.get("reachesField")] += 1
        tree = line["tree"]
        cells = [
            line["mac"], line["browser"], line["case"], line["do"],
            rule["answer"] + ("" if rule["again"] == rule["answer"] else f", with a log {rule['again']}"),
            f"{rule['ms']:.0f}", str(rule["asked"]), f"{tree.get('count')} {tree.get('range')}",
            str(judge.lines(line["before"])[-9:]), str(judge.lines(line["after"])[-9:]),
            str([n["text"] for n in line["notices"]]), ending(line),
        ]
        print("| " + " | ".join(c.replace("|", "/") for c in cells) + " |")
    print("\nTwo answers about the element at the caret (equal, way up ends at the field):")
    for (mac, browser, is_equal, reaches), number in sorted(equal.items(), key=str):
        print(f"  {mac} {browser}: equal {is_equal}, reaches the field {reaches}: {number}")
    print("\nActs without the keyboard in the page, or where Pim took it to be in another program:")
    for line in acts:
        away = judge.keyboard_away(line)
        if away or line["elsewhere"]:
            print(f"  {line['mac']} {line['code']} {line['browser']}, {line['case']}, {line['do']}: {away}, Pim {line['elsewhere']}")
    print("\nActs of Pim that changed nothing and said nothing, how they ended and what the field reported:")
    for line in acts:
        is_pims = line["do"] not in judge.SILENT
        if is_pims and not line["notices"] and judge.lines(line["before"]) == judge.lines(line["after"]):
            print(f"  {line['mac']} {line['code']} {line['browser']}, {line['case']}, {line['do']}: {ending(line)}, {line.get('reports')}")
    print("\nThe questions of the first act of each case:")
    seen = set()
    for line in acts:
        key = line["mac"], line["browser"], line["case"]
        if key in seen or not isinstance(line["rule"], dict):
            continue
        seen.add(key)
        print(f"\n{' '.join(key)}: {line['rule']['answer']}")
        for name in ("questions", "markers", "elements"):
            print(f"  {name}: " + "; ".join(line["rule"][name]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
