#!/usr/bin/env python3
"""Synthetic, offline tests for check-model-benchmarks.py."""

import json
import runpy
import tempfile
import unittest
from pathlib import Path

gate = runpy.run_path(Path(__file__).with_name("check-model-benchmarks.py"))
GGUF = {"id": "Old", "revision": "a" * 40, "bytes": 1, "sha256": "b" * 64}
PACK = {"id": "Pack", "revision": None, "bytes": 1, "sha256": "c" * 64}
PINNED = {"chinda4": GGUF, "gemmaANE": PACK}
SOURCE = f"""
struct LocalModel {{
  static let oldRevision = "{GGUF['revision']}"
  static let old = LocalModel(
    id: "Old", title: "Old",
    url: gguf("org/old", revision: oldRevision, file: "old.gguf"),
    bytes: 1, sha256: "{GGUF['sha256']}", profile: .old)
  static let catalog = [old]
  static let pack = LocalModel(
    id: "Pack", title: "Pack", url: URL(string: "https://example.org/pack")!,
    bytes: 1, sha256: "{PACK['sha256']}", profile: .gemmaANE)
  static var packs: [LocalModel] {{
    #if arch(arm64)
      if #available(macOS 15, *) {{ return [.pack] }}
    #endif
    return []
  }}
  static var allModels: [LocalModel] {{ packs + catalog }}
}}
"""
NEW = SOURCE.replace("  static let catalog = [old]", f"""
  static let next = LocalModel(
    id: "Next", title: "Next",
    url: gguf("org/next", revision: "{'d' * 40}", file: "next.gguf"),
    bytes: 1, sha256: "{'e' * 64}", profile: .next)
  static let catalog = [old, next]""")
NEXT = {"id": "Next", "revision": "d" * 40, "bytes": 1, "sha256": "e" * 64}


def case(key, old, new):
    def result(side, score):
        if score is None:
            return {"failure": "rejected", "score": 0}
        return {"output": f"{key} {side}", "score": score, "note": "synthetic"}

    return {"id": key, "source": key, "instruction": "polish", "check": "retain negation",
            "incumbent": result("old", old), "candidate": result("new", new)}


class BenchmarkTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.proof = {"incumbent": GGUF, "candidate": NEXT, "task": "rewrite",
                      "criteria": "preserve meaning", "mode": "custom", "build": "test",
                      "method": "synthetic", "cases": [case("one", 1, 2)]}

    def check(self, source=NEW):
        return gate["check"](source, PINNED, self.directory, lambda: [gate["catalog"](SOURCE)])

    def save(self, name="Next"):
        (self.directory / f"{name}.json").write_text(json.dumps(self.proof), encoding="utf-8")

    def test_unchanged_and_retired(self):
        self.assertEqual(self.check(SOURCE), 2)
        self.assertEqual(self.check(SOURCE.replace("[.pack]", "[]")), 1)
        self.assertEqual(self.check(SOURCE.replace("[old]", "[]")), 1)

    def test_missing_evidence_for_either_route_and_changed_identity(self):
        for source in (NEW, SOURCE.replace('"Old"', '"Renamed"'),
                       SOURCE.replace(GGUF["revision"], "f" * 40),
                       SOURCE.replace(GGUF["sha256"], "f" * 64),
                       SOURCE.replace("bytes: 1", "bytes: 2"),
                       SOURCE.replace(PACK["sha256"], "f" * 64),
                       SOURCE.replace('"Pack"', '"Imported"')):
            with self.subTest(source=source), self.assertRaisesRegex(ValueError, "missing benchmark"):
                self.check(source)

    def test_unrecognized_or_ambiguous_swift_fails_closed(self):
        for source in (SOURCE.replace("[old]", "[old]\n    + [other]"),
                       SOURCE.replace("[old]", "[old]\n  // extra\n    + [other]"),
                       SOURCE.replace("[.pack]", "[.pack] + [.other]"),
                       SOURCE.replace("packs + catalog", "catalog"),
                       SOURCE.replace("oldRevision,", "someFunction(),"),
                       NEW.replace('"Next"', '"Old"'), SOURCE.replace("[old]", "[missing]")):
            with self.subTest(source=source), self.assertRaises(ValueError):
                self.check(source)

    def test_win_with_rejections_and_equal_serious_errors(self):
        self.proof["cases"] += [case("two", 0, 0), case("three", 1, None)]
        self.save()
        self.assertEqual(self.check(), 3)

    def test_replacement_must_beat_its_own_previous_weights(self):
        changed = SOURCE.replace(PACK["sha256"], "f" * 64)
        self.proof["candidate"] = dict(PACK, sha256="f" * 64)
        self.save("Pack")
        with self.assertRaisesRegex(ValueError, "expected incumbent"):
            self.check(changed)
        self.proof["incumbent"] = PACK
        self.save("Pack")
        self.assertEqual(self.check(changed), 2)

    def test_later_revisions_face_the_immediate_incumbent(self):
        current = dict(NEXT, sha256="f" * 64)
        previous = dict(GGUF, revision="f" * 40)
        snapshots = [{"Next": current}, {"Next": NEXT}, {"Old": previous}]
        self.assertEqual(gate["incumbent_for"](current, PINNED, snapshots), NEXT)
        self.assertEqual(gate["incumbent_for"](NEXT, PINNED, snapshots[1:]), previous)

    def test_speed_tie_loss_rejection_and_meaning_regression(self):
        for cases in ([case("tie", 2, 2)], [case("loss", 2, 1)],
                      [case("failed", 1, None)], [case("win", 1, 2), case("risk", None, 0)]):
            cases[0]["incumbent"]["ms"] = 200
            cases[0]["candidate"]["ms"] = 1
            self.proof["cases"] = cases
            self.save()
            with self.subTest(cases=cases), self.assertRaisesRegex(ValueError, "no quality win"):
                self.check()

    def test_mismatched_models_or_unpaired_cases(self):
        row = case("one", 1, 2)
        for change in ({"incumbent": NEXT}, {"candidate": dict(NEXT, revision="a" * 40)},
                       {"candidate": dict(NEXT, sha256="a" * 64)},
                       {"candidate": dict(NEXT, bytes=True)}, {"task": "other"},
                       {"criteria": " "}, {"cases": []}, {"cases": [row, row]},
                       {"cases": [{k: v for k, v in row.items() if k != "incumbent"}]}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                gate["compare"]({**self.proof, **change}, GGUF, NEXT)

    def test_invalid_judgments_cannot_create_a_win(self):
        row = self.proof["cases"][0]
        for change in ({"score": True}, {"score": 2.0}, {"score": 3}, {"failure": "failed"},
                       {"output": ""}, {"output": row["incumbent"]["output"]},
                       {"id": "other"}, {"task": "translation"}, {"criteria": "different"},
                       {"source": "different"}, {"instruction": "different"}, {"ms": 0}):
            row["candidate"] = {"output": "new", "score": 2, **change}
            with self.subTest(change=change), self.assertRaises(ValueError):
                gate["compare"](self.proof, GGUF, NEXT)
        row["candidate"] = {"failure": "rejected", "score": 2}
        with self.assertRaisesRegex(ValueError, "failure requires"):
            gate["compare"](self.proof, GGUF, NEXT)

    def test_duplicate_json_fields_are_not_silently_overwritten(self):
        (self.directory / "Next.json").write_text('{"cases": [], "cases": []}')
        with self.assertRaisesRegex(ValueError, "duplicate JSON key"):
            self.check()

    def test_single_root_commit_baseline_fixture(self):
        import subprocess
        with tempfile.TemporaryDirectory() as repo:
            root = Path(repo)
            src = root / "Sources/TypingAssistant/LocalModels.swift"
            src.parent.mkdir(parents=True)
            src.write_text(SOURCE, encoding="utf-8")
            baseline_file = root / "baseline.json"
            baseline_file.write_text(json.dumps(PINNED), encoding="utf-8")
            env = {
                "GIT_AUTHOR_NAME": "Test",
                "GIT_AUTHOR_EMAIL": "test@example.com",
                "GIT_COMMITTER_NAME": "Test",
                "GIT_COMMITTER_EMAIL": "test@example.com",
            }
            subprocess.check_call(["git", "init", "-b", "main"], cwd=root, stdout=subprocess.DEVNULL)
            subprocess.check_call(["git", "add", "."], cwd=root, stdout=subprocess.DEVNULL)
            subprocess.check_call(
                ["git", "commit", "-m", "chore: initial"], cwd=root, env=env, stdout=subprocess.DEVNULL
            )
            revisions = subprocess.check_output(
                ["git", "log", "--first-parent", "--format=%H", "--",
                 "Sources/TypingAssistant/LocalModels.swift"],
                cwd=root, text=True,
            ).splitlines()
            self.assertEqual(len(revisions), 1)
            pinned = gate["baseline"](baseline_file)
            self.assertEqual(
                gate["check"](src.read_text(encoding="utf-8"), pinned, self.directory,
                              lambda: [gate["catalog"](src.read_text(encoding="utf-8"))]),
                2,
            )


if __name__ == "__main__":
    unittest.main()
