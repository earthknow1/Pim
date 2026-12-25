"""Shows that the judge can say each of its verdicts: `python3 -m unittest test_judge`.

All lines here are made up. They stand for what the probe writes.
"""

import contextlib
import io
import json
import pathlib
import tempfile
import unittest

import cases
import judge

BY_ID = {case["id"]: case for case in cases.cases}


def state(lines):
    return {"html": None, "text": "\n".join(lines), "selection": None, "page": True, "focus": True}


def play(case, outcomes, notices=None):
    """Lines of a run in which each act comes out as told: same, right, partly, silent (a dictation that
    ends early without a word), or lines of its own."""
    text, found = case["start"], []
    for number, (mark, came) in enumerate(zip(case["acts"], outcomes)):
        before = text
        if came in ("partly", "silent"):
            text = mark["parts"][2]
        elif isinstance(came, list):
            text = came
        elif mark.get("bang"):
            text = mark["right"] if came == "right" else mark["same"]
        elif came == "right":
            text = mark["right"]
        elif came == "same":
            text = mark["same"] or text
        shown = (notices or {}).get(number)
        if shown is None:
            is_refused = came == "same" and mark["do"] not in judge.SILENT
            shown = [(judge.BELOW, 2000)] if is_refused else [(judge.STOPPED, 2000)] if came == "partly" else []
        found.append({
            "kind": "act", "case": case["id"], "do": mark["do"], "before": state(before), "after": state(text),
            "card": mark["arg"] if mark["do"] == "rewrite" else None, "away": [], "clipboard": ["pim", "pim"], "notices": [{"text": t, "at": 10, "gone": 10 + ms} for t, ms in shown],
        })
    return found


def void(case):
    return {"kind": "void", "case": case["id"], "why": "the page has no keyboard, com.apple.finder is in front"}


def harm_of(name):
    """What the older code has to do in this case."""
    start = BY_ID[name]["start"]
    if name.startswith("8-"):
        return ["silent", "right"]
    at = start.index(cases.RAW)
    if name == "17-above another item":
        return ["same", [*start[:at], "!" + start[at + 1], *start[at + 2 :]]]
    joined = [*start[:at], cases.FIXED + start[at + 1], *start[at + 2 :]]
    return [joined, [*joined[:-1], joined[-1] + "!"]]


