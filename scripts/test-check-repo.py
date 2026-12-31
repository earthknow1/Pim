#!/usr/bin/env python3

import hashlib
import runpy
import subprocess
import tempfile
import unittest
from pathlib import Path


checker = runpy.run_path(str(Path(__file__).with_name("check-repo.py")))
errors = checker["errors"]
commit_errors = checker["commit_errors"]
message_errors = checker["message_errors"]
push_errors = checker["push_errors"]
PIN = "a" * 40
WORKFLOW = f"""on: pull_request
permissions:
  contents: read
jobs:
  checks:
    steps:
      - uses: actions/checkout@{PIN} # v6
        with:
          persist-credentials: false
      - uses: example/toolchain@{PIN} # stable
      - run: swift test --no-parallel --filter conversionKeepsText
"""
DOWNLOAD = """hash=abc
curl --fail "$url" -o src.tar.gz
printf '%s  %s\\n' "$hash" src.tar.gz | shasum -a 256 -c -
tar -xzf src.tar.gz
"""


class RepositoryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="pim-check-repo-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        self.write("Tests/A.swift", "@Test(arguments: [1]) @MainActor\nfunc conversionKeepsText(n: Int) {}\n")
        self.write(".github/workflows/ci.yml", WORKFLOW)
        self.write("scripts/build.sh", DOWNLOAD)
        self.write("scripts/test.sh", "")

    def write(self, name, content):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    def assert_refused(self, name, content, *parts):
        self.write(name, content)
        found = list(errors(self.root))
        self.assertEqual(len(found), 1, found)
        for part in parts:
            self.assertIn(part, found[0])

    def test_brain_rejects_an_orphan_even_with_a_link_in_example_code(self):
        self.write("brain/codebase/focus.md", "# Focus\n")
        self.assert_refused("brain/index.md", "# Brain\n```md\n- [Focus](codebase/focus.md)\n```\n",
                            "brain/codebase/focus.md")

    def test_brain_requires_an_index_and_rejects_broken_links(self):
        self.assert_refused("brain/codebase/focus.md", "# Focus\n", "add the project index")
        self.write("brain/index.md", "# Brain\n- [Focus](codebase/focus.md)\n")
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("brain/index.md", "# Brain\n- [Focus](codebase/focus.md)\n- [Gone](gone.md)\n",
                            "gone.md")

    def test_brain_rejects_duplicate_links_and_private_paths(self):
        link = "- [Focus](codebase/focus.md)\n"
        self.write("brain/codebase/focus.md", "# Focus\n")
        self.assert_refused("brain/index.md", "# Brain\n" + link * 2, "duplicate link")
        self.write("brain/index.md", "# Brain\n" + link)
        self.assert_refused("brain/codebase/focus.md", "# Focus\n" + "/Users/" + "someone/private", "folder")

    def test_brain_requires_markdown_links_and_portable_names(self):
        self.assert_refused("brain/index.md", "# Brain\n- [[codebase/topic]]\n", "Markdown link")
        self.write("brain/index.md", "# Brain\n- [Topic](codebase/Not-portable.md)\n")
        self.assert_refused("brain/codebase/Not-portable.md", "# Topic\n", "lowercase")

    def stage(self, *paths):
        subprocess.run(["git", "add", "--", *paths], cwd=self.root, check=True)

    def test_brain_checks_the_staged_index_before_a_note_is_added(self):
        self.write("brain/index.md", "# Brain\n- [Focus](codebase/focus.md)\n")
        self.write("brain/codebase/focus.md", "# Focus\n")
        self.assertEqual(list(errors(self.root)), [])
        self.stage("brain/index.md")
        self.assertTrue(any("staged" in e and "focus.md" in e for e in errors(self.root)))
        self.stage("brain/codebase/focus.md")
        self.assertEqual(list(errors(self.root)), [])

    def test_brain_checks_staged_content_even_if_the_worktree_is_fixed(self):
        self.write("brain/index.md", "# Brain\n")
        self.write("brain/codebase/focus.md", "# Focus\n")
        self.stage("brain")
        self.write("brain/index.md", "# Brain\n- [Focus](codebase/focus.md)\n")
        self.assertTrue(any("staged" in e and "focus.md" in e for e in errors(self.root)))
        self.stage("brain/index.md")
        self.assertEqual(list(errors(self.root)), [])

    def test_brain_requires_the_content_of_an_intent_to_add_note(self):
        self.write("brain/index.md", "# Brain\n- [Focus](./codebase/focus.md)\n")
        self.write("brain/codebase/focus.md", "# Focus\n")
        self.stage("brain/index.md")
        subprocess.run(["git", "add", "-N", "--", "brain/codebase/focus.md"], cwd=self.root, check=True)
        self.assertTrue(any("staged" in e and "focus.md" in e for e in errors(self.root)))

    def test_brain_catches_contact_details_left_only_in_the_index(self):
        self.write("brain/index.md", "# Brain\n- [Focus](codebase/focus.md)\n")
        self.write("brain/codebase/focus.md", "# Focus\nperson@example.invalid\n")
        self.stage("brain")
        self.write("brain/codebase/focus.md", "# Focus\n")
        self.assertTrue(any("staged" in e and "email" in e for e in errors(self.root)))

    def test_brain_accepts_dot_slash_and_counts_equivalent_links_once(self):
        self.write("brain/codebase/focus.md", "# Focus\n")
        index = "# Brain\n- [Focus](./codebase/focus.md)\n"
        self.write("brain/index.md", index)
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("brain/index.md", index + "- [Again](codebase/focus.md)\n", "duplicate link")

    def test_brain_flags_contact_details_without_echoing_them(self):
        self.write("brain/index.md", "# Brain\n- [Focus](codebase/focus.md)\n")
        for detail in ("person@example.invalid", "~/Library/Example"):
            with self.subTest(detail=detail):
                self.write("brain/codebase/focus.md", "# Focus\n" + detail + "\n")
                found = list(errors(self.root))
                self.assertEqual(len(found), 1, found)
                self.assertNotIn(detail, found[0])

    def test_accepts_a_clean_repository(self):
        self.assertEqual(list(errors(self.root)), [])

    def test_refuses_a_glossary_name_that_the_app_does_not_show(self):
        self.write("Sources/App/Strings.swift", 'let undo = Localized("คืนข้อความเดิม", "Undo")\n')
        self.write("GLOSSARY.md", 'ชื่อสำหรับผู้ใช้คือ "Undo" หรือ "คืนข้อความเดิม".\n')
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("GLOSSARY.md", 'ชื่อสำหรับผู้ใช้คือ "Undo / Redo".\n', "GLOSSARY.md:1", "'Redo'")

    def test_refuses_a_button_that_the_guide_names_and_the_app_does_not_have(self):
        self.write("Sources/App/Strings.swift", 'let off = Localized("ปิด Pim ใน %@", "Turn off Pim in %@")\n')
        self.write("docs/guide.md", "เลือก **ปิด Pim ใน…** หรือ **กด ⇧⌫ ซ้ำ** แล้วเปิด **System Settings → ปิด Pim**\n")
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("docs/guide.md", "เลือก **ปิดผู้ช่วยใน…**\n", "docs/guide.md:1", "'ปิดผู้ช่วยใน…'")

    def test_refuses_a_menu_path_that_the_app_does_not_have(self):
        self.write("Sources/App/Strings.swift", 'let a = Localized("ทั่วไป", "General")\n')
        self.write("a.md", "Open Settings → General and Settings → ทั่วไปแล้ว. System Settings → Sound\n")
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("a.md", "Open **Settings → Basics** first\n", "a.md:1", "'Basics first'")

    def test_menu_labels_end_before_anything_except_ascii_letters(self):
        self.write("Sources/App/Strings.swift", 'let labels = ["Go…", "OK"]\n')
        self.write("a.md", "Settings → Go\nSettings → Goé\nSettings → Go_2\nSettings → Go3\n")
        self.assertEqual(list(errors(self.root)), [])
        for step in ("GoA", "Gone", "OK"):
            self.assert_refused("a.md", f"Settings → {step}\n", f"'{step}'")

    def test_menu_label_of_only_ellipses_matches_an_empty_prefix(self):
        self.write("Sources/App/Strings.swift", 'let label = "………"\n')
        self.write("a.md", "Settings → ทั่วไป\n")
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("a.md", "Settings → General\n", "'General'")

    def test_refuses_actions_that_can_change(self):
        for name in ("actions/checkout", "example/toolchain"):
            for version in ("v6", "main", PIN[:12]):
                with self.subTest(name=name, version=version):
                    changed = WORKFLOW.replace(f"{name}@{PIN}", f"{name}@{version}")
                    self.assert_refused(".github/workflows/ci.yml", changed, name, "pin the commit")

    def test_refuses_a_token_left_for_later_steps(self):
        without = WORKFLOW.replace("        with:\n          persist-credentials: false\n", "")
        self.assert_refused(".github/workflows/ci.yml", without, "ci.yml:7", "persist-credentials")
        kept = WORKFLOW.replace("persist-credentials: false", "persist-credentials: true")
        self.assert_refused(".github/workflows/ci.yml", kept, "persist-credentials: false")
        self.write(".github/workflows/ci.yml", WORKFLOW.replace("credentials: false", "credentials: false # no push"))
        self.assertEqual(list(errors(self.root)), [])

    def test_refuses_workflows_with_too_many_rights(self):
        self.assert_refused(
            ".github/workflows/ci.yml", WORKFLOW.replace("on: pull_request", "on:\n  pull_request_target:"),
            "use pull_request")
        self.assert_refused(
            ".github/workflows/ci.yml", WORKFLOW.replace("permissions:\n  contents: read\n", ""),
            "contents: read")
        self.write(".github/workflows/ci.yml", "# never pull_request_target\n" + WORKFLOW)
        self.assertEqual(list(errors(self.root)), [])
        for trigger in ("on: pull_request_target", "on: [push, pull_request_target]"):
            with self.subTest(trigger=trigger):
                self.assert_refused(
                    ".github/workflows/ci.yml", WORKFLOW.replace("on: pull_request", trigger), "use pull_request")
        self.assert_refused(
            ".github/workflows/ci.yml",
            WORKFLOW.replace("permissions:\n  contents: read\n", "permissions: write-all\n"), "ci.yml:2", "write-all")
        self.write(".github/workflows/ci.yml", WORKFLOW)
        self.assert_refused(
            ".github/workflows/other.yaml", WORKFLOW.replace("on: pull_request", "on: pull_request_target"),
            "other.yaml", "use pull_request")

    def test_refuses_a_second_suite_in_the_job_of_the_change(self):
        suite = "      - run: sh scripts/test.sh\n"
        again = "      - if: failure()\n        run: |\n          cd base\n          sh scripts/test.sh\n"
        self.assert_refused(".github/workflows/ci.yml", WORKFLOW + suite + again, "ci.yml:16", "job of its own")
        job = "  base:\n    needs: checks\n    if: failure()\n    steps:\n"
        self.write(".github/workflows/ci.yml", WORKFLOW + suite + job + suite)
        self.assertEqual(list(errors(self.root)), [])

    def test_refuses_unchecked_downloads(self):
        check = DOWNLOAD.splitlines(keepends=True)[2]
        for content in (
            DOWNLOAD.replace(check, ""),
            DOWNLOAD.replace(check, "") + check,
            "curl -fsSL https://example.com/install.sh | sh\n",
            "curl -fsSL https://example.com/a \\\n  | sudo bash\n",
            "wget https://example.com/a\n",
            # The same line already unpacks it, or the check is about another file.
            DOWNLOAD.replace("-o src.tar.gz\n", "-o src.tar.gz && tar -xzf src.tar.gz\n"),
            DOWNLOAD.replace('"$hash" src.tar.gz', '"$hash" other.tar.gz'),
            DOWNLOAD.replace(check, "cp src.tar.gz /opt\n" + check),
        ):
            with self.subTest(content=content):
                self.assert_refused("scripts/build.sh", content, "scripts/build.sh:", "SHA-256")
        self.write("scripts/build.sh", (
            'curl "$url" \\\n  -o "$dir/a.part"\nmv "$dir/a.part" "$dir/a"\n'
            "printf '%s  %s\\n' \"$hash\" \"$dir/a\" | shasum -a 256 -c -\ntar -xzf \"$dir/a\"\n"))
        self.assertEqual(list(errors(self.root)), [])

    def test_refuses_parallel_swift_tests(self):
        for command in ("swift test", "swift test --filter conversionKeepsText", "A=1 swift test \\\n  --skip-build"):
            with self.subTest(command=command):
                self.assert_refused("scripts/run.sh", command + "\n", "--no-parallel")

    def test_refuses_names_that_match_no_test(self):
        for command in (
            "swift test --no-parallel --filter conversionKeptText",
            "sh scripts/test.sh --skip 'gone|missing'",
            "settings=gone\nrun_swift_tests swift --skip \"$settings\"",
        ):
            with self.subTest(command=command):
                self.assert_refused("scripts/run.sh", command + "\n", "no test matches")
        self.write("scripts/run.sh", "")
        self.assert_refused("docs/guide.md", "Run `sh scripts/test.sh --filter gone`.\n", "guide.md:1")

    def test_accepts_patterns_placeholders_and_arguments(self):
        self.write("scripts/run.sh", (
            "# swift test runs in the script below\n"
            "name='conversionKeeps(?!Nothing)'\n"
            "run_swift_tests swift --skip \"$name\"\n"
            "swift test --no-parallel \"$@\"\n"))
        self.write("docs/guide.md", "`sh scripts/test.sh --filter <test name>`\n")
        self.assertEqual(list(errors(self.root)), [])

    def test_refuses_links_that_lead_nowhere(self):
        self.write("docs/other.md", "# Other\n\n## ตรวจ Voice (Mac)\n")
        self.write("docs/guide.md", (
            "[a](other.md) [b](other.md#ตรวจ-voice-mac) [c](../scripts/) [d](https://example.com) [e](/docs/other.md)\n"
            "```\n[e](gone.md)\n```\nRun `scripts/test.sh`.\n"))
        self.assertEqual(list(errors(self.root)), [])
        for link, part in (
            ("gone.md", "not in the repository"), ("../../outside.md", "not in the repository"),
            ("/guide.md", "not in the repository"),
            ("other.md#gone", "no heading"),
            ("https://github.com/earthknow1/typing-assistant/blob/main/a.md", "nobody else can open"),
        ):
            with self.subTest(link=link):
                self.assert_refused("docs/guide.md", f"\n[a]({link})\n", "docs/guide.md:2", part)

    def test_folder_links_follow_the_files_in_each_check(self):
        self.write("README.md", "[root](/) [guides](docs/guides/)\n")
        self.assert_refused("docs/guides/start.md", "[examples](../examples/)\n", "../examples/", "not in the repository")
        self.write("docs/examples/nested/sample.txt", "")
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("docs/diagnostics/a.json", '{"source": "docs/examples"}', "docs/examples", "does not exist")

    def test_refuses_the_name_of_a_file_that_nobody_has(self):
        self.write("docs/guide.md", (
            "`scripts/test.sh`, scripts/*.sh, docs/<name>.md, /opt/x/scripts/a.sh and $HOME/docs/a.md\n"
            "`pbpaste > .scratch/result.txt`\n"))
        self.write("scripts/test-a.py", "write('docs/made-by-the-test.md')\n")
        self.assertEqual(list(errors(self.root)), [])
        for name, text in (
            ("docs/guide.md", "Run `sh scripts/gone.sh`.\n"),
            ("Sources/A.swift", "// Measured in .scratch/2026-12/result.md\n"),
            ("scripts/run.py", "# See docs/gone.md.\n"),
        ):
            with self.subTest(name=name):
                self.assert_refused(name, text, f"{name}:1", "is not in the repository")
                self.write(name, "")

    def test_refuses_different_minimum_versions(self):
        self.write("Package.swift", "platforms: [.macOS(.v14)],\n")
        self.write("Resources/Info.plist", "<key>LSMinimumSystemVersion</key><string>14.0</string>\n")
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("Package.swift", "platforms: [.macOS(.v15)],\n", "Package.swift 15", "Info.plist 14")

    def test_refuses_a_translation_that_stayed_behind(self):
        self.write("PRIVACY.md", "# ก\n## ข\n")
        self.write("PRIVACY.en.md", "# A\n## B\n")
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("PRIVACY.en.md", "# A\n## B\n## C\n", "put the change into both")

    def test_refuses_a_plan_that_became_stale(self):
        self.write("Sources/A.swift", "")
        plan = '{"source": "Sources/A.swift", "test": "Tests/A.swift#conversionKeepsText"}'
        self.write("docs/diagnostics/a.json", plan)
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("docs/diagnostics/a.json", plan.replace("KeepsText", "KeptText"), "has no test")
        self.assert_refused("docs/diagnostics/a.json", plan.replace("Sources/A", "Sources/B"), "does not exist any more")

    def test_refuses_diagnostics_fields_that_differ(self):
        event = "struct DiagnosticEvent: Codable {\n  var time = Date()\n  var stage: Stage\n\n  enum Stage {\n  }\n}\n"
        self.write("Sources/TypingAssistant/Diagnostics.swift", event)
        self.write("scripts/check-diagnostics.py", 'METADATA = {\n    "time", "stage",\n}\n')
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused(
            "Sources/TypingAssistant/Diagnostics.swift", event.replace("  var stage", "  var text: String?\n  var stage"),
            "(text)", "change both")

    def test_refuses_an_unknown_follower(self):
        self.write("docs/adr/0002-new.md", "# New\n")
        self.write("docs/adr/0001-old.md", "---\nsuperseded-by: 0002\n---\n")
        self.assertEqual(list(errors(self.root)), [])
        self.assert_refused("docs/adr/0001-old.md", "---\nsuperseded-by: 0003\n---\n", "0003 does not exist")

    def test_refuses_private_files_secrets_and_folders(self):
        for name in (".env", "config/.env.local", "signing.p12", "scripts/voice.wav", "pim.log"):
            with self.subTest(name=name):
                self.assert_refused(name, "x\n", name, "stay on your Mac")
                (self.root / name).unlink()
        for line, part in (
            ("token = 'gh" + "p_" + "a" * 36 + "'", "secret"), ("-----BEGIN " + "PRIVATE KEY-----", "secret"),
            ("path = '/Us" + "ers/somchai/Desktop/'", "/Users/example/"),
        ):
            with self.subTest(line=line):
                self.assert_refused("scripts/a.py", line + "\n", "scripts/a.py:1", part)
        self.write("scripts/a.py", "path = '/Users/example/Desktop/'\n")
        self.write(".env.example", "KEY=\n")
        self.assertEqual(list(errors(self.root)), [])

    def test_checks_commit_subjects(self):
        for subject in (
            "fix: keep the reading position", "feat(voice)!: use a new key", "merge: take the fixes",
            "Merge pull request #3 from a/b", 'Revert "fix: keep it"', "docs: explain it\n\nภาษาไทยได้",
        ):
            self.assertEqual(list(message_errors(subject, "c")), [], subject)
        for subject in ("Fix the position", "fix:keep it", "fixes: keep it", "wip", "docs: แก้คำผิด", ""):
            self.assertEqual(len(list(message_errors(subject, "c"))), 1, subject)

    def commit(self, name, author="1+me@users.noreply.github.com", committer="1+me@users.noreply.github.com"):
        self.write(name, f"{author} {committer}\n")
        subprocess.run(["git", "add", name], cwd=self.root, check=True)
        subprocess.run(
            ["git", "-c", "core.hooksPath=/dev/null", "-c", "user.name=me", "-c", f"user.email={committer}",
             "commit", "-q", "-m", "fix: keep it", "--author", f"me <{author}>"], cwd=self.root, check=True,
        )
        return subprocess.run(
            ["git", "rev-parse", "HEAD"], cwd=self.root, check=True, capture_output=True, text=True,
        ).stdout.strip()

    def test_refuses_a_commit_without_a_change(self):
        first = self.commit("a.txt")
        second = self.commit("a.txt", "2+me@users.noreply.github.com")
        self.assertEqual(list(commit_errors(first, second, self.root)), [])
        subprocess.run(
            ["git", "-c", "core.hooksPath=/dev/null", "-c", "user.name=me", "-c", "user.email=me@example.com",
             "commit", "-q", "--allow-empty", "-m", "chore: next number for a trial build"],
            cwd=self.root, check=True,
        )
        found = list(commit_errors(second, "HEAD", self.root))
        self.assertEqual(len(found), 1, found)
        self.assertIn("PIM_TRIAL", found[0])

    def pushed(self, commit):
        return list(push_errors([f"refs/heads/a {commit} refs/heads/a {'0' * 40}\n"], self.root))

    def test_refuses_to_publish_a_private_address(self):
        self.assertEqual(self.pushed(self.commit("a.txt")), [])
        for author, committer in (("me@example.com", None), (None, "me@example.com"), ("me@host.local", None)):
            with self.subTest(author=author, committer=committer):
                known = {"author": author, "committer": committer}
                found = self.pushed(self.commit("a.txt", **{key: value for key, value in known.items() if value}))
                self.assertEqual(len(found), 1, found)
                self.assertIn("noreply", found[0])
                self.assertNotIn("example.com", found[0])
                self.write("a.txt", author or committer)
                subprocess.run(["git", "reset", "-q", "--hard", "HEAD^"], cwd=self.root, check=True)

    def test_publishes_only_the_data_that_was_cleared(self):
        engine, cleared = next(iter(checker["CLEARED"].items()))
        self.addCleanup(checker["CLEARED"].__setitem__, engine, cleared)
        old = self.commit(engine)
        self.assertIn("not the file that was cleared", self.pushed(old)[0])
        checker["CLEARED"][engine] = hashlib.sha256((self.root / engine).read_bytes()).hexdigest()
        self.assertEqual(self.pushed(old), [])
        checker["CLEARED"][engine] = cleared
        (self.root / engine).unlink()
        subprocess.run(["git", "add", "-A", "Sources"], cwd=self.root, check=True)
        # A later commit takes the file out, but the first one still carries it.
        self.assertIn("not the file that was cleared", self.pushed(self.commit("b.txt"))[0])
        # A commit that is public already is not asked about again, and neither is a deleted branch.
        subprocess.run(["git", "update-ref", "refs/remotes/origin/a", "HEAD"], cwd=self.root, check=True)
        self.assertEqual(self.pushed(self.commit("c.txt")), [])
        self.assertEqual(self.pushed("0" * 40), [])


if __name__ == "__main__":
    unittest.main()
