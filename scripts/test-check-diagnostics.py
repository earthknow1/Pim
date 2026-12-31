#!/usr/bin/env python3
"""Offline tests for the diagnostics policy. No repository writes or Swift build."""

import json
import re
import runpy
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch


REPO_ROOT = Path(__file__).resolve().parent.parent
checker = runpy.run_path(Path(__file__).with_name("check-diagnostics.py"))
check_change = checker["check_change"]
history_errors = checker["history_errors"]
execution_errors = checker["execution_errors"]
required_test_errors = checker["required_test_errors"]
PAUSED_TUTORIAL_PLANS = checker["PAUSED_TUTORIAL_PLANS"]
PLAN = "docs/diagnostics/recognize-region.json"
SOURCE = "Sources/TypingAssistant/QuickInput.swift"
TEST = "Tests/TypingAssistantCoreTests/OCRRecoveryTests.swift"
FILES = {SOURCE: "M", TEST: "A", PLAN: "A"}
DESIGN = {
    "source": SOURCE,
    "boundary": "Trace region selection through local recognition.",
    "success": "Record recognized before handing text to translation.",
    "failure": "Report the Vision category and numeric code.",
    "cancellation": "Escape ends pending recognition once.",
    "metadata": ["stage", "status", "ocrFallback"],
    "privacy": "Do not retain pixels, selected text or error descriptions.",
    "test": TEST + "#cancelRegion",
    "verification": "Expect a single cancelled event even after a late callback.",
}


class DiagnosticsTests(unittest.TestCase):
    def errors(self, design=DESIGN, paths=FILES, subject="feat: recognize region", old=""):
        def read(rev, path):
            if path == TEST:
                return old if rev == "base" else "@Test func cancelRegion() {}"
            self.assertEqual(path, PLAN)
            return json.dumps(design)

        with patch.dict(check_change.__globals__, changes=lambda *_: paths, read=read):
            return list(check_change("base", "head", subject))

    def test_recognizes_feature_scopes_breaking_changes_and_unclassified_app_code(self):
        for subject in ("feat: OCR", "feat(ocr)!: retry", "Feature: OCR", "add a new command"):
            with self.subTest(subject=subject):
                self.assertTrue(self.errors(paths={SOURCE: "M"}, subject=subject))
        self.assertFalse(self.errors(paths={SOURCE: "M"}, subject="fix: correct a typo"))
        self.assertFalse(self.errors(paths={"README.md": "M"}, subject="docs: describe OCR"))

    def test_minor_and_major_bumps_catch_mislabeled_features(self):
        for version, expected in [((0, 9), False), ((0, 10), True), ((1, 0), True)]:
            with self.subTest(version=version), patch.dict(
                check_change.__globals__, version=lambda rev: (0, 9) if rev == "base" else version
            ):
                paths = {SOURCE: "M", checker["VERSION"]: "M"}
                self.assertEqual(bool(self.errors(paths=paths, subject="fix: OCR")), expected)

    def test_valid_feature_or_explicit_silence(self):
        self.assertEqual(self.errors(), [])
        silent = {k: v for k, v in DESIGN.items() if k not in ("success", "failure", "cancellation")}
        silent.update(
            noLogReason="Drawing a crop overlay has no independent command outcome.",
            metadata=[],
            verification="Assert that moving the crop edge emits no events.",
        )
        self.assertEqual(self.errors(silent), [])
        self.assertTrue(self.errors(dict(silent, noLogReason="N/A")))
        self.assertTrue(self.errors(dict(silent, metadata=["stage", "status"])))
        self.assertTrue(self.errors(dict(silent, success=DESIGN["success"])))

    def test_rejects_missing_fields_placeholders_and_unsafe_metadata(self):
        for key in DESIGN:
            with self.subTest(missing=key):
                self.assertTrue(self.errors({k: v for k, v in DESIGN.items() if k != key}))
        for invalid in (
            {"failure": "TODO decide on handling error cases"}, {"privacy": DESIGN["success"]},
            {"metadata": ["stage", "status", "recognizedText"]}, {"metadata": "stage,status"},
            {"metadata": ["stage"]}, {"metadata": ["stage", "status", {}]}, {"extra": "text"},
        ):
            with self.subTest(invalid=invalid):
                self.assertTrue(self.errors(dict(DESIGN, **invalid)))
        self.assertTrue(self.errors([]))

    def test_old_plans_unchanged_sources_or_unrelated_test_cases_are_insufficient(self):
        for path, status in ((PLAN, "M"), (PLAN, "D"), (SOURCE, "D"), (TEST, "D")):
            with self.subTest(path=path, status=status):
                self.assertTrue(self.errors(paths={**FILES, path: status}))
        self.assertTrue(self.errors(dict(DESIGN, test=TEST + "#otherTest")))
        self.assertTrue(self.errors(dict(DESIGN, source="Sources/Unrelated.swift")))
        self.assertTrue(self.errors(paths={**FILES, TEST: "M"}, old="func cancelRegion() {}"))
        self.assertTrue(self.errors({}, subject="fix: malformed plan"))
        self.assertEqual(self.errors(paths={PLAN: "M"}, subject="docs: clarify OCR"), [])

    def test_push_checks_each_commit_including_policy_adoption_and_new_branches(self):
        for base in ("old", "0" * 40):
            with self.subTest(base=base):
                def git(*args):
                    if "--diff-filter=A" in args:
                        return "legacy\n"
                    if args[0] == "log":
                        self.assertIn("^legacy", args)
                        self.assertEqual("^old" in args, base == "old")
                        return "first\0legacy\0feat: missing\nsecond\0first\0feat: planned\n"
                    if args[0] == "diff":
                        if "legacy" in args:
                            return f"M\0{SOURCE}\0"
                        return f"M\0{SOURCE}\0A\0{TEST}\0A\0{PLAN}\0"
                    if args == ("show", f"second:{PLAN}"):
                        return json.dumps(DESIGN)
                    self.assertEqual(args, ("show", f"second:{TEST}"))
                    return "@Test func cancelRegion() {}"

                with patch.dict(history_errors.__globals__, git=git):
                    errors = list(history_errors(base, "second", ""))
                self.assertEqual(len(errors), 1)
                self.assertTrue(errors[0].startswith("first: feature needs"))

    def test_feature_pr_title_checks_the_net_change_from_the_merge_base(self):
        def git(*args):
            if args[0] == "merge-base":
                return "common\n"
            if "--diff-filter=A" in args:
                return "policy\n"
            return "tip\0common\0fix: smaller steps\n"

        def changes(base, head):
            self.assertEqual((base, head), ("common", "tip"))
            return {SOURCE: "M"}

        with patch.dict(history_errors.__globals__, git=git, changes=changes):
            self.assertEqual(list(history_errors("main", "tip", "fix: cleanup")), [])
            errors = list(history_errors("main", "tip", "feat: OCR"))
            self.assertEqual(len(errors), 1)
            self.assertTrue(errors[0].startswith("feature PR: feature needs"))


class DiagnosticsExecutionTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        path = self.root / PLAN
        path.parent.mkdir(parents=True)
        path.write_text(json.dumps(DESIGN), encoding="utf-8")
        patcher = patch.dict(execution_errors.__globals__, ROOT=self.root)
        patcher.start()
        self.addCleanup(patcher.stop)

    def write_fixture(self, relative_path, content):
        path = self.root / relative_path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path

    def report(
        self,
        *outcomes,
        source=TEST,
        finished=True,
        name="swift",
        path_key="_filePath",
        func_name="cancelRegion",
    ):
        identity = f"TypingAssistantCoreTests.{func_name}()/{Path(source).name}:1:2"
        records = [
            {
                "kind": "test",
                "payload": {
                    "kind": "function",
                    "id": identity,
                    "name": f"{func_name}()",
                    "sourceLocation": {
                        path_key: (
                            f"TypingAssistantCoreTests/{Path(source).name}"
                            if path_key == "fileID"
                            else str(self.root / source)
                        )
                    },
                },
            },
            *(
                {"kind": "event", "payload": {"kind": outcome, "testID": identity}}
                for outcome in outcomes
            ),
        ]
        if finished:
            records.append({"kind": "event", "payload": {"kind": "runEnded"}})
        path = self.root / (name + ".jsonl")
        path.write_text("".join(json.dumps(record) + "\n" for record in records), encoding="utf-8")
        return path

    def test_consumes_results_from_both_standard_swift_processes(self):
        main = self.report("testStarted", "testEnded", source=TEST.replace("OCR", "Other"))
        settings = self.report("testStarted", "testEnded", name="settings", path_key="filePath")
        self.assertEqual(list(execution_errors([main, settings])), [])

    def test_requires_completed_execution_of_the_referenced_case(self):
        for outcomes in (
            (),
            ("testSkipped",),
            ("testStarted",),
            ("testStarted", "testCancelled", "testEnded"),
            ("testStarted", "testCaseCancelled", "testEnded"),
        ):
            with self.subTest(outcomes=outcomes):
                report = self.report(*outcomes)
                self.assertEqual(
                    list(execution_errors([report])),
                    [f"{PLAN}: {DESIGN['test']} did not complete in standard CI"],
                )

    def test_reports_paused_tutorial_cases_as_skipped_without_hiding_others(self):
        plan_path = "docs/diagnostics/tutorial-live.json"
        paused = PAUSED_TUTORIAL_PLANS[plan_path]
        test_file, _, test_name = paused.partition("#")
        self.write_fixture(test_file, f"@Test @MainActor func {test_name}() async throws {{}}\n")
        (self.root / plan_path).write_text(json.dumps({**DESIGN, "test": paused}), encoding="utf-8")
        output = StringIO()
        with redirect_stdout(output):
            errors = list(execution_errors([self.report("testSkipped")]))
        self.assertEqual(errors, [f"{PLAN}: {DESIGN['test']} did not complete in standard CI"])
        self.assertEqual(output.getvalue(), f"{plan_path}: skipped, {paused} is paused\n")

    def test_completed_paused_tutorial_case_passes_without_skip_notice(self):
        (self.root / PLAN).unlink()
        plan_path = "docs/diagnostics/tutorial-live.json"
        paused = PAUSED_TUTORIAL_PLANS[plan_path]
        test_file, _, test_name = paused.partition("#")
        (self.root / plan_path).write_text(json.dumps({**DESIGN, "test": paused}), encoding="utf-8")
        report = self.report("testStarted", "testEnded", source=test_file, func_name=test_name)
        output = StringIO()
        with redirect_stdout(output):
            errors = list(execution_errors([report]))
        self.assertEqual(errors, [])
        self.assertEqual(output.getvalue(), "")

    def test_rejects_invalid_tutorial_references_and_retained_launch_routing(self):
        plan = "docs/diagnostics/tutorial.json"
        paused = PAUSED_TUTORIAL_PLANS[plan]
        source, _, name = paused.partition("#")
        self.write_fixture(source, f"@Test @MainActor func {name}() {{}}")
        wrong_plan = "docs/diagnostics/other.json"
        launch = "Tests/TypingAssistantCoreTests/FirstRunTests.swift#theFirstRunComesBackUntilItWasSeenAndNeverForOthers"
        report = self.report("testStarted", "testEnded")
        for path, reference in [
            (plan, paused + "Typo"),
            (plan, source + "#theFirstRunWorksWithTheKeyboardAlone"),
            (wrong_plan, paused),
            (plan, PAUSED_TUTORIAL_PLANS["docs/diagnostics/tutorial-live.json"]),
            ("docs/diagnostics/first-run.json", launch),
        ]:
            with self.subTest(path=path, reference=reference):
                fixture = self.write_fixture(path, json.dumps({**DESIGN, "test": reference}))
                self.assertEqual(
                    list(execution_errors([report])),
                    [f"{path}: {reference} did not complete in standard CI"],
                )
                fixture.unlink()

    def test_paused_tutorial_still_requires_a_real_test(self):
        plan = "docs/diagnostics/tutorial.json"
        reference = PAUSED_TUTORIAL_PLANS[plan]
        source, _, name = reference.partition("#")
        self.write_fixture(plan, json.dumps({**DESIGN, "test": reference}))
        report = self.report("testStarted", "testEnded")
        for declaration in [
            None, "@Test func somethingElse() {}", f"private func {name}() {{}}",
            f"// @Test func {name}() {{}}", f"/*\n@Test func {name}() {{}}\n*/",
            f'let text = """\n@Test func {name}() {{}}\n"""',
        ]:
            with self.subTest(declaration=declaration):
                if declaration is not None:
                    self.write_fixture(source, declaration)
                self.assertEqual(
                    list(execution_errors([report])),
                    [f"{plan}: {reference} did not complete in standard CI"],
                )

    def test_cases_with_the_same_name_in_other_files_cannot_satisfy_the_plan(self):
        report = self.report("testStarted", "testEnded", source=TEST.replace("OCR", "Other"))
        self.assertEqual(len(list(execution_errors([report]))), 1)

    def test_accepts_file_id_only_if_the_source_file_is_unambiguous(self):
        source = self.root / TEST
        source.parent.mkdir(parents=True)
        source.touch()
        report = self.report("testStarted", "testEnded", path_key="fileID")
        self.assertEqual(list(execution_errors([report])), [])
        duplicate = source.parent / "Other" / source.name
        duplicate.parent.mkdir()
        duplicate.touch()
        self.assertEqual(len(list(execution_errors([report]))), 1)

    def test_requires_exact_case_to_complete_in_dedicated_report(self):
        reference = f"{TEST}#cancelRegion"
        complete = self.report("testStarted", "testEnded", name="complete")
        self.assertEqual(list(required_test_errors(complete, reference)), [])
        skipped = self.report("testSkipped", name="skipped")
        self.assertEqual(
            list(required_test_errors(skipped, reference)),
            [f"{reference} did not complete in {skipped}"],
        )
        empty = self.root / "empty.jsonl"
        empty.write_text(
            json.dumps({"kind": "event", "payload": {"kind": "runEnded"}}) + "\n",
            encoding="utf-8",
        )
        self.assertEqual(
            list(required_test_errors(empty, reference)),
            [f"{reference} did not complete in {empty}"],
        )
        for wrong in (f"{TEST}#otherCase", f"{TEST.replace('OCR', 'Other')}#cancelRegion"):
            with self.subTest(wrong=wrong):
                self.assertEqual(
                    list(required_test_errors(complete, wrong)),
                    [f"{wrong} did not complete in {complete}"],
                )
        with self.assertRaises(FileNotFoundError):
            list(required_test_errors(self.root / "absent.jsonl", reference))

    def test_field_replays_must_finish_without_recorded_issues(self):
        completed = checker["completed_swift_tests"]
        clean = self.report("testStarted", "testEnded")
        self.assertEqual(list(completed(clean, require_clean=True)), [f"{TEST}#cancelRegion"])
        for issue in ("issueRecorded", "testSkipped", "testCaseCancelled"):
            with self.subTest(issue=issue):
                report = self.report("testStarted", issue, "testEnded")
                self.assertEqual(list(completed(report, require_clean=True)), [])

    def test_rejects_incomplete_and_missing_reports(self):
        report = self.report("testStarted", "testEnded", finished=False)
        with self.assertRaisesRegex(ValueError, "run did not finish"):
            list(execution_errors([report]))
        with self.assertRaises(FileNotFoundError):
            list(execution_errors([self.root / "absent.jsonl"]))


