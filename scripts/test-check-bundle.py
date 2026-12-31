#!/usr/bin/env python3

import hashlib
import os
import plistlib
import runpy
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

REPOSITORY = Path(__file__).resolve().parent.parent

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

    def test_keyboard_does_not_bundle_the_language_model_helper(self):
        resources = self.app / "Contents/Resources"
        for name in ("llama.cpp-LICENSE.txt", "llama.cpp-jsonhpp-LICENSE.txt"):
            (resources / name).unlink()
        self.assertEqual(len(self.errors()), 2)
        self.assertEqual(list(notice_errors(self.app, self.root, keyboard=True)), [])
        self.resource(f"{self.core}/thai-spelling.tsv", "stale")
        errors = list(notice_errors(self.app, self.root, keyboard=True))
        self.assertEqual(len(errors), 1)
        self.assertIn("thai-spelling.tsv: differs", errors[0])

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
            "thai-spelling.tsv", "english-spelling.tsv",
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

    def embed_keyboard(self):
        """Give the clean Pim.app a keyboard, and the checkout the scripts and sources behind it."""
        stamps = {"CFBundleShortVersionString": "1.4.0", "CFBundleVersion": "7", "TACommitHash": "abc1234"}
        for name in ("scripts/check-bundle.py", "Resources/PimKeyboard-Info.plist"):
            shutil.copy2(REPOSITORY / name, self.root / name)
        self.plist(self.root / "Resources/Info.plist", {"CFBundleShortVersionString": "1.4.0"})
        self.plist(self.app / "Contents/Info.plist", stamps)
        self.keyboard = self.app / "Contents/Helpers/Pim Keyboard.app"
        resources = self.keyboard / "Contents/Resources"
        shutil.copytree(self.app / "Contents/Resources", resources)
        for name in ("llama.cpp-LICENSE.txt", "llama.cpp-jsonhpp-LICENSE.txt", "MLX-LICENSE.txt"):
            (resources / name).unlink()
        self.write(resources, "AppIcon.icns", "icon")
        self.write(resources, "PimKeyboard.tiff", "icon")
        self.write(self.keyboard, "Contents/MacOS/PimKeyboard", "code")
        (self.keyboard / "Contents/MacOS/PimKeyboard").chmod(0o755)
        source = plistlib.loads((REPOSITORY / "Resources/PimKeyboard-Info.plist").read_bytes())
        self.info = source | stamps
        self.plist(self.keyboard / "Contents/Info.plist", self.info)

    def plist(self, path, content):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(plistlib.dumps(content))

    def check(self, *arguments):
        """The errors that the script prints, which stop a build."""
        result = subprocess.run(
            [sys.executable, self.root / "scripts/check-bundle.py", *arguments], capture_output=True, text=True)
        errors = result.stderr.splitlines()
        self.assertEqual(result.returncode, int(bool(errors)), result.stderr)
        return errors

    def assert_keyboard(self, *parts, host_only=False):
        """Pim.app and, unless only Pim can tell, the keyboard on its own are refused for one reason."""
        alone = self.check("--keyboard", self.keyboard)
        self.assertEqual(len(alone), 0 if host_only else 1, alone)
        embedded = self.check(self.app)
        self.assertEqual(len(embedded), 1, embedded)
        self.assertIn("Contents/Helpers/Pim Keyboard.app: ", embedded[0])
        for part in parts:
            for errors in (embedded, alone):
                self.assertTrue(all(part in error for error in errors), errors)

    def test_accepts_an_app_with_the_keyboard_of_the_same_build(self):
        self.embed_keyboard()
        self.assertEqual(self.check(self.app), [])
        self.assertEqual(self.check("--keyboard", self.keyboard), [])

    def test_rejects_an_app_without_its_keyboard(self):
        self.embed_keyboard()
        elsewhere = self.app.with_name("Pim Keyboard.app")
        self.keyboard.rename(elsewhere)
        for link in (False, True):
            with self.subTest(link=link):
                if link:
                    self.keyboard.symlink_to(elsewhere)
                errors = self.check(self.app)
                self.assertEqual(len(errors), 1, errors)
                self.assertIn("Pim Keyboard.app: missing or not a folder", errors[0])

    def test_rejects_a_keyboard_of_another_build(self):
        self.embed_keyboard()
        for key, value in (("CFBundleVersion", "6"), ("TACommitHash", "abc1234-dirty.1234567")):
            with self.subTest(key=key):
                self.plist(self.keyboard / "Contents/Info.plist", self.info | {key: value})
                self.assert_keyboard(key, value, host_only=True)
        self.plist(self.keyboard / "Contents/Info.plist", self.info | {"CFBundleShortVersionString": "1.3.9"})
        self.assert_keyboard("CFBundleShortVersionString is '1.3.9'")
        for key in ("CFBundleShortVersionString", "CFBundleVersion", "TACommitHash"):
            with self.subTest(missing=key):
                self.plist(
                    self.keyboard / "Contents/Info.plist", {k: v for k, v in self.info.items() if k != key})
                self.assert_keyboard(f"no {key}")

    def test_rejects_a_keyboard_that_macos_would_take_for_another_input_source(self):
        self.embed_keyboard()
        for key, value in (
            ("CFBundleIdentifier", "dev.earthknow.TypingAssistant"), ("TISInputSourceID", "other"),
            ("InputMethodConnectionName", "other"), ("InputMethodServerControllerClass", "Other"),
            ("TISIntendedLanguage", "en"), ("tsInputMethodCharacterRepertoireKey", ["Latn"]),
        ):
            with self.subTest(key=key):
                self.plist(self.keyboard / "Contents/Info.plist", self.info | {key: value})
                self.assert_keyboard(f"{key} is ")

    def test_rejects_an_incomplete_keyboard(self):
        self.embed_keyboard()
        for name in (
            "MacOS/PimKeyboard", "Resources/AppIcon.icns", "Resources/PimKeyboard.tiff", "Resources/LICENSE",
            "Resources/Rust-COPYRIGHT-library.html", f"Resources/{self.core}/LayoutEngine/engine.bin",
        ):
            with self.subTest(name=name):
                file = self.keyboard / "Contents" / name
                file.rename(self.app.with_name("aside"))
                self.assert_keyboard(f"Contents/{name}: missing")
                self.app.with_name("aside").rename(file)
        (self.keyboard / "Contents/MacOS/PimKeyboard").chmod(0o644)
        self.assert_keyboard("Contents/MacOS/PimKeyboard: missing or not executable")