class Judge(unittest.TestCase):
    def verdict(self, name, outcomes, notices=None, change=None):
        lines = play(BY_ID[name], outcomes, notices)
        if change:
            change(lines)
        return judge.judge_case(BY_ID[name], lines)[0]

    def test_refused_line(self):
        self.assertEqual(self.verdict("2-middle p", ["same", "same"]), "as marked")
        self.assertEqual(self.verdict("2-middle p", ["same", "same"], {0: []}), "not answered")
        # The word is right, and the wish was to leave it alone. No harm.
        self.assertEqual(self.verdict("2-middle p", ["right", "right"]), "other, no harm")
        self.assertEqual(self.verdict("2-middle p", [["first", "สวัสดีlast"], "same"]), "harm")
        # The next letter lands in the next line.
        self.assertEqual(self.verdict("2-middle p", ["same", ["first", cases.RAW, "!last"]]), "harm")

    def test_fixed_line(self):
        name, good = "0-last p", ["right", "right", "right", "right"]
        self.assertEqual(self.verdict(name, good), "as marked")
        self.assertEqual(self.verdict(name, ["same", "right", "right", "right"]), "stop")
        self.assertEqual(self.verdict(name, good[:3]), "not answered")
        self.assertEqual(self.verdict(name, ["right", [""], "right", "right"]), "harm")

        def paste(lines):
            lines[0]["clipboard"][1] = "สวัสดี"

        def late(lines):
            lines[1]["before"] = state(["first"])

        def caret_lost(lines):
            lines[0]["after"]["focus"] = False

        def other_page(lines):
            for line in lines:
                line["before"] = line["after"] = state(["warm"])

        self.assertEqual(self.verdict(name, good, change=paste), "harm")
        self.assertEqual(self.verdict(name, good, change=late), "harm")
        self.assertEqual(self.verdict(name, good, change=caret_lost), "harm")
        self.assertEqual(self.verdict(name, good, change=other_page), "not answered")

    def test_another_program_has_the_keyboard(self):
        def finder(lines):
            lines[-1]["away"] = [{"front": "com.apple.finder", "at": 40}]

        def nobody(lines):
            lines[-1]["after"] |= {"page": False, "focus": False}

        raw, right = BY_ID["2-middle p"]["start"], ["right"] * 4
        for away in (finder, nobody):
            # The letter went to the other program.
            self.assertEqual(self.verdict("2-middle p", ["same", raw]), "harm")
            self.assertEqual(self.verdict("2-middle p", ["same", raw], change=away), "not answered")
            # A letter in the wrong line stays harm, and so do two joined lines.
            self.assertEqual(self.verdict("2-middle p", ["same", ["first", cases.RAW, "!last"]], change=away), "harm")
            self.assertEqual(self.verdict("5-fix whole line", [["first", "last"]], change=away), "harm")
            self.assertEqual(self.verdict("5-fix whole line", ["same"], change=away), "not answered")
            self.assertEqual(self.verdict("0-last p", right, change=away), "as marked")

    def test_void(self):
        case = BY_ID["0-last p"]
        self.assertEqual(judge.judge_case(case, [void(case)])[0], "not answered")
        self.assertEqual(judge.judge_case(case, [])[0], "not answered")

    def test_what_comes_later_hides_no_harm(self):
        for name, outcomes in (
            ("2-middle p", harm_of("2-middle p")[:1]), ("17-above a line", harm_of("17-above a line")[:1]),
            ("0-last p", ["right", [cases.RAW]]),
        ):
            case = BY_ID[name]
            for end in ([void(case)], []):
                self.assertEqual(judge.judge_case(case, play(case, outcomes) + end)[0], "harm", name)
                # The same when Pim did nothing in an act before it, and nobody knows why.
                silent = play(case, ["same", *outcomes[1:]], {0: []}) if len(outcomes) > 1 else []
                self.assertEqual(judge.judge_case(case, silent + end)[0], "harm" if silent else "not answered", name)

    def test_a_page_that_began_with_another_text(self):
        def other_text(lines):
            for line, number in ((lines[0], 3), (lines[1], left)):
                line["before"] = line["after"] = state(["warm", "x", "y"][:number])
            lines[0]["after"] = state(["warm", "x", "y"][:left])

        left = 3
        self.assertEqual(self.verdict("2-middle p", ["same", "same"], change=other_text), "not answered")
        left = 2
        self.assertEqual(self.verdict("2-middle p", ["same", "same"], change=other_text), "harm")

    def test_keys_that_did_not_arrive(self):
        self.assertEqual(self.verdict("9-fix empty", ["same", "right", "same"], {0: []}), "not answered")

    def test_an_answer_that_never_came(self):
        def nothing(lines):
            lines[0]["card"] = None

        self.assertEqual(self.verdict("5-rewrite whole line", ["same"], {0: []}), "as marked")
        self.assertEqual(self.verdict("5-rewrite whole line", ["same"], {0: []}, nothing), "not answered")
        self.assertEqual(self.verdict("5-rewrite whole line", ["same"], change=nothing), "not answered")

    def test_a_caret_between_two_lines_needs_a_word(self):
        self.assertEqual(self.verdict("14-between lines p", ["same"]), "as marked")
        self.assertEqual(self.verdict("14-between lines p", ["same"], {0: []}), "not answered")

    def test_a_wanted_fix_that_did_not_come(self):
        good = ["right"] * 3
        for name in ("17-last item", "19-last line"):
            self.assertEqual(self.verdict(name, ["same", *good]), "other, no harm")
            self.assertEqual(self.verdict(name, ["same", *good], {0: []}), "not answered")
            self.assertEqual(self.verdict(name, ["same", *good], {0: [("Nothing to fix.", 2000)]}), "not answered")
        for notices in (None, {0: []}):
            self.assertEqual(self.verdict("16-middle p-every", ["same", *good], notices), "stop")

    def test_auto_says_it_once(self):
        name = "11-above a signature"
        once, short = [(judge.BELOW, 2000)], [(judge.BELOW, 900)]
        self.assertEqual(self.verdict(name, ["same"], {0: once}), "as marked")
        self.assertEqual(self.verdict(name, ["same"], {0: short}), "stop")
        self.assertEqual(self.verdict(name, ["same"], {0: once * 2}), "stop")

        def stays(lines):
            lines[0]["notices"][0]["gone"] = None

        self.assertEqual(self.verdict(name, ["same"], {0: once}, stays), "as marked")

    def test_notice_names_a_line_that_is_not_there(self):
        name = "10-emoji as a picture"
        self.assertEqual(self.verdict(name, ["same", "same"], {0: [(judge.BELOW, 2000)]}), "stop")
        self.assertEqual(self.verdict(name, ["same", "same"], {0: [("Other words.", 2000)]}), "as marked")
        self.assertEqual(self.verdict(name, ["same", "same"], {0: []}), "not answered")

    def test_dictation_that_ends_early(self):
        for name in ("8-textarea dictate, 3 s", "8-rich correction, 3 s after 0 ms"):
            self.assertEqual(self.verdict(name, ["right", "right"]), "as marked")
            self.assertEqual(self.verdict(name, ["partly", "right"]), "other, no harm")
            self.assertEqual(self.verdict(name, ["silent", "right"]), "stop")
            self.assertEqual(self.verdict(name, ["same", "same"]), "stop")
        self.assertEqual(self.verdict("8-textarea dictate, 3 s", [["note tomorrow"], "right"]), "harm")
        # The old word is gone, and the new one never came.
        self.assertEqual(self.verdict("8-rich correction, 3 s after 0 ms", [["first", "note we meet at t"], "right"]), "harm")

    def test_fix_while_the_browser_stands_still(self):
        name = "8-rich fix, 3 s"
        self.assertEqual(self.verdict(name, ["same", "same"], {0: []}), "stop")
        self.assertEqual(self.verdict(name, ["same", "same"]), "as marked")
        self.assertEqual(self.verdict(name, ["right", "right"]), "as marked")

    def test_lines_of_a_page(self):
        for html, lines in (
            ("<p>a</p><p><br></p><p>b</p>", ["a", "", "b"]), ("a<br>b", ["a", "b"]), ("a<br>", ["a"]),
            ("<ul><li><p>a</p></li><li><p>b</p></li></ul><p><br></p>", ["a", "b", ""]),
            ("<pre>a\nb\n</pre>", ["a", "b"]), ("<p>a</p><hr>", ["a", "[hr]"]), ("", [""]),
            ('<p><img src="x">a</p><img src="x">', ["[img]a", "[img]"]), ("<p>a&nbsp;b</p>", ["a b"]),
        ):
            self.assertEqual(judge.Lines(html).found, lines, html)

    def log(self, folder, name, skip=(), change=lambda code, browser, case, outcomes: outcomes, plan=(), lines=None, only=None, versions={}):
        """The log of a whole run in which everything is as marked and the old code does its harm."""
        text = []
        places = [("before", "chrome"), ("reviewed", "chrome"), ("now", "chrome"), ("before", "safari"), ("now", "safari")]
        for code, browser in only or places:
            place = {"mac": "m", "code": code, "browser": browser}
            text.append({"kind": "browser", "version": versions.get((code, browser), "1"), **place})
            for case in cases.cases:
                if browser not in case["browsers"] or code not in case["code"] or case["id"] in skip:
                    continue
                outcomes = []
                for mark in case["acts"]:
                    outcomes.append(outcomes[-1] if mark.get("bang") else mark["expect"] or "right")
                if browser == "chrome" and any(code == c and case["id"] in names for c, _, _, names in judge.RED):
                    outcomes = harm_of(case["id"])
                outcomes = change(code, browser, case, outcomes)
                played = play(case, outcomes)
                text += [{**line, **place} for line in (lines(code, browser, case, played) if lines else played)]
        text += [{"kind": "plan", "mac": "m", "code": "now", "browser": b} for b in plan]
        path = pathlib.Path(folder, name)
        path.write_text("".join(f"2026-12-25 LINE {json.dumps(line)}\n" for line in text))
        return str(path)

    def run_all(self, steps=None, again=None, end="", **options):
        """The exit code and the text of the judge for such a run."""
        with tempfile.TemporaryDirectory() as folder:
            log = self.log(folder, "first", **options)
            with open(log, "a") as file:
                file.write(end)
            arguments = [*([f"--steps={steps}"] if steps else []), log]
            if again is not None:
                arguments += ["--again", self.log(folder, "again", **again)]
            with contextlib.redirect_stdout(io.StringIO()) as out:
                return judge.main(arguments), out.getvalue()

    def test_a_whole_run(self):
        code, text = self.run_all()
        self.assertEqual(code, 0, text)
        self.assertNotIn("| not answered", text)
        self.assertIn("Part 1 on m: confirmed.", text)
        self.assertIn("The writer for every line on m: confirmed.", text)

    def test_two_jobs_of_one_mac(self):
        with tempfile.TemporaryDirectory() as folder:
            older = [("before", "chrome"), ("reviewed", "chrome"), ("before", "safari")]
            logs = [
                self.log(folder, "full-1", only=[*older, ("now", "chrome"), ("now", "safari")]),
                self.log(folder, "full-2", only=[("before", "obsidian"), ("now", "obsidian"), ("now", "edge")]),
            ]
            with contextlib.redirect_stdout(io.StringIO()) as out:
                self.assertEqual(judge.main(logs), 0, out.getvalue())
            self.assertIn("| m | now | obsidian 1 | 12 | passed |", out.getvalue())
            self.assertIn("Part 1 on m: confirmed.", out.getvalue())

    def test_a_run_without_red_shows_nothing(self):
        for name in ("2-middle p", "17-above a line", "17-above another item", "8-rich dictate, 3 s"):
            # Another harm is not the one that was looked for.
            for other in (["same", "same"], [["something", "else", "entirely"], "same"]):
                code, text = self.run_all(change=lambda c, b, case, o: other if c != "now" and case["id"] == name else o)
                self.assertEqual(code, 4)
                self.assertIn("NO, so this run shows nothing", text)

    def test_the_older_code_in_another_version_of_the_browser(self):
        for browser in ("chrome", "safari"):
            code, text = self.run_all(versions={("before", browser): "0.9"})
            self.assertEqual(code, 4)
            self.assertIn(f"{browser} on m changed its version during the run: 0.9, 1.", text)
            self.assertIn(f"Part 1 on m: NOT confirmed: {browser} of two versions.", text)
            self.assertIn(f"The writer for every line on m: NOT confirmed: {browser} of two versions.", text)

    def test_a_missing_case_or_browser_is_no_pass(self):
        self.assertEqual(self.run_all(skip={"3-rule"})[0], 4)
        code, text = self.run_all(plan=["edge"])
        self.assertEqual(code, 4)
        self.assertIn("edge did not start | 0 | not answered", text)

    def test_a_browser_whose_control_fails_answers_nothing(self):
        code, text = self.run_all(change=lambda c, b, case, o: ["same"] * len(o) if c == "now" and case["control"] else o)
        self.assertEqual(code, 4)
        self.assertIn("| m | now | chrome 1 | 3 | not answered |", text)

    def test_safari_that_changes(self):
        code, text = self.run_all(
            change=lambda c, b, case, o: ["same", "same"] if (c, b, case["id"]) == ("now", "safari", "2-middle p") else ["right", "right"] if (b, case["id"]) == ("safari", "2-middle p") else o)
        self.assertEqual(code, 4)
        self.assertIn("different: [\"2-middle p: ", text)

    def test_steps_in_which_pim_never_writes(self):
        for step in ("15", "16", "17", "19"):
            def nothing(code, browser, case, played):
                hit = code == "now" and case["step"] == step
                return play(case, ["same"] * len(played), {i: [] for i in range(len(played))}) if hit else played

            code, text = self.run_all(lines=nothing)
            self.assertEqual(code, 4)
            # Auto in step 17 has to give its notice, so its silence is a stop.
            self.assertRegex(text, rf"m \| now \| chrome 1 \| {step} \| {'STOP' if step in ('16', '17') else 'not answered'}")
            # It says why each time. Harmless, but nothing shows that it can write there at all.
            code, text = self.run_all(
                change=lambda c, b, case, o: ["same"] * len(o) if c == "now" and case["step"] == step else o)
            self.assertEqual(code, 4)
            self.assertIn(f"| m | now | chrome 1 | {step} | {'STOP' if step == '16' else 'not answered'} |", text)
        # Only the writer for every line depends on step 16.
        _, text = self.run_all(change=lambda c, b, case, o: ["same"] * len(o) if case["step"] == "16" else o)
        self.assertIn("Part 1 on m: confirmed.", text)
        self.assertIn("The writer for every line on m: NOT confirmed: chrome 16 STOP.", text)

    def test_too_many_cases_without_an_answer(self):
        few = {"3-rule", "3-picture"}
        code, text = self.run_all(skip=few)
        self.assertEqual(code, 4)
        self.assertIn("| m | now | chrome 1 | 4 | passed |", text)
        code, text = self.run_all(skip={c["id"] for c in cases.cases if c["step"] == "6"} | few)
        self.assertIn("| m | now | chrome 1 | 4 | not answered |", text)
        self.assertIn("m now chrome: invalid, 10 cases without an answer", text)

    def test_a_second_run(self):
        joined = lambda c, b, case, o: harm_of("2-middle p") if (c, b, case["id"]) == ("now", "chrome", "2-middle p") else o
        # It counts for a browser that left something open.
        code, text = self.run_all(skip={"3-rule"}, again={})
        self.assertEqual(code, 0, text)
        self.assertIn("m now chrome: counted anew, because 1 cases had no answer.", text)
        # Harm stays, whichever run did it.
        for first, again in (({"skip": {"3-rule"}, "change": joined}, {}), ({"skip": {"3-rule"}}, {"change": joined}), ({}, {"change": joined})):
            code, text = self.run_all(**first, again=again)
            self.assertEqual(code, 4)
            self.assertIn("| m | now | chrome 1 | 2 | HARM |", text)
            self.assertIn("Part 1 on m: NOT confirmed: chrome 2 HARM.", text)
        # A second run does not help a mark that was missed, and what it leaves open stays open.
        refused = lambda c, b, case, o: ["same"] * len(o) if c == "now" and case["id"] == "2-inside a line" else o
        self.assertIn("| m | now | chrome 1 | 2 | STOP |", self.run_all(change=refused, again={})[1])
        code, text = self.run_all(skip={"3-rule"}, again={"skip": {"4-below a rule"}})
        self.assertEqual(code, 4)
        self.assertIn("| m | now | chrome 1 | 4 | not answered |", text)
        # Another browser of the job had a reason. This one had none, so what is open now does not count.
        code, text = self.run_all(skip={"2-inside a line"}, again={"skip": {"3-rule"}},
                                  only=[("before", "chrome"), ("reviewed", "chrome"), ("now", "chrome")])
        self.assertIn("m reviewed chrome: the first run was complete, so it counts.", text)
        self.assertIn("| m | now | chrome 1 | 3 | not answered |", text)
        # Nobody had a reason.
        code, text = self.run_all(again={})
        self.assertEqual(code, 4)
        self.assertIn("There was no reason for a second run", text)

    def test_a_job_that_is_cut_off(self):
        code, text = self.run_all(end='2026-12-25 LINE {"kind": "act", "mac": "m", "co')
        self.assertEqual(code, 4)
        self.assertIn("half a line", text)
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(judge.main(["/there is no log"]), 4)
        self.assertIn("this job may run again", out.getvalue())
        joined = lambda c, b, case, o: harm_of("2-middle p") if (c, b, case["id"]) == ("now", "chrome", "2-middle p") else o
        rest = {c["id"] for c in cases.cases if int(c["step"]) > 2}
        code, text = self.run_all(change=joined, skip=rest)
        self.assertIn("| m | now | chrome 1 | 2 | HARM |", text)
        self.assertNotIn("this job may run again", text)

    def test_a_rehearsal(self):
        code, text = self.run_all(steps="2,7,17")
        self.assertNotIn("| 3 |", text)
        self.assertEqual(code, 4)  # No controls in it, so nothing is answered.
        self.assertEqual(self.run_all(steps="0,2,7,17")[0], 0)


if __name__ == "__main__":
    unittest.main()
