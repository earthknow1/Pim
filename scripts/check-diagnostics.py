#!/usr/bin/env python3
"""Check Pim feature diagnostics in the working tree, Git history or CI results."""

import argparse
import json
import plistlib
import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
POLICY = "scripts/check-diagnostics.py"
VERSION = "Resources/Info.plist"
PLANS = "docs/diagnostics/"
FEATURE = re.compile(r"^(?:feat|feature)\b", re.I)
MAINTENANCE = re.compile(
    r"^(?:fix|perf|refactor|chore|build|ci|test|docs|style|revert)(?:\([^)]+\))?!?: ", re.I
)
PRODUCTION = (
    "Sources/", "rust/src/", "rust/layout-engine/src/", "rust/thaibreak/src/", "native/", "Resources/",
)
TEST = re.compile(
    r"(?:Tests/.+\.swift|rust/(?:src|tests)/.+\.(?:rs|c)|scripts/test-[\w.-]+\.(?:sh|py))#(\w+)"
)
# scripts/test.sh pauses these tutorial plans until the tutorial is redesigned.
# Each entry still requires the named @Test declaration to exist in the checked-out file.
PAUSED_TUTORIAL_PLANS = {
    "docs/diagnostics/tutorial.json":
        "Tests/TypingAssistantCoreTests/TutorialTests.swift#tutorialPracticeStaysLocal",
    "docs/diagnostics/tutorial-input.json":
        "Tests/TypingAssistantCoreTests/TutorialInputTests.swift#tutorialPhysicalKeysFollowPressAndRelease",
    "docs/diagnostics/tutorial-keyboard.json":
        "Tests/TypingAssistantCoreTests/TutorialTests.swift#tutorialKeyboardUsesConfiguredKeys",
    "docs/diagnostics/tutorial-live.json":
        "Tests/TypingAssistantCoreTests/TutorialLiveTests.swift#tutorialLiveUsesCurrentInputAndRejectsLateResults",
}
SWIFT_SKIP = re.compile(r'//[^\n]*|/\*.*?\*/|"""[\s\S]*?"""|"(?:\\.|[^"\\])*"', re.S)
METADATA = {
    "time", "version", "build", "commit", "stage", "action", "app", "method", "status",
    "milliseconds", "source", "target", "model", "fallbackFromError", "helperExitCode",
    "accessibility", "eventTap", "traceID", "origin", "error", "ocrFallback",
}


def git(*args):
    return subprocess.check_output(["git", "--no-optional-locks", *args], cwd=ROOT).decode()


def read(revision, path):
    if revision:
        return git("show", f"{revision}:{path}")
    return (ROOT / path).read_text(encoding="utf-8")


def changes(base, head):
    revisions = [base, head] if head else [base]
    parts = git("diff", "--name-status", "--no-renames", "-z", *revisions, "--").split("\0")
    paths = dict(zip(parts[1::2], parts[0::2]))
    if not head:
        for path in git("ls-files", "--others", "--exclude-standard", "-z").split("\0"):
            if path:
                paths[path] = "A"
    return paths


def version(revision):
    value = plistlib.loads(read(revision, VERSION).encode())["CFBundleShortVersionString"]
    major, minor, _ = map(int, value.split("."))
    return major, minor


def requires_plan(subject, paths, base, head):
    if FEATURE.match(subject.strip()):
        return True
    if VERSION in paths and version(head) > version(base):
        return True
    # An unclassified app change cannot silently bypass the feature convention.
    return not MAINTENANCE.match(subject) and any(
        path != VERSION and path.startswith(PRODUCTION) for path in paths
    )


