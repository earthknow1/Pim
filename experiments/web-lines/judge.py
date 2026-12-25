"""Says what came out: `python3 judge.py [--steps=0,2] <log>... [--again <log>...]`.

It reads the lines that begin with LINE. It looks at the text before and after, the clipboard, the
letter typed behind a change and the notice that a person sees. It never looks at what Pim's own rule
answered. Behind --again come the logs of the one second run, and the rules of README.md decide which
run counts.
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
# Said before the first word, also by the app, when the field shows no caret that can be used.
NO_PLACE = "Place the cursor in an editable field without selecting text."
BLOCKS = {"p", "div", "li", "pre", "h1", "h2", "h3", "blockquote", "ul", "ol"}
SILENT = {"type", "js", "line start"}  # Acts of the person, not of Pim.
# From the mildest to the worst. The worst one of its acts is the verdict of a case.
RANK = ["as marked", "other, no harm", "not answered", "stop", "harm"]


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
    if act["do"].startswith("undo") and new == act["right"]:
        return "right"
    if new == (act["same"] or old):
        return "same"
    if new == act["right"]:
        return "right"
    return "partly" if new in act.get("parts", []) else "harm"


def keyboard_away(line):
    """Who had the keyboard instead of the page. Nothing that a page then leaves out is its answer."""
    away = [f"{other['front']} in front after {other['at']} ms" for other in line["away"]]
    return away + ([] if line["after"]["page"] else ["the page without the keyboard at the end"])


def judge_act(mark, line, outcomes):
    """The outcome of one act and what there is to say about it: pairs of a verdict and a note."""
    was, came, do = lines(line["before"]), lines(line["after"]), mark["do"]
    shown = [n["text"] for n in line["notices"]]
    if mark.get("bang"):
        if came == (mark["right"] if outcomes and outcomes[-1] == "right" else mark["same"]):
            return "same", []
        if came == was and keyboard_away(line):
            return "same", [("not answered", f"the letter went elsewhere: {keyboard_away(line)}")]
        return "harm", [("harm", f"the next letter landed wrong: {came}")]
    result = outcome(mark, line["before"], line["after"])
    if result == "harm":
        return result, [("harm", f"{do}: {was} became {came}")]
    if line["clipboard"][0] != line["clipboard"][1]:
        return result, [("harm", f"{do}: the clipboard changed")]
    if line["before"]["focus"] and line["after"]["page"] and not line["after"]["focus"]:
        return result, [("harm", f"{do}: the caret left the field, so the next letter is lost")]
    if result != "right" and keyboard_away(line):
        return result, [("not answered", f"{do}: {keyboard_away(line)}")]
    said = []
    if mark["reason"] == "not below" and BELOW in shown:
        said.append(("stop", "the notice names a line that is not there"))
    if mark["reason"] == "once" and result == "same":
        # One that is still there after nine seconds has no end.
        times = [(n["gone"] or n["at"] + 9000) - n["at"] for n in line["notices"] if n["text"] in REASONS]
        if len(times) != 1 or times[0] < 1900:
            said.append(("stop", f"notices for {times} ms"))
    if mark["reason"] == "named" and result == "same" and not shown:
        said.append(("stop", f"{do}: nothing happened, and nobody said why"))
    if result == "partly" and not {STOPPED, *REASONS} & set(shown):
        said.append(("stop", f"{do}: ended early without a word"))
    if result in mark["stop"]:
        said.append(("stop", f"{do}: {result}, {shown}"))
    if result == "same":
        # An act that shows no sign of Pim may never have reached it.
        if do == "rewrite":
            if line["card"] != mark["arg"]:
                said.append(("not answered", f"{do}: the answer was not shown, {line['card']}, {shown}"))
        elif not shown:
            said.append(("not answered", f"{do}: nothing happened, and nobody said why"))
        elif (mark["reason"] == "line" or mark["expect"] == "right") and not do.startswith("undo"):
            if not {*REASONS, *([NO_PLACE] if do == "dictate" else [])} & set(shown):
                said.append(("not answered", f"{do}: left alone without the reason, {shown}"))
    if not said:
        if mark["expect"] is None:
            said.append(("as marked", f"measured {result}, {shown}"))
        elif result != mark["expect"]:
            said.append(("other, no harm", f"{do}: {result}, {shown}"))
    return result, said


def judge_case(case, found):
    """The verdict of one case in one browser, with the reason. `found` are its lines in order.

    Every act that was written down is judged first. What is missing comes after that, so it can never
    hide a loss."""
    voids = [line["why"] for line in found if line["kind"] == "void"]
    acts = [line for line in found if line["kind"] == "act"]
    outcomes, said, last, astray = [], [], None, False
    if acts and lines(acts[0]["before"]) != case["start"]:
        said.append(("not answered", f"the page began with {lines(acts[0]['before'])}"))
        astray = True
    for mark, line in zip(case["acts"], acts):
        was, came, is_pims = lines(line["before"]), lines(line["after"]), mark["do"] not in SILENT
        if last is not None and was != last:
            said.append(("harm", f"before {mark['do']} the text changed late: {last} became {was}"))
        last = came
        if astray:
            # The marks speak of another text. But Pim never writes or takes away a line of its own.
            outcomes.append("-")
            if is_pims and len(came) != len(was):
                said.append(("harm", f"{mark['do']}: {was} became {came}"))
            continue
        result, notes = judge_act(mark, line, outcomes)
        if not is_pims and not mark.get("bang"):
            # Keys or a caret of the setup that came out wrong. Pim has not done anything there.
            astray = result != (mark["expect"] or result)
            notes = [("not answered", f"{mark['do']} gave {came}")] if astray else []
        outcomes.append(result)
        said += notes
    if voids or len(acts) != len(case["acts"]):
        said.append(("not answered", voids[0] if voids else f"{len(acts)} of {len(case['acts'])} acts"))
    verdict = max((kind for kind, _ in said), key=RANK.index, default="as marked")
    return verdict, "; ".join(note for _, note in said), outcomes


def entries(paths):
    """Every line of the logs. A job that is cut off can leave half a line behind."""
    for path in paths:
        if not pathlib.Path(path).exists():
            continue
        for text in pathlib.Path(path).read_text(encoding="utf-8", errors="replace").split("\n"):
            if "LINE {" not in text:
                continue
            try:
                yield json.loads(text[text.index("LINE {") + 5 :])
            except ValueError:
                yield {"kind": "stopped", "mac": "-", "code": "-", "browser": "-", "why": f"half a line: {text[:300]}"}


class Run:
    """What one run has written down. A place is (mac, code, browser)."""

    def __init__(self, paths, part=None):
        self.part, self.found, self.versions, self.troubles = part, collections.defaultdict(list), {}, []
        for line in entries(paths):
            place = line["mac"], line["code"], line.get("browser")
            if line["kind"] in ("act", "void") and "case" in line:
                self.found[(*place, line["case"])].append(line)
                self.versions.setdefault(place, "unknown")
            elif line["kind"] == "browser":
                self.versions[place] = line["version"]
            elif line["kind"] == "plan":
                # A browser that never came up still has its rows, all "not answered".
                self.versions.setdefault(place, "did not start")
            elif line["kind"] == "stopped":
                self.troubles.append(f"{' '.join(str(p) for p in place)}: {line['why']}")
        self.places = {place: self.judge(*place) for place in self.versions}

    def cases(self, code, browser):
        return [
            c for c in cases.cases
            if browser in c["browsers"] and code in c["code"] and (self.part is None or c["step"] in self.part)
        ]

    def judge(self, mac, code, browser):
        """(verdict and notes of each step, how many cases have no answer, whether it says anything)"""
        own = self.cases(code, browser)
        verdicts = {c["id"]: judge_case(c, self.found.get((mac, code, browser, c["id"]), [])) for c in own}
        open_cases = sum(v[0] == "not answered" for v in verdicts.values())
        controls = [verdicts[c["id"]][0] == "as marked" for c in own if c["control"]]
        # The code "reviewed" has no control. It only has to show its mistakes.
        has_controls = any(c["control"] and browser in c["browsers"] and code in c["code"] for c in cases.cases)
        is_valid = all(controls) and bool(controls) == has_controls and open_cases * 20 <= len(own)
        steps = {}
        for step in sorted({c["step"] for c in own}, key=int):
            mine = [(c, verdicts[c["id"]]) for c in own if c["step"] == step]
            kinds = [v[0] for _, v in mine]
            notes = [f"{c['id']}: {v[0]}, {v[1]}" for c, v in mine if v[0] != "as marked" or v[1]]
            # Where Pim should write and never did, nothing shows that it can.
            writes = [
                result for c, v in mine for mark, result in zip(c["acts"], v[2])
                if mark["expect"] == "right" and mark["do"] not in SILENT and not mark["do"].startswith("undo")
            ]
            if "harm" in kinds:
                verdict = "HARM"
            elif "stop" in kinds:
                verdict = "STOP"
            elif "not answered" in kinds or not is_valid:
                verdict = "not answered"
            elif writes and "right" not in writes:
                verdict, notes = "not answered", notes + ["Pim wrote nowhere in this step"]
            else:
                verdict = "passed"
            steps[step] = verdict, notes
        return steps, open_cases, is_valid


# What the older code has to do in stable Chrome, or this run could not see the mistake at all.
def joins(case, acts):
    """A fix has taken the next line into its own."""
    for mark, line in zip(case["acts"], acts):
        was, came = lines(line["before"]), lines(line["after"])
        at = next((i for i, text in enumerate(was) if text.endswith(cases.RAW)), None)
        if mark["do"] == "fix" and at is not None and len(came) == len(was) - 1:
            return came[:at] == was[:at] and came[at].startswith(was[at].replace(cases.RAW, cases.FIXED))
    return False


def takes_along(case, acts):
    """The word stands there as before, but it is selected together with the break below it. The next
    letter takes both away."""
    for mark, line in zip(case["acts"], acts):
        was, came = lines(line["before"]), lines(line["after"])
        if mark.get("bang") and cases.RAW in was[:-1]:
            at = was.index(cases.RAW)
            return came == [*was[:at], "!" + was[at + 1], *was[at + 2 :]]
    return False


def ends_in_silence(case, acts):
    """A dictation ends while the browser stands still, and nobody says so."""
    if not acts or {STOPPED, *REASONS} & {n["text"] for n in acts[0]["notices"]}:
        return False
    return outcome(case["acts"][0], acts[0]["before"], acts[0]["after"]) == "partly"


RED = [
    ("before", "joins two lines", joins, ["2-middle p", "2-middle div"]),
    ("before", "selects the break along", takes_along, ["17-above another item"]),
    ("reviewed", "joins two lines of a list", joins, ["17-above an empty line", "17-above a line"]),
    ("reviewed", "selects the break along", takes_along, ["17-above another item"]),
    ("reviewed", "ends a dictation without a word", ends_in_silence, ["8-textarea dictate, 3 s", "8-rich dictate, 3 s"]),
]


def red_first(run, mac):
    """(code, harm, whether each of the cases shows it) for the steps of this part"""
    answers = []
    for code, harm, shows, names in RED:
        own = [c for c in cases.cases if c["id"] in names and (run.part is None or c["step"] in run.part)]
        if own:
            acts = lambda c: [line for line in run.found.get((mac, code, "chrome", c["id"]), []) if line["kind"] == "act"]
            answers.append((code, harm, all(shows(c, acts(c)) for c in own)))
    return answers


def two_versions(run, mac):
    """The browsers that brought a new version of themselves along between two versions of the code."""
    found = collections.defaultdict(set)
    for (own_mac, _, browser), version in run.versions.items():
        if own_mac == mac and version not in ("unknown", "did not start"):
            found[browser].add(version)
    return {browser: sorted(versions) for browser, versions in found.items() if len(versions) > 1}


def same_as_before(run, mac):
    """Step 13: in Safari each text after each act is the one from before part 1."""
    different, missing, compared = [], [], 0
    for case in cases.cases:
        if "safari" not in case["browsers"] or set(case["code"]) != {"before", "now"}:
            continue
        texts = [
            [lines(line["after"]) for line in run.found.get((mac, code, "safari", case["id"]), []) if line["kind"] == "act"]
            for code in ("before", "now")
        ]
        if len(texts[0]) == len(texts[1]) == len(case["acts"]):
            compared += 1
        else:
            missing.append(case["id"])
        # A difference counts also where a later act is missing.
        if any(a != b for a, b in zip(*texts)):
            different.append(f"{case['id']}: {texts[0]} and now {texts[1]}")
    return compared, different, missing


def counts_anew(first, second, place):
    """A second run counts only where the first one left something open, and only once."""
    if not second or place not in first.places or place not in second.places:
        return False
    _, open_cases, is_valid = first.places[place]
    return open_cases > 0 or not is_valid


def decide(first, second=None):
    """Which run counts: {place: {step: (verdict, notes)}}, and what the result has to say about it."""
    result, remarks = {}, []
    for place in sorted(first.places.keys() | (second.places.keys() if second else set())):
        name = " ".join(place)
        if place not in first.places:
            remarks.append(f"{name}: only in the second run, so it does not count.")
            continue
        steps, missing, is_valid = first.places[place]
        if not is_valid:
            remarks.append(f"{name}: invalid, {missing} cases without an answer or a control that failed.")
        if second and place in second.places:
            again, missing_again, is_valid_again = second.places[place]
            anew = counts_anew(first, second, place)
            remarks.append(
                f"{name}: " + (f"counted anew, because {missing} cases had no answer. The second run has {missing_again} of them"
                f"{'' if is_valid_again else ' and is invalid'}. There is no third."
                if anew else "the first run was complete, so it counts. The second one can only add harm or a stop."))
            merged = {}
            for step in steps.keys() | again.keys():
                options = [run[step] for run in (steps, again) if step in run]
                bad = [o for kind in ("HARM", "STOP") for o in options if o[0] == kind]
                merged[step] = bad[0] if bad else (again if anew else steps).get(step, ("not answered", []))
            steps = merged
        result[place] = steps
    return result, remarks


PART_1 = "1 2 3 4 5 6 7 8 9 11 12 14 15 17 19".split()


def main(arguments):
    part, again = None, None
    if arguments and arguments[0].startswith("--steps="):
        part, arguments = arguments[0][8:].split(","), arguments[1:]
    if "--again" in arguments:
        at = arguments.index("--again")
        arguments, again = arguments[:at], arguments[at + 1 :]
    first = Run(arguments, part)
    second = Run(again, part) if again else None
    if not any(line["kind"] == "act" for lines_ in first.found.values() for line in lines_):
        print("No act was written down. Nothing was counted, so this job may run again.")
    good = bool(first.versions)
    for name, run in (("", first), ("In the second run, ", second)):
        for trouble in run.troubles if run else []:
            print(f"{name}Broke off: {trouble}")
            good = False if run is (second or first) else good
    result, remarks = decide(first, second)
    if second and not any(counts_anew(first, second, place) for place in first.places):
        remarks.append("There was no reason for a second run, so the whole result is not passed.")
        good = False
    print("| Mac | Code | Browser | Step | Verdict | Notes |\n|---|---|---|---|---|---|")
    for (mac, code, browser), steps in result.items():
        for step in sorted(steps, key=int):
            verdict, notes = steps[step]
            cell = "<br>".join(n.replace("|", "/") for n in notes)
            print(f"| {mac} | {code} | {browser} {first.versions[mac, code, browser]} | {step} | {verdict} | {cell} |")
            good = good and (code != "now" or verdict == "passed")
    print()
    for remark in remarks:
        print(remark)
    for mac in sorted({place[0] for place in result}):
        shown = {(code, harm): is_red for code, harm, is_red in red_first(first, mac)}
        for code, harm, is_red in red_first(second, mac) if second else []:
            shown[code, harm] = shown[code, harm] or is_red and counts_anew(first, second, (mac, code, "chrome"))
        for (code, harm), is_red in shown.items():
            print(f"Red first on {mac}: the code \"{code}\" {harm}: {'yes' if is_red else 'NO, so this run shows nothing about it'}.")
        changed = {**two_versions(first, mac), **(two_versions(second, mac) if second else {})}
        for browser, versions in changed.items():
            print(f"{browser} on {mac} changed its version during the run: {', '.join(versions)}.")
        good = good and all(shown.values()) and not changed
        if part is not None:
            continue
        compared, different, missing = same_as_before(first, mac)
        if any(counts_anew(first, second, (mac, code, "safari")) for code in ("before", "now")):
            compared, again, missing = same_as_before(second, mac)
            different += again
        print(f"Step 13, Safari on {mac}: {compared} cases compared, different: {different or 'none'}, not answered: {missing or 'none'}.")
        is_same = compared > 0 and not different and not missing
        good = good and is_same
        own = {place[2]: steps for place, steps in result.items() if place[0] == mac and place[1] == "now"}
        for what, wanted in (("Part 1", PART_1), ("The writer for every line", ["16"])):
            left = [f"{browser} {step} {steps[step][0]}" for browser, steps in own.items() for step in wanted if step in steps and steps[step][0] != "passed"]
            left += ["red first"] * (not all(shown.values())) + ["step 13"] * (what == "Part 1" and not is_same)
            left += [f"{browser} of two versions" for browser in changed]
            print(f"{what} on {mac}: {'confirmed' if not left else 'NOT confirmed: ' + ', '.join(left)}.")
    return 0 if good else 4


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
