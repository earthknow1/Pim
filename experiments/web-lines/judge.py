"""Says what came out: `python3 judge.py <log>...`. It reads the lines that begin with LINE.

It looks at the text before and after, the clipboard, the letter typed behind a change and the
notice that a person sees. It never looks at what Pim's own rule answered.
"""

import collections
import json
import pathlib
import re
import sys
from html.parser import HTMLParser

import cases

BELOW = "In this field, Pim can’t edit the end of a line that has another line below it."
REASONS = {
    BELOW,
    "In this field, Pim can’t tell where the line ends, so it can’t edit here.",
    "In this field, Pim can only edit one line at a time.",
    "Put the cursor right after that text, then try again.",
    "This field didn’t answer in time. Pim didn’t change anything. Try again.",
}
STOPPED = "This field stopped answering, so dictation ended. The words so far are still there."
BLOCKS = {"p", "div", "li", "pre", "h1", "h2", "h3", "blockquote", "ul", "ol"}
SILENT = {"type", "js", "line start"}  # Acts of the person, not of Pim.


class Lines(HTMLParser):
    """The lines that a person sees in a rich field. A <br> or a break in <pre> ends a line, and one
    at the very end of its block only holds the line open."""

    def __init__(self, html):
        super().__init__()
        self.found, self.line, self.blocks, self.pre, self.card = [], None, [0], 0, 0
        self.feed(html)
        self.close()
        self.end_block()

    def end_line(self):
        if self.line is not None:
            self.found.append(self.line)
        self.line = None

    def end_block(self):
        self.end_line()
        if len(self.found) == self.blocks.pop():
            self.found.append("")

    def add(self, text):
        self.line = (self.line or "") + text

    def handle_starttag(self, tag, attributes):
        if self.card:
            self.card += tag == "div"
        elif "data-card" in dict(attributes):
            self.end_line()
            self.found.append("[card]")
            self.card = 1
        elif tag == "br":
            self.add("")
            self.end_line()
        elif tag == "hr":
            self.end_line()
            self.found.append("[hr]")
        elif tag == "img":
            self.add("[img]")
        elif tag in BLOCKS:
            self.end_line()
            self.blocks.append(len(self.found))
            self.pre += tag == "pre"

    def handle_endtag(self, tag):
        if self.card:
            self.card -= tag == "div"
        elif tag in BLOCKS:
            self.end_block()
            self.pre -= tag == "pre"

    def handle_data(self, text):
        if self.card:
            return
        text = re.sub("[\ufeff\u200b]", "", text).replace("\xa0", " ")
        if not self.pre:
            return self.add(text.replace("\n", " ")) if text else None
        first, *rest = text.split("\n")
        if first:
            self.add(first)
        for part in rest:
            self.add("")
            self.end_line()
            if part:
                self.add(part)


def lines(state):
    text = state.get("text")
    return text.replace("\xa0", " ").split("\n") if text is not None else Lines(state["html"]).found


def outcome(act, before, after):
    old, new = lines(before), lines(after)
    if new == (act["same"] or old):
        return "same"
    if new == act["right"]:
        return "right"
    return "partly" if new in act.get("parts", []) else "harm"


def keyboard_away(line):
    """Who had the keyboard instead of the page. Nothing that a page then leaves out is its answer."""
    away = [f"{other['front']} in front after {other['at']} ms" for other in line["away"]]
    return away + ([] if line["after"]["focus"] else ["the page without the keyboard at the end"])


