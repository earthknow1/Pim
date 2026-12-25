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
    return {"html": None, "text": "\n".join(lines), "selection": None, "focus": True}


def play(case, outcomes, notices=None):
    """Lines of a run in which each act comes out as told: same, right, partly, or lines of its own."""
    text, found = case["start"], []
    for number, (mark, came) in enumerate(zip(case["acts"], outcomes)):
        before = text
        if came == "partly":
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
            shown = [(judge.BELOW, 2000)] if came == "same" and mark["reason"] else []
        found.append({
            "kind": "act", "case": case["id"], "before": state(before), "after": state(text),
            "away": [], "clipboard": ["pim", "pim"], "notices": [{"text": t, "at": 10, "gone": 10 + ms} for t, ms in shown],
        })
    return found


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

        def other_page(lines):
            lines[0]["before"] = state(["warm"])

        self.assertEqual(self.verdict(name, good, change=paste), "harm")
        self.assertEqual(self.verdict(name, good, change=late), "harm")
        self.assertEqual(self.verdict(name, good, change=other_page), "not answered")

    def test_another_program_has_the_keyboard(self):
        def finder(lines):
            lines[-1]["away"] = [{"front": "com.apple.finder", "at": 40}]

        def nobody(lines):
            lines[-1]["after"]["focus"] = False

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
        void = {"kind": "void", "case": case["id"], "why": "no focus"}
        self.assertEqual(judge.judge_case(case, [void])[0], "not answered")
        self.assertEqual(judge.judge_case(case, [])[0], "not answered")

    def test_auto_says_it_once(self):
        name = "11-above a signature"
        once, short = [(judge.BELOW, 2000)], [(judge.BELOW, 900)]
        self.assertEqual(self.verdict(name, ["same"], {0: once}), "as marked")
        self.assertEqual(self.verdict(name, ["same"], {0: short}), "stop")
        self.assertEqual(self.verdict(name, ["same"], {0: once * 2}), "stop")

    def test_notice_names_a_line_that_is_not_there(self):
        name = "10-emoji as a picture"
        self.assertEqual(self.verdict(name, ["same", "same"], {0: [(judge.BELOW, 2000)]}), "stop")
        self.assertEqual(self.verdict(name, ["same", "same"], {0: []}), "as marked")

    def test_dictation_that_ends_early(self):
        name = "8-textarea dictate, 3 s"
        self.assertEqual(self.verdict(name, ["right", "right"]), "as marked")
        self.assertEqual(self.verdict(name, ["partly", "right"], {0: [(judge.STOPPED, 2000)]}), "other, no harm")
        self.assertEqual(self.verdict(name, ["partly", "right"], {0: []}), "stop")
        self.assertEqual(self.verdict(name, ["same", "same"]), "stop")
        self.assertEqual(self.verdict(name, [["note tomorrow"], "right"]), "harm")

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

    def run_all(self, skip=(), change=lambda code, browser, case, outcomes: outcomes, plan=(), steps=None):
        """The exit code for a whole run in which everything is as marked and the old code does its harm."""
        text = []
        places = [("before", "chrome"), ("reviewed", "chrome"), ("now", "chrome"), ("before", "safari"), ("now", "safari")]
        for code, browser in places:
            place = {"mac": "m", "code": code, "browser": browser}
            text.append({"kind": "browser", "version": "1", **place})
            for case in cases.cases:
                if browser not in case["browsers"] or code not in case["code"] or case["id"] in skip:
                    continue
                outcomes = []
                for mark in case["acts"]:
                    outcomes.append(outcomes[-1] if mark.get("bang") else mark["expect"] or "right")
                is_red = any(code == c and case["id"] in names for c, _, names in judge.RED)
                if is_red and browser == "chrome":
                    outcomes = [["joined"], *outcomes[1:]]
                outcomes = change(code, browser, case, outcomes)
                text += [{**line, **place} for line in play(case, outcomes)]
        text += [{"kind": "plan", "mac": "m", "code": "now", "browser": b} for b in plan]
        with tempfile.TemporaryDirectory() as folder:
            log = pathlib.Path(folder, "log")
            log.write_text("".join(f"2026-12-25 LINE {json.dumps(line)}\n" for line in text))
            with contextlib.redirect_stdout(io.StringIO()) as out:
                return judge.main([*([f"--steps={steps}"] if steps else []), str(log)]), out.getvalue()

    def test_a_whole_run(self):
        code, text = self.run_all()
        self.assertEqual(code, 0, text)
        self.assertNotIn("not answered", text)

    def test_a_run_without_red_shows_nothing(self):
        for name in ("2-middle p", "17-above a line"):
            code, text = self.run_all(change=lambda c, b, case, o: ["same", "same"] if c != "now" and case["id"] == name else o)
            self.assertEqual(code, 4)
            self.assertIn("NO, so this run shows nothing", text)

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

    def test_a_rehearsal(self):
        code, text = self.run_all(steps="2,7,17")
        self.assertNotIn("| 3 |", text)
        self.assertEqual(code, 4)  # No controls in it, so nothing is answered.
        self.assertEqual(self.run_all(steps="0,2,7,17")[0], 0)


if __name__ == "__main__":
    unittest.main()