# Stands in for Swift: it reports what it was asked to compile, but the binaries already exist.
FAKE_SWIFT = """#!/bin/sh
case "$*" in
  *--show-bin-path) echo "$PWD/bin" ;;
  build*) echo swift >> compiled ;;
  scripts/generate-icon.swift*) mkdir -p "$2" && cp iconset/* "$2/" ;;
  *) exit 97 ;;
esac
"""


def png(size):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    pixels = (b"\0" + b"\x20\x60\xa0\xff" * size) * size
    header = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b"")


class KeyboardAssemblyTests(unittest.TestCase):
    """Run the real build scripts in a small checkout, with ad hoc signatures and no compiler."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="pim-assembly-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        for name in (
            "LICENSE", "NOTICE", "Cargo.lock", "Resources", "Sources/TypingAssistantCore/Resources",
            *(f"scripts/{name}" for name in (
                "assemble-keyboard.sh", "build-app.sh", "build-keyboard.sh", "build-langslip.sh",
                "build-number.sh", "check-bundle.py", "source-identity.sh")),
        ):
            target = self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            (shutil.copytree if (REPOSITORY / name).is_dir() else shutil.copy2)(REPOSITORY / name, target)
        # The pins stay readable for the bundle check, but nothing is downloaded or compiled.
        self.pinned("build-local-model.sh", """