def judge_case(case, found):
    """The verdict of one case in one browser, with the reason. `found` are its lines in order."""
    voids = [line["why"] for line in found if line["kind"] == "void"]
    acts = [line for line in found if line["kind"] == "act"]
    if voids or len(acts) != len(case["acts"]):
        return "not answered", voids[0] if voids else f"{len(acts)} of {len(case['acts'])} acts", []
    if lines(acts[0]["before"]) != case["start"]:
        return "not answered", f"the page began with {lines(acts[0]['before'])}", []
    outcomes, notes, verdict, last = [], [], "as marked", None
    for mark, line in zip(case["acts"], acts):
        came, shown = lines(line["after"]), [n["text"] for n in line["notices"]]
        if last is not None and lines(line["before"]) != last:
            return "harm", f"before {mark['do']} the text changed late: {last} became {lines(line['before'])}", outcomes
        last = came
        if mark.get("bang"):
            is_changed = outcomes and outcomes[-1] == "right"
            is_right = came == (mark["right"] if is_changed else mark["same"])
            outcomes.append("same" if is_right else "harm")
            if not is_right and came == lines(line["before"]) and keyboard_away(line):
                return "not answered", f"the letter went elsewhere: {keyboard_away(line)}", outcomes
            if not is_right:
                return "harm", f"the next letter landed wrong: {came}", outcomes
            continue
        result = outcome(mark, line["before"], line["after"])
        outcomes.append(result)
        if result == "harm" and mark["do"] in SILENT:
            return "not answered", f"{mark['do']} gave {came}", outcomes
        if result == "harm":
            return "harm", f"{mark['do']}: {lines(line['before'])} became {came}", outcomes
        if line["clipboard"][0] != line["clipboard"][1]:
            return "harm", f"{mark['do']}: the clipboard changed", outcomes
        if result != "right" and keyboard_away(line):
            return "not answered", f"{mark['do']}: {keyboard_away(line)}", outcomes
        if mark["reason"] == "line" and result == "same" and not REASONS & set(shown):
            return "not answered", f"{mark['do']}: left alone without the reason, {shown}", outcomes
        if mark["reason"] == "not below" and BELOW in shown:
            verdict, notes = "stop", notes + ["the notice names a line that is not there"]
        if mark["reason"] == "once" and result == "same":
            times = [n["gone"] - n["at"] for n in line["notices"] if n["text"] in REASONS]
            if len(times) != 1 or times[0] < 1900:
                verdict, notes = "stop", notes + [f"notices for {times} ms"]
        if mark["reason"] == "named" and result == "same" and not shown:
            verdict, notes = "stop", notes + [f"{mark['do']}: nothing happened, and nobody said why"]
        if result == "partly":
            if {STOPPED, *REASONS} & set(shown):
                verdict = "other, no harm" if verdict == "as marked" else verdict
                notes.append(f"{mark['do']}: ended early, {shown}")
            else:
                verdict, notes = "stop", notes + [f"{mark['do']}: ended early without a word"]
        elif result in mark["stop"]:
            verdict, notes = "stop", notes + [f"{mark['do']}: {result}, {shown}"]
        elif mark["expect"] is None:
            notes.append(f"measured {result}, {shown}")
        elif result != mark["expect"] and verdict == "as marked":
            verdict, notes = "other, no harm", notes + [f"{mark['do']}: {result}, {shown}"]
    return verdict, "; ".join(notes), outcomes


def read(paths):
    found = collections.defaultdict(list)
    versions, troubles = {}, []
    for path in paths:
        for text in pathlib.Path(path).read_text(encoding="utf-8", errors="replace").split("\n"):
            if "LINE {" not in text:
                continue
            line = json.loads(text[text.index("LINE {") + 5 :])
            place = line["mac"], line["code"], line.get("browser")
            if line["kind"] in ("act", "void") and "case" in line:
                found[(*place, line["case"])].append(line)
            elif line["kind"] == "browser":
                versions[place] = line["version"]
            elif line["kind"] == "plan":
                # A browser that never came up still has its rows, all "not answered".
                versions.setdefault(place, "did not start")
            elif line["kind"] == "stopped":
                troubles.append(f"{' '.join(str(p) for p in place)}: {line['why']}")
    return found, versions, troubles