def plan_errors(plan, paths, base, head, *, new):
    if not isinstance(plan, dict):
        yield "expected a JSON object"
        return

    silent = "noLogReason" in plan
    narrative = {"boundary", "privacy", "verification"}
    narrative.update({"noLogReason"} if silent else {"success", "failure", "cancellation"})
    extra = plan.keys() - narrative - {"source", "test", "metadata"}
    if extra:
        yield f"unexpected fields: {', '.join(sorted(extra))}"
    seen = set()
    for field in sorted(narrative):
        value = plan.get(field)
        text = " ".join(value.casefold().split()) if isinstance(value, str) else ""
        if (
            len(re.findall(r"\w", text)) < 16 or text in seen
            or re.search(r"\b(?:todo|tbd|fixme|placeholder|lorem ipsum)\b", text)
        ):
            yield f"{field} needs a distinct, concrete explanation"
        seen.add(text)

    fields = plan.get("metadata")
    if silent:
        if fields != []:
            yield "noLogReason requires an empty metadata list"
    elif (
        not isinstance(fields, list) or not all(isinstance(f, str) for f in fields)
        or len(set(fields)) != len(fields) or not {"stage", "status"} <= set(fields) <= METADATA
    ):
        yield "metadata must include stage and status and only approved DiagnosticEvent keys"

    source = plan.get("source")
    if (
        not isinstance(source, str) or not source.startswith(PRODUCTION)
        or source == VERSION or (new and paths.get(source) not in {"A", "M"})
    ):
        yield "source must name an application file added or modified in this change"
    reference = plan.get("test")
    match = TEST.fullmatch(reference) if isinstance(reference, str) else None
    test = reference.partition("#")[0] if match else None
    if not match or (new and paths.get(test) not in {"A", "M"}):
        yield "test must name a changed test file and a new case as path#name"
    elif new:
        # Match declarations rather than mentions in prose, comments or calls.
        declaration = r"(?:@.* +)?(?:(?:async|pub|static|private) +)*(?:func|fn|def|void|int) +"
        if test.endswith(".sh"):
            declaration = ""
        symbol = re.compile(rf"(?m)^[ \t]*{declaration}{match[1]}\s*\(")
        if not symbol.search(read(head, test)) or (
            paths[test] == "M" and symbol.search(read(base, test))
        ):
            yield f"test case {match[1]} must be introduced in this change"


def check_change(base, head, subject):
    paths = changes(base, head)
    plans = [p for p in paths if p.startswith(PLANS)]
    if requires_plan(subject, paths, base, head) and not any(paths[p] == "A" for p in plans):
        yield f"feature needs a new {PLANS}<feature>.json (see docs/diagnostics.md)"
    for path in plans:
        if not re.fullmatch(PLANS + r"[a-z0-9]+(?:-[a-z0-9]+)*\.json", path):
            yield f"{path}: expected a lower-case feature slug and .json"
        elif paths[path] not in {"A", "M"}:
            yield f"{path}: keep historical decisions in the registry"
        else:
            try:
                plan = json.loads(read(head, path))
            except ValueError as error:
                yield f"{path}: invalid JSON: {error}"
                continue
            for error in plan_errors(plan, paths, base, head, new=paths[path] == "A"):
                yield f"{path}: {error}"


def history_errors(base, head, title):
    # A first push can contain years of older features. Start at policy adoption,
    # including that commit. An all-zero before SHA means a newly created branch.
    additions = git("log", "--reverse", "--diff-filter=A", "--format=%P", head, "--", POLICY)
    if not additions:
        raise ValueError(f"cannot find {POLICY} in history, fetch the full history")
    revisions = [head, *(f"^{p}" for p in additions.splitlines()[0].split())]
    if base != "0" * 40:
        revisions.append(f"^{base}")
    log = git("log", "--reverse", "--format=%H%x00%P%x00%s", *revisions, "--")
    for line in log.splitlines():
        commit, parents, subject = line.split("\0", 2)
        if not parents or (" " in parents and not FEATURE.match(subject.strip())):
            continue
        for error in check_change(parents.split()[0], commit, subject):
            yield f"{commit[:12]}: {error}"
    if FEATURE.match(title.strip()):
        start = git("merge-base", base, head).strip()
        for error in check_change(start, head, title):
            yield f"feature PR: {error}"