mkdir -p "$1/Contents/Helpers"
cp bin/PimOCR "$1/Contents/Helpers/TypingAssistantModel"
for name in LICENSE jsonhpp-LICENSE; do echo licence > "$1/Contents/Resources/llama.cpp-$name.txt"; done
""")
        self.pinned("build-voice.sh", "")
        self.write("scripts/build-rust.sh", "echo rust >> compiled\n")
        self.write("tools/swift", FAKE_SWIFT, 0o755)
        self.write("tools/rustc", '#!/bin/sh\necho "$PWD/sysroot"\n', 0o755)
        self.write("sysroot/share/doc/rust/COPYRIGHT-library.html", "rust")
        self.write("main.c", "int main(void) { return 0; }\n")
        self.write(".gitignore", "*\n")
        self.environment = os.environ | {
            "PATH": f"{self.root}/tools:{os.environ['PATH']}", "ALLOW_ADHOC_SIGNING": "1", "CODE_SIGN_IDENTITY": "-",
        }
        (self.root / "bin").mkdir()
        (self.root / ".build").mkdir()
        self.run_tool("xcrun", "--sdk", "macosx", "clang", "-mmacosx-version-min=14.0", "main.c", "-o", "bin/PimKeyboard")
        for name in ("PimOCR", "TypingAssistant"):
            shutil.copy2(self.root / "bin/PimKeyboard", self.root / "bin" / name)
        shutil.copytree(
            self.root / "Sources/TypingAssistantCore/Resources", self.root / "bin" / CORE)
        (self.root / "iconset").mkdir()
        for size in (16, 32, 128, 256, 512):
            for scale, suffix in ((1, ""), (2, "@2x")):
                (self.root / f"iconset/icon_{size}x{size}{suffix}.png").write_bytes(png(size * scale))
        self.run_tool("git", "init", "--quiet")
        self.run_tool("git", "add", "--force", "scripts", "Resources", "Sources", "Cargo.lock")
        self.run_tool(
            "git", "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
            "-c", "core.hooksPath=/dev/null", "commit", "--quiet", "--message", "test: fixture")
        self.standalone = self.root / "dist/Pim Keyboard.app"
        self.embedded = self.root / "dist/Pim.app/Contents/Helpers/Pim Keyboard.app"

    def write(self, name, content, mode=0o644):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        path.chmod(mode)

    def pinned(self, name, content):
        pins = "".join(
            f"{line}\n" for line in (REPOSITORY / "scripts" / name).read_text().splitlines()
            if checker["PIN"].fullmatch(line))
        self.write(f"scripts/{name}", pins + content)

    def run_tool(self, *command, succeeds=True):
        result = subprocess.run(command, cwd=self.root, env=self.environment, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, succeeds, result.stdout[-2000:] + result.stderr[-4000:])
        return result.stdout.strip()

    def contents(self, app):
        # Digests, because unittest needs minutes to print how two apps of 20 MB differ.
        return {
            str(file.relative_to(app)): hashlib.sha256(file.read_bytes()).hexdigest()
            for file in app.rglob("*") if file.is_file()
        }

    def test_both_builds_give_the_same_keyboard_and_compile_once(self):
        self.write("dist/Pim Keyboard.app/Contents/old", "an earlier standalone build")
        self.write(f"{self.embedded.relative_to(self.root)}/Contents/Resources/old", "an earlier embedded build")
        self.run_tool("sh", "scripts/build-app.sh")
        self.assertEqual(sorted((self.root / "compiled").read_text().split()), ["rust", "swift"])
        self.assertEqual(list(self.contents(self.standalone)), ["Contents/old"])
        embedded = self.contents(self.embedded)
        self.assertNotIn("Contents/Resources/old", embedded)
        self.run_tool("codesign", "--verify", "--strict", "--deep", str(self.embedded))
        info = plistlib.loads((self.embedded / "Contents/Info.plist").read_bytes())
        source = plistlib.loads((REPOSITORY / "Resources/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleIdentifier"], "dev.earthknow.inputmethod.PimKeyboard")
        self.assertEqual(info["CFBundleShortVersionString"], source["CFBundleShortVersionString"])
        self.assertEqual(info["CFBundleVersion"], "1")
        self.assertEqual(info["TACommitHash"], self.run_tool("git", "rev-parse", "--short", "HEAD"))

        shutil.rmtree(self.standalone)
        self.run_tool("sh", "scripts/build-keyboard.sh")
        # An ad hoc signature has no time in it, so even the signed files are the same.
        self.assertEqual(self.contents(self.standalone), embedded)
        self.run_tool("sh", "scripts/build-app.sh")
        self.assertEqual(self.contents(self.embedded), embedded)
        self.assertEqual(list((self.root / ".build").glob("keyboard.*")), [])

    def test_a_trial_has_a_number_of_its_own(self):
        self.environment["PIM_TRIAL"] = "2"
        self.run_tool("sh", "scripts/build-keyboard.sh")
        info = plistlib.loads((self.standalone / "Contents/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleVersion"], "1.2")
        self.environment["PIM_TRIAL"] = "second"
        self.run_tool("sh", "scripts/build-keyboard.sh", succeeds=False)

    def test_a_missing_binary_never_falls_back_to_an_earlier_keyboard(self):
        self.run_tool("sh", "scripts/build-keyboard.sh")
        (self.root / "bin/PimKeyboard").unlink()
        self.run_tool("sh", "scripts/build-app.sh", succeeds=False)
        self.assertFalse(self.embedded.exists())

    def test_assembly_refuses_an_existing_app(self):
        self.run_tool("sh", "scripts/build-keyboard.sh")
        before = self.contents(self.standalone)
        self.run_tool(
            "sh", "scripts/assemble-keyboard.sh", str(self.standalone), "bin", "iconset", "-", "2", "other",
            succeeds=False)
        self.assertEqual(self.contents(self.standalone), before)


if __name__ == "__main__":
    unittest.main()
