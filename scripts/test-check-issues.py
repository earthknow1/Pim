#!/usr/bin/env python3

import runpy
import subprocess
import tempfile
import unittest
from pathlib import Path


checker = runpy.run_path(Path(__file__).with_name("check-issues.py"))
content_errors = checker["content_errors"]
failures = checker["failures"]


class IssueContentTests(unittest.TestCase):
    def test_accepts_canonical_statuses_and_closed_resolution(self):
        for label in (
            "needs-triage",
            "needs-info",
            "ready-for-agent",
            "ready-for-human",
            "wontfix",
        ):
            with self.subTest(label=label):
                self.assertEqual(list(content_errors(f"# Title\n\nStatus: {label}\n")), [])
        self.assertEqual(list(content_errors("# Title\n\nBrief\n\nResolution: closed\n")), [])

    def test_rejects_unknown_late_or_conflicting_metadata(self):
        for content in (
            "# Title\n\nStatus: closed",
            "# Title\n\nStatus: Ready-for-Agent",
            "# Title\n\nResolution: ready-for-human",
            "# Title\n\nStatus: ready-for-agent\nResolution: closed",
            "# Title\n\nStatus: ready-for-agent\nStatus: needs-info",
            "# Title\n\n## Details\n\nStatus: ready-for-agent",
            "# Title\n\nBrief",
        ):
            with self.subTest(content=content):
                self.assertTrue(list(content_errors(content)))

    def test_comments_must_be_the_final_h2_and_may_contain_subsections(self):
        top = "# Title\n\nStatus: needs-info\n"
        self.assertEqual(
            list(content_errors(top + "## Details\n\n## Comments\n### Reply\n")),
            [],
        )
        for body in (
            "## Comments\n## Details\n",
            "## Comments\n## Comments\n",
            "### Comments\n",
            "# Second issue\n",
        ):
            with self.subTest(body=body):
                self.assertTrue(list(content_errors(top + body)))

    def test_ignores_h1_status_and_comments_examples_in_fenced_code(self):
        for fence in ("```", "~~~"):
            content = (
                "# Title\n\nStatus: ready-for-agent\n\n## Details\n"
                f"{fence}md\n# Other title\nStatus: closed\n## Comments\n{fence}\n"
                "## Acceptance\n"
            )
            self.assertEqual(list(content_errors(content)), [])


class TrackedIssueTests(unittest.TestCase):
    def test_only_checks_tracked_issue_markdown_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q", root], check=True)

            def issue(relative, *, tracked=True):
                path = root / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("# Title\n\nStatus: needs-info\n", encoding="utf-8")
                if tracked:
                    subprocess.run(["git", "add", "--", relative], cwd=root, check=True)

            issue(".scratch/example/issues/01-first.md")
            issue(".scratch/example/issues/100-later.md")
            issue(".scratch/other-feature/issues/01-first.md")
            issue(".scratch/example/issues/untracked.md", tracked=False)
            issue(".scratch/example/evals/99-ignored.md")
            self.assertEqual(list(failures(root)), [])

            issue(".scratch/example/issues/01-duplicate.md")
            issue(".scratch/example/issues/00-zero.md")
            issue(".scratch/example/issues/002-leading-zero.md")
            issue(".scratch/BadFeature/issues/02-invalid-slug.md")
            issue(".scratch/example/issues/nested/02-misplaced.md")
            issue(".scratch/example/issues/03-uppercase.MD")
            issue(".scratch/missing-first/issues/02-second.md")
            errors = {path.name: error for path, error in failures(root)}
            self.assertEqual(
                set(errors),
                {
                    "01-first.md", "00-zero.md", "002-leading-zero.md",
                    "02-invalid-slug.md", "02-misplaced.md", "03-uppercase.MD", "02-second.md",
                },
            )
            self.assertIn("duplicate issue number", errors["01-first.md"])
            self.assertIn("start at 01", errors["02-second.md"])


if __name__ == "__main__":
    unittest.main()
