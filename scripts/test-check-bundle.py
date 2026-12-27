#!/usr/bin/env python3

import runpy
import tempfile
import unittest
from pathlib import Path


checker = runpy.run_path(Path(__file__).with_name("check-bundle.py"))
pin_errors = checker["pin_errors"]
notice_errors = checker["notice_errors"]
path_errors = checker["path_errors"]
promise_errors = checker["promise_errors"]
source_errors = checker["source_errors"]
CORE = checker["CORE"]
PINS = "aaa111 aaa222 bbb111 bbb222 1.2.3 ccc222\n"
PROMISES = """
## Files beside this one

| File | Covers |
| --- | --- |
| `LICENSE` and `NOTICE` | Pim |
| `llama.cpp-LICENSE.txt` | llama.cpp |
"""


class BundleTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="pim-check-bundle-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name) / "checkout"
        self.app = Path(directory.name) / "Pim.app"
        self.write(self.root, "Cargo.lock", '[[package]]\nname = "pim"\nversion = "0.1.0"\n')
        self.write(self.root, "scripts/build-langslip.sh", "revision=aaa111\nsha256=aaa222\n")
        self.write(self.root, "scripts/build-local-model.sh", "revision=bbb111\nsha256=bbb222\n")
        self.write(self.root, "scripts/build-voice.sh", "version=1.2.3\nhash=ccc222\n")
        self.notices(PINS + PROMISES)
        for name in ("LICENSE", "NOTICE"):
            self.write(self.root, name, name)
            self.resource(name, name)
        self.core = f"{CORE}/Contents/Resources"
        for name in checker["CORE_FILES"]:
            self.write(self.root, f"Sources/TypingAssistantCore/Resources/{name}", name)
            self.resource(f"{self.core}/{name}", name)
        self.resource("Rust-COPYRIGHT-library.html", "rust")
        self.resource("llama.cpp-LICENSE.txt", "llama")
        self.resource("llama.cpp-jsonhpp-LICENSE.txt", "json")
        self.resource("MLX-LICENSE.txt", "mlx")
        self.write(self.app, "Contents/Frameworks/libmlx.dylib", "\0/Users/runner/actions-runner/_work/mlx/mlx/build/x\0")
        self.write(self.app, "Contents/MacOS/TypingAssistant", "\0/usr/lib/x\0/rustc/abc/library/core/src/str.rs\0")

    def write(self, base, name, content):
        path = base / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    def resource(self, name, content):
        self.write(self.app, f"Contents/Resources/{name}", content)

    def notices(self, text):
        self.write(self.root, "Resources/THIRD_PARTY_NOTICES.md", text)
        self.resource("THIRD_PARTY_NOTICES.md", text)

    def errors(self):
        return [
            *pin_errors(self.root),
            *promise_errors(self.root),
            *source_errors(self.root),
            *notice_errors(self.app, self.root),
            *path_errors(self.app, self.root),
        ]

    def assert_only(self, *parts):
        errors = self.errors()
        self.assertEqual(len(errors), 1, errors)
        for part in parts:
            self.assertIn(part, errors[0])

    def test_accepts_a_clean_bundle(self):
        self.assertEqual(self.errors(), [])

    def test_rejects_a_home_path(self):
        for path in ("/Users/example/Pim/source/a.cpp", "/home/example/Pim/a.cpp"):
            with self.subTest(path=path):
                name = "Contents/MacOS/TypingAssistant"
                (self.app / name).write_bytes(f"é{path}\nprivate text\0{path}\0".encode())
                self.assertEqual(self.errors(), [f"{name}: 2 local paths, first at byte offset 2"])

    def test_rejects_the_checkout_outside_a_home_folder(self):
        self.write(self.app, "Contents/Helpers/PimOCR", f"\0{self.root}/a.swift\0")
        self.assertEqual(self.errors(), ["Contents/Helpers/PimOCR: 1 local paths, first at byte offset 1"])

    def test_rejects_a_link_into_a_home_folder(self):
        (self.app / "Contents/Frameworks/mlx.metallib").symlink_to("/Users/example/target.metallib")
        self.assertEqual(self.errors(), ["Contents/Frameworks/mlx.metallib: 1 local paths, first at byte offset 0"])

    def test_allows_the_mlx_build_path_only_in_mlx(self):
        self.write(self.app, "Contents/Helpers/PimLomasub", "/Users/runner/actions-runner/_work/mlx/mlx/x")
        self.assert_only("Contents/Helpers/PimLomasub")

    def test_rejects_other_runner_paths_in_mlx(self):
        self.write(self.app, "Contents/Frameworks/libmlx.dylib", "/Users/runner/work/Pim/Pim/x")
        self.assert_only("Contents/Frameworks/libmlx.dylib")

    def test_rejects_missing_or_stale_notices(self):
        notices = self.app / "Contents/Resources/THIRD_PARTY_NOTICES.md"
        notices.write_text("old")
        self.assert_only("THIRD_PARTY_NOTICES.md: differs")
        notices.unlink()
        self.assert_only("THIRD_PARTY_NOTICES.md: missing")

    def test_rejects_a_missing_or_stale_licence_of_pim(self):
        for name in ("LICENSE", "NOTICE"):
            with self.subTest(name=name):
                self.resource(name, "old")
                self.assert_only(f"Contents/Resources/{name}: differs from {name}")
                (self.app / "Contents/Resources" / name).unlink()
                self.assert_only(f"Contents/Resources/{name}: missing")
                self.resource(name, name)

    def flatten(self):
        """Turn the bundle into the flat one of SwiftPM's native build system."""
        bundle = self.app / "Contents/Resources" / CORE
        (bundle / "Contents/Resources").rename(self.app / "flat")
        (bundle / "Contents").rmdir()
        bundle.rmdir()
        (self.app / "flat").rename(bundle)
        self.core = CORE

    def check_core_files(self, *elsewhere):
        self.assertEqual(self.errors(), [])
        for name in (
            "DATA-NOTICE.md", "RightType-LICENSE.txt", "Langslip/LICENSE.txt", "Langslip/NOTICE.md",
            "en_words.txt", "layout-thai.lm", "layout-english.lm", "Langslip/langslip.js",
        ):
            # A good copy in another folder must not hide what is wrong with the one in use.
            for folder in elsewhere:
                self.resource(f"{folder}/{name}", name)
            with self.subTest(name=name):
                file = f"{self.core}/{name}"
                self.resource(file, "old")
                self.assert_only(f"Contents/Resources/{file}: differs from Sources/")
                self.resource(file, "")
                self.assert_only(f"Contents/Resources/{file}: missing or empty")
                self.write(self.root, f"Sources/TypingAssistantCore/Resources/{name}", "")
                self.assert_only(f"Contents/Resources/{file}: missing or empty")
                self.write(self.root, f"Sources/TypingAssistantCore/Resources/{name}", name)
                (self.app / "Contents/Resources" / file).unlink()
                self.assert_only(f"Contents/Resources/{file}: missing or empty")
                self.resource(file, name)

    def test_rejects_missing_empty_or_stale_files_in_the_core_bundle(self):
        self.check_core_files("Other", CORE, f"{CORE}/Resources")

    def test_rejects_missing_empty_or_stale_files_in_a_flat_core_bundle(self):
        self.flatten()
        self.check_core_files("Other", f"{CORE}/Resources")

    def test_rejects_a_checkout_without_notices(self):
        (self.root / "Resources/THIRD_PARTY_NOTICES.md").unlink()
        self.assertEqual(
            list(pin_errors(self.root)), ["Resources/THIRD_PARTY_NOTICES.md: missing"])

    def test_rejects_an_empty_licence(self):
        self.resource("MLX-LICENSE.txt", "")
        self.assert_only("MLX-LICENSE.txt: missing")

    def test_rejects_a_version_the_notices_do_not_name(self):
        self.write(self.root, "scripts/build-voice.sh", "version=1.2.4\nhash=ccc222\n")
        self.assert_only("1.2.4", "read the licences")

    def test_rejects_a_pin_inside_a_longer_token(self):
        for wrong in (
            "1.2.30", "11.2.3", "1.2.3-rc.2", "1.2.3+synthetic", "0.1.2.3", "1.2.3.4",
            ">=1.2.3", "^1.2.3", "~1.2.3", "1.2.3..1.3.0", "file/1.2.3", "1.2.3/other",
        ):
            with self.subTest(wrong=wrong):
                self.notices(PINS.replace("1.2.3", wrong) + PROMISES)
                self.assert_only("1.2.3: pinned but not in")
        for wrong in ("aaa111f", "foo_aaa111", "aaa111_foo", "_aaa111", "aaa111_"):
            with self.subTest(wrong=wrong):
                self.notices(PINS.replace("aaa111", wrong) + PROMISES)
                self.assert_only("aaa111: pinned but not in")

    def test_rejects_a_crate_pair_inside_a_longer_token(self):
        self.write(
            self.root, "Cargo.lock",
            '[[package]]\nname = "widget"\nversion = "2.4.1"\nsource = "registry"\n')
        for wrong in (
            "other-widget 2.4.1", "_widget 2.4.1", "widget 2.4.11", "widget 2.4.1-rc.2",
            "foo::widget 2.4.1", "foo/widget 2.4.1",
        ):
            with self.subTest(wrong=wrong):
                self.notices(PINS + PROMISES + wrong + "\n")
                self.assert_only("widget 2.4.1: pinned but not in")

    def test_accepts_pins_between_markdown_and_sentence_punctuation(self):
        self.notices(
            "## Checked versions\n\n"
            "`aaa111`, **aaa222**; *bbb111*! _bbb222_.\n"
            "(`1.2.3`). __ccc222__.\n"
            + PROMISES
        )
        self.assertEqual(self.errors(), [])

    def test_rejects_an_unlisted_crate(self):
        self.write(
            self.root, "Cargo.lock",
            '[[package]]\nname = "serde"\nversion = "1.0.0"\nsource = "registry"\n')
        self.assert_only("serde 1.0.0")

    def test_rejects_a_missing_licence_of_another_project(self):
        for name in (*checker["LICENCES"], checker["MLX_LICENCE"]):
            with self.subTest(name=name):
                (self.app / "Contents/Resources" / name).unlink()
                self.assert_only(f"Contents/Resources/{name}: missing or empty")
                self.resource(name, name)

    def test_rejects_a_promised_licence_that_nothing_checks(self):
        self.notices(PINS + PROMISES + "| `new-LICENSE.txt` | a new library |\n")
        self.assert_only("promises new-LICENSE.txt", "scripts/check-bundle.py")
        for row, reason in (
            ("|  `new-LICENSE.txt`  | two spaces |", "nothing checks it"),
            ("`new-LICENSE.txt` | no first line", "nothing checks it"),
            ("| new-LICENSE.txt | no code marks |", "cannot read"),
            ("| [`new-LICENSE.txt`](new-LICENSE.txt) | a link |", "cannot read"),
        ):
            with self.subTest(row=row):
                self.notices(PINS + PROMISES + row + "\n")
                self.assert_only("new-LICENSE.txt", reason)
        self.notices(PINS)
        self.assert_only("no table under 'Files beside this one'")

    def test_rejects_sources_that_compile_in_the_build_folder(self):
        for code in ("let bundle = found ?? Bundle.module", "let root = #filePath"):
            with self.subTest(code=code):
                self.write(self.root, "Sources/Core/A.swift", f"import Foundation\n{code}\n")
                self.assert_only("Sources/Core/A.swift:2", "build folder")

    def test_rejects_a_script_without_pins(self):
        self.write(self.root, "scripts/build-voice.sh", "echo\n")
        self.assert_only("scripts/build-voice.sh: no pinned version")


if __name__ == "__main__":
    unittest.main()