class TutorialPausePolicyTests(unittest.TestCase):
    def setUp(self):
        script = (REPO_ROOT / "scripts/test.sh").read_text(encoding="utf-8")
        self.pattern = re.compile(re.search(r"^tutorial='([^']+)'$", script, re.M)[1])

    def test_practice_is_optional_but_launch_and_permissions_still_run(self):
        first_run = REPO_ROOT / "Tests/TypingAssistantCoreTests/FirstRunTests.swift"
        names = set(re.findall(r"@Test\b.*?\bfunc\s+(\w+)", first_run.read_text(encoding="utf-8"), re.S))
        practice = {
            "bothWordsCanBeFixedWhateverKeyboardIsOn",
            "thePracticeBeginsWithAWordThatTheReaderKnows",
            "thePracticeFixesWhatTheShortcutWouldFix",
            "theFirstRunIsTheTwoWordsAndSkipLeavesThem",
            "voiceOverHearsTheWordTheResultAndTheKeys",
            "tabLeavesThePracticeField",
            "tutorialFirstRunStepsFit",
            "theFirstRunWorksWithTheKeyboardAlone",
            "settingsOrQuittingEndThePracticeWithoutAskingForThePermission",
        }
        self.assertEqual(
            {name for name in names if self.pattern.search(f"TypingAssistantCoreTests.{name}()")},
            practice,
        )

    def test_only_the_paused_plans_reference_filtered_cases(self):
        filtered = {}
        for path in (REPO_ROOT / "docs/diagnostics").glob("*.json"):
            reference = json.loads(path.read_text(encoding="utf-8"))["test"]
            name = reference.partition("#")[2]
            if self.pattern.search(f"TypingAssistantCoreTests.{name}()"):
                filtered[path.relative_to(REPO_ROOT).as_posix()] = reference
        self.assertEqual(filtered, PAUSED_TUTORIAL_PLANS)


if __name__ == "__main__":
    unittest.main()
