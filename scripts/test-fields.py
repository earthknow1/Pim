#!/usr/bin/env python3
"""Replay Pim's synthetic text-field tests by family, without opening any app."""

import argparse
import os
import runpy
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parent.parent
SUITE = "FieldReplayTests"
SOURCE = f"Tests/TypingAssistantCoreTests/{SUITE}.swift"
IMK_TESTS = (
    "PimTypingSessionTests", "KeyboardClientTests", "PimKeyTests",
    "PimKeyboardHandoffTests", "KeyboardPanelTests", "KeyboardPreferencesTests",
    "KeyboardLabTests", "KeyboardLabRowTests",
)
FAMILIES = {
    "native": "ordinary Mac text areas with a readable caret",
    "keyboard": "readable fields that only accept keyboard edits",
    "web": "web text areas, allowed only after opting in",
    "selection": "editors without a usable caret, where text must be selected first",
    "blocked": "protected fields that Pim must leave alone",
    "imk": "Pim Keyboard composition, correction and shortcut handoff using synthetic clients",
}


def verify(report, families):
    test_names = runpy.run_path(ROOT / "scripts/check-repo.py")["test_names"]
    completed = runpy.run_path(ROOT / "scripts/check-diagnostics.py")["completed_swift_tests"]
    names = test_names(ROOT, [SOURCE])
    prefixes = tuple(name for name in FAMILIES if name != "imk")
    ungrouped = sorted(name for name in names if not name.startswith(prefixes))
    if ungrouped:
        sys.exit(f"error: prefix {', '.join(ungrouped)} in {SOURCE} with one of {', '.join(prefixes)}.")

    passed = set(completed(report, require_clean=True))
    missing = []
    for family in families:
        if family == "imk":
            expected = set()
            for suite in IMK_TESTS:
                source = f"Tests/TypingAssistantCoreTests/{suite}.swift"
                tests = test_names(ROOT, [source])
                if not tests:
                    sys.exit(f"error: no tests declared in {source}")
                expected.update(f"{source}#{name}" for name in tests)
        else:
            expected = {f"{SOURCE}#{name}" for name in names if name.startswith(family)}
        if not expected:
            sys.exit(f"error: no {family} tests declared in {SOURCE}")
        print(f"{family}: {len(expected & passed)}/{len(expected)} test functions passed")
        missing.extend(sorted(expected - passed))
    if missing:
        sys.exit("error: missing, skipped or unsuccessful field tests:\n" + "\n".join(missing))


def main():
    parser = argparse.ArgumentParser(
        description=__doc__,
        epilog="families:\n" + "\n".join(f"  {name:<11}{text}" for name, text in FAMILIES.items()),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("family", nargs="?", choices=FAMILIES, help="family to run (default: all)")
    parser.add_argument("--report", type=Path, help="check an existing Swift Testing JSONL report without running tests")
    args = parser.parse_args()
    families = [args.family] if args.family else list(FAMILIES)

    try:
        if args.report:
            return verify(args.report, families)
        replay = [name for name in families if name != "imk"]
        patterns = [rf"\.{SUITE}/(?:{'|'.join(replay)})\w*\("] if replay else []
        if "imk" in families:
            patterns.extend(IMK_TESTS)
        pattern = "|".join(patterns)
        with TemporaryDirectory(prefix="pim-fields-") as results:
            subprocess.run(["sh", "scripts/build-rust.sh"], cwd=ROOT, check=True)
            subprocess.run(
                ["sh", "scripts/run-swift-tests.sh", "fields", "--filter", pattern],
                cwd=ROOT, env={**os.environ, "TA_SWIFT_TEST_RESULTS": results}, check=True,
            )
            verify(Path(results) / "fields.jsonl", families)
    except subprocess.CalledProcessError as error:
        return error.returncode
    except (OSError, ValueError, KeyError) as error:
        sys.exit(f"error: cannot confirm which tests ran: {error}")


if __name__ == "__main__":
    sys.exit(main())