def completed_swift_tests(report, *, require_clean=False):
    """Read source identities and completion events from one Swift Testing process."""
    tests = []
    events = defaultdict(set)
    run_ended = False
    with report.open(encoding="utf-8") as stream:
        for line in stream:
            record = json.loads(line)
            payload = record["payload"]
            if record["kind"] == "test" and payload["kind"] == "function":
                tests.append(payload)
            if record["kind"] == "event":
                if payload["kind"] == "runEnded":
                    run_ended = True
                elif "testID" in payload:
                    events[payload["testID"]].add(payload["kind"])
    if not run_ended:
        raise ValueError(f"{report}: Swift Testing run did not finish")

    for test in tests:
        outcomes = events[test["id"]]
        if require_clean and "issueRecorded" in outcomes:
            continue
        if not {"testStarted", "testEnded"} <= outcomes or outcomes & {
            "testSkipped", "testCancelled", "testCaseCancelled"
        }:
            continue
        location = test["sourceLocation"]
        file_path = location.get("filePath") or location.get("_filePath")
        if file_path:
            source = Path(file_path).resolve()
        else:
            # Some Swift Testing versions report only the module and file name.
            module, file_name = location["fileID"].split("/", 1)
            matches = list((ROOT / "Tests" / module).rglob(file_name))
            if len(matches) != 1:
                continue
            source = matches[0].resolve()
        if source.is_relative_to(ROOT):
            name = test["name"].partition("(")[0]
            yield f"{source.relative_to(ROOT).as_posix()}#{name}"


def is_paused_tutorial(plan_path, reference):
    if PAUSED_TUTORIAL_PLANS.get(plan_path) != reference:
        return False
    test_path, _, test_name = reference.partition("#")
    source = ROOT / test_path
    if not source.is_file():
        return False
    # Only the four named, unparameterized tutorial tests qualify. A missing or
    # renamed declaration must fail even when the entire suite is paused.
    code = SWIFT_SKIP.sub(" ", source.read_text(encoding="utf-8"))
    return bool(re.search(rf"(?m)^[ \t]*@Test\s+(?:@MainActor\s+)?func\s+{test_name}\s*\(", code))


def execution_errors(reports):
    completed = {test for report in reports for test in completed_swift_tests(report)}
    # Reports describe the checked-out code, so inspect current plans independently
    # of the registry at each historical commit.
    for path in sorted((ROOT / PLANS).glob("*.json")):
        name = path.relative_to(ROOT).as_posix()
        plan = json.loads(path.read_text(encoding="utf-8"))
        reference = plan.get("test") if isinstance(plan, dict) else None
        if not isinstance(reference, str) or not TEST.fullmatch(reference):
            yield f"{name}: expected a standard CI behavioral test as path#name"
        elif reference in completed:
            continue
        elif is_paused_tutorial(name, reference):
            print(f"{name}: skipped, {reference} is paused")
        else:
            yield f"{name}: {reference} did not complete in standard CI"


def required_test_errors(report, reference):
    if reference not in set(completed_swift_tests(report)):
        yield f"{reference} did not complete in {report}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--subject", default="", help="planned commit subject for the working tree")
    mode.add_argument("--base", help="exclusive Git base for committed changes")
    mode.add_argument(
        "--swift-results", nargs="+", type=Path, metavar="REPORT",
        help="Swift Testing JSONL reports from standard CI for the checked-out plans",
    )
    mode.add_argument(
        "--require-swift-test", nargs=2, metavar=("REPORT", "TEST"),
        help="require one completed path#name case in a dedicated Swift Testing report",
    )
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--pr-title", default="")
    args = parser.parse_args()
    if not args.base and (args.pr_title or args.head != "HEAD"):
        parser.error("--head and --pr-title require --base")
    try:
        if args.require_swift_test:
            report, reference = args.require_swift_test
            errors = list(required_test_errors(Path(report), reference))
        elif args.swift_results:
            errors = list(execution_errors(args.swift_results))
        elif args.base:
            errors = list(history_errors(args.base, args.head, args.pr_title))
        else:
            errors = list(check_change("HEAD", None, args.subject))
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError, plistlib.InvalidFileException) as error:
        parser.error(str(error))
    for error in errors:
        print(error, file=sys.stderr)
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main())
