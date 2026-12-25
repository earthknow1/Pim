#!/usr/bin/env python3

import runpy
import tempfile
import unittest
from pathlib import Path


checker = runpy.run_path(Path(__file__).with_name("check-bundle.py"))
pin_errors = checker["pin_errors"]
notice_errors = checker["notice_errors"]
path_errors = checker["path_errors"]
source_errors = checker["source_errors"]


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
        notices = "aaa111 aaa222 bbb111 bbb222 1.2.3 ccc222\n"
        self.write(self.root, "Resources/THIRD_PARTY_NOTICES.md", notices)
        self.resource("THIRD_PARTY_NOTICES.md", notices)
        for name in ("LICENSE", "NOTICE"):
            self.write(self.root, name, name)
            self.resource(name, name)
        self.write(self.root, "Sources/TypingAssistantCore/Resources/DATA-NOTICE.md", "data")
        self.data = "TypingAssistant_TypingAssistantCore.bundle/Contents/Resources/DATA-NOTICE.md"
        self.resource(self.data, "data")
        self.resource("Rust-COPYRIGHT-library.html", "rust")
        self.resource("llama.cpp-LICENSE.txt", "llama")
        self.resource("MLX-LICENSE.txt", "mlx")
        self.write(self.app, "Contents/Frameworks/libmlx.dylib", "\0/Users/runner/actions-runner/_work/mlx/mlx/build/x\0")
        self.write(self.app, "Contents/MacOS/TypingAssistant", "\0/usr/lib/x\0/rustc/abc/library/core/src/str.rs\0")

    def write(self, base, name, content):
        path = base / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    def resource(self, name, content):
        self.write(self.app, f"Contents/Resources/{name}", content)

    def errors(self):
        return [
            *pin_errors(self.root),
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
                self.write(self.app, "Contents/Helpers/TypingAssistantModel", f"\0{path}\0ok\0{path}\0")
                self.assert_only("Contents/Helpers/TypingAssistantModel: 2 local paths", path)

    def test_rejects_the_checkout_outside_a_home_folder(self):
        self.write(self.app, "Contents/Helpers/PimOCR", f"\0{self.root}/a.swift\0")
        self.assert_only("Contents/Helpers/PimOCR: 1 local paths")

    def test_rejects_a_link_into_a_home_folder(self):
        (self.app / "Contents/Frameworks/mlx.metallib").symlink_to("/Users/example/mlx.metallib")
        self.assert_only("Contents/Frameworks/mlx.metallib")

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

    def test_rejects_a_missing_or_stale_data_notice(self):
        self.resource(self.data, "old")
        self.assert_only("no current copy", "DATA-NOTICE.md")
        (self.app / "Contents/Resources" / self.data).unlink()
        self.assert_only("no current copy", "DATA-NOTICE.md")

    def test_accepts_the_flat_bundle_of_the_native_build_system(self):
        (self.app / "Contents/Resources" / self.data).unlink()
        self.resource("TypingAssistant_TypingAssistantCore.bundle/DATA-NOTICE.md", "data")
        self.assertEqual(self.errors(), [])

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

    def test_rejects_an_unlisted_crate(self):
        self.write(
            self.root, "Cargo.lock",
            '[[package]]\nname = "serde"\nversion = "1.0.0"\nsource = "registry"\n')
        self.assert_only("serde 1.0.0")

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