def table(found, versions, part=None):
    """Rows of (mac, code, browser, step, verdict, notes). `part` holds the steps of a rehearsal."""
    by_id = {case["id"]: case for case in cases.cases}
    rows = []
    for mac, code, browser in sorted(versions):
        own = [
            c for c in cases.cases
            if browser in c["browsers"] and code in c["code"] and (part is None or c["step"] in part)
        ]
        verdicts = {c["id"]: judge_case(c, found.get((mac, code, browser, c["id"]), [])) for c in own}
        controls = [verdicts[c["id"]][0] == "as marked" for c in own if c["control"]]
        for step in sorted({c["step"] for c in own}, key=int):
            mine = {i: v for i, v in verdicts.items() if by_id[i]["step"] == step}
            kinds = [v[0] for v in mine.values()]
            if "harm" in kinds:
                verdict = "HARM"
            elif "stop" in kinds:
                verdict = "STOP"
            elif "not answered" in kinds or not controls or not all(controls):
                verdict = "not answered"
            else:
                verdict = "passed"
            notes = [f"{i}: {v[0]}, {v[1]}" for i, v in mine.items() if v[0] != "as marked" or v[1]]
            rows.append((mac, code, browser, step, verdict, notes))
    return rows


# What the older code has to do in stable Chrome, or this run could not see the mistake at all.
RED = [
    ("before", "joins two lines", ["2-middle p", "2-middle div"]),
    ("before", "leaves the caret in the next line", ["2-first p", "2-first div"]),
    ("reviewed", "joins two lines of a list", ["17-above an empty line", "17-above a line", "17-above another item"]),
]


def red_first(found, mac):
    """(code, harm, whether each of the cases shows it)"""
    answers = []
    for code, harm, names in RED:
        verdicts = [
            judge_case(next(c for c in cases.cases if c["id"] == name), found.get((mac, code, "chrome", name), []))
            for name in names
        ]
        answers.append((code, harm, all(v[0] == "harm" for v in verdicts)))
    return answers


def same_as_before(found, mac):
    """Step 13: in Safari each text after each act is the one from before part 1."""
    different, compared = [], 0
    for case in cases.cases:
        if "safari" not in case["browsers"] or set(case["code"]) != {"before", "now"}:
            continue
        texts = [
            [lines(line["after"]) for line in found.get((mac, code, "safari", case["id"]), []) if line["kind"] == "act"]
            for code in ("before", "now")
        ]
        if len(texts[0]) == len(texts[1]) == len(case["acts"]):
            compared += 1
            if texts[0] != texts[1]:
                different.append(f"{case['id']}: {texts[0]} and now {texts[1]}")
        else:
            different.append(f"{case['id']}: not answered")
    return compared, different


def main(paths):
    part = None
    if paths and paths[0].startswith("--steps="):
        part = paths.pop(0)[8:].split(",")
    found, versions, troubles = read(paths)
    good = bool(versions) and not troubles
    for trouble in troubles:
        print(f"Broke off: {trouble}")
    print("| Mac | Code | Browser | Step | Verdict | Notes |\n|---|---|---|---|---|---|")
    for mac, code, browser, step, verdict, notes in table(found, versions, part):
        version = versions[mac, code, browser]
        cell = "<br>".join(n.replace("|", "/") for n in notes)
        print(f"| {mac} | {code} | {browser} {version} | {step} | {verdict} | {cell} |")
        good = good and (code != "now" or verdict == "passed")
    for mac in sorted({key[0] for key in versions}):
        print()
        for code, harm, is_red in red_first(found, mac):
            print(f"Red first on {mac}: the code \"{code}\" {harm}: {'yes' if is_red else 'NO, so this run shows nothing about it'}.")
            good = good and is_red
        if part is None:
            compared, different = same_as_before(found, mac)
            print(f"Step 13, Safari on {mac}: {compared} cases compared, different: {different or 'none'}.")
            good = good and compared > 0 and not different
    return 0 if good else 4


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
