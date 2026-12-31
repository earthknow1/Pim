#!/usr/bin/env python3
"""Check that a built Pim carries its licence notices, no path from the Mac that built it, and
a Pim Keyboard of the same build.

usage: check-bundle.py [Pim.app | --keyboard "Pim Keyboard.app"]
Without an app, only check that the notices were reviewed for every pinned version, that every
licence file they promise is one that this script looks for in the app, and that no source file
asks for the build folder. This part also runs with the other rules and before each package.
"""

import os
import plistlib
import re
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError


ROOT = Path(__file__).resolve().parent.parent
NOTICES = "THIRD_PARTY_NOTICES.md"
# Files of the repository that the app has to carry unchanged.
COPIES = {"LICENSE": "LICENSE", "NOTICE": "NOTICE", NOTICES: f"Resources/{NOTICES}"}
CORE = "TypingAssistant_TypingAssistantCore.bundle"
CORE_SOURCE = "Sources/TypingAssistantCore/Resources"
# The data that the app reads from that bundle, and the notices that have to lie beside it.
CORE_FILES = (
    "en_words.txt", "layout-english.lm", "layout-thai.lm", "Langslip/langslip.js",
    "DATA-NOTICE.md", "RightType-LICENSE.txt", "Langslip/LICENSE.txt", "Langslip/NOTICE.md",
    "LayoutEngine/engine.bin", "LayoutEngine/NOTICE.txt", "thai-spelling.tsv", "english-spelling.tsv",
)
# Copied by the build scripts. MLX is only in the build for Apple silicon.
LICENCES = ("Rust-COPYRIGHT-library.html", "llama.cpp-LICENSE.txt", "llama.cpp-jsonhpp-LICENSE.txt")
MLX_LICENCE = "MLX-LICENSE.txt"
PINNED = ("build-langslip.sh", "build-local-model.sh", "build-voice.sh")
PIN = re.compile(r"^(?:revision|version|sha256|hash)=(\S+)$", re.M)
CRATE = re.compile(r'^name = "(.+)"\nversion = "(.+)"\nsource = ', re.M)
BUILD_PATH = re.compile(r"\bBundle\.module\b|#filePath\b")
HOME = rb"/(?:Users|home)/[^/\x00-\x1f]+/"
KEYBOARD = Path("Contents/Helpers/Pim Keyboard.app")
# The build scripts write these, so the source of the keyboard's Info.plist does not have them.
STAMPS = ("CFBundleShortVersionString", "CFBundleVersion", "TACommitHash")
MLX = Path("Contents/Frameworks/libmlx.dylib")
# Apple's build server left its own path in the pinned MLX wheel.
MLX_BUILD = b"/Users/runner/actions-runner/_work/mlx/mlx/"


def mentions_pin(notices, pin):
    # Underscores can wrap a Markdown token but also belong to crate names.
    # A period can end a sentence or introduce another version component.
    pattern = (
        r"""(?:^|[\s`*|(\[{"'“‘,;])(_{0,2})"""
        + re.escape(pin)
        + r"""\1(?=\.?(?:$|[\s`*|)\]}"'”’,;:!?]))"""
    )
    return re.search(pattern, notices) is not None


def pin_errors(root=ROOT):
    try:
        notices = (root / "Resources" / NOTICES).read_text(encoding="utf-8")
    except FileNotFoundError:
        yield f"Resources/{NOTICES}: missing"
        return
    pins = [f"{name} {version}" for name, version in CRATE.findall((root / "Cargo.lock").read_text())]
    for script in PINNED:
        found = PIN.findall((root / "scripts" / script).read_text(encoding="utf-8"))
        if not found:
            yield f"scripts/{script}: no pinned version found; update scripts/check-bundle.py"
        pins += found
    for pin in pins:
        if not mentions_pin(notices, pin):
            yield (
                f"{pin}: pinned but not in Resources/{NOTICES};"
                " read the licences of that version, then update the notices"
            )


def promise_errors(root=ROOT):
    notices = root / "Resources" / NOTICES
    if not notices.is_file():
        return
    table = notices.read_text(encoding="utf-8").partition("\n## Files beside this one\n")[2].partition("\n## ")[0]
    known = {*COPIES, *CORE_FILES, *LICENCES, MLX_LICENCE, CORE}
    rows = [line.strip().strip("|").split("|")[0].strip() for line in table.splitlines() if "|" in line]
    # The first two are the heading and the line under it.
    for row in rows[2:]:
        if not re.fullmatch(r"`[^`]+`(?:(?:,| and|, inside) `[^`]+`)*", row):
            yield (
                f"Resources/{NOTICES}: cannot read {row!r} in the first column of 'Files beside this one';"
                " write only `name` or `name` and `name`"
            )
            continue
        for name in re.findall(r"`([^`]+)`", row):
            if name not in known:
                yield f"Resources/{NOTICES}: promises {name}, but nothing checks it; add it to scripts/check-bundle.py"
    if not rows[2:]:
        yield f"Resources/{NOTICES}: no table under 'Files beside this one'; list the licence files there"


def source_errors(root=ROOT):
    for file in sorted((root / "Sources").rglob("*.swift")):
        for number, line in enumerate(file.read_text(encoding="utf-8").splitlines(), 1):
            if match := BUILD_PATH.search(line):
                yield (
                    f"{file.relative_to(root)}:{number}: {match[0]} can put the build folder into"
                    " the app; see LayoutDetection.resourceBundle"
                )


def core_folder(app):
    """The folder where macOS looks for the bundle's files. It depends on the SwiftPM build system."""
    bundle = app / "Contents/Resources" / CORE
    return bundle / "Contents/Resources" if (bundle / "Contents").is_dir() else bundle


def notice_errors(app, root=ROOT, *, keyboard=False):
    resources = app / "Contents/Resources"
    required = {resources / name: source for name, source in COPIES.items()}
    required |= {core_folder(app) / name: f"{CORE_SOURCE}/{name}" for name in CORE_FILES}
    for name in LICENCES:
        if not keyboard or not name.startswith("llama.cpp"):
            required[resources / name] = None
    if (app / MLX).exists():
        required[resources / MLX_LICENCE] = None
    for file, source in required.items():
        name = file.relative_to(app)
        if not file.is_file() or not file.stat().st_size:
            yield f"{name}: missing or empty"
        elif source and file.read_bytes() != (root / source).read_bytes():
            yield f"{name}: differs from {source}"


def read_info(file):
    try:
        info = plistlib.loads(file.read_bytes())
    except (OSError, ValueError, ExpatError):
        return {}
    return info if isinstance(info, dict) else {}


def keyboard_errors(app, root=ROOT, *, host=None):
    """Check a Pim Keyboard.app. Inside a host app it has to come from the build of that app."""
    yield from notice_errors(app, root, keyboard=True)
    expected = read_info(root / "Resources/PimKeyboard-Info.plist")
    if not expected:
        yield "Resources/PimKeyboard-Info.plist: missing or unreadable"
        return
    executable = app / "Contents/MacOS" / expected["CFBundleExecutable"]
    if not executable.is_file() or not os.access(executable, os.X_OK):
        yield f"{executable.relative_to(app)}: missing or not executable"
    for icon in (f"{expected['CFBundleIconFile']}.icns", expected["tsInputMethodIconFileKey"]):
        file = app / "Contents/Resources" / icon
        if not file.is_file() or not file.stat().st_size:
            yield f"{file.relative_to(app)}: missing or empty"
    info = read_info(app / "Contents/Info.plist")
    for key, value in expected.items():
        if info.get(key) != value:
            yield f"Contents/Info.plist: {key} is {info.get(key)!r}, expected {value!r}"
    pim = read_info(host / "Contents/Info.plist" if host else root / "Resources/Info.plist")
    for key in STAMPS:
        if not info.get(key):
            yield f"Contents/Info.plist: no {key}"
        # The source of Pim's Info.plist knows only the version. A built Pim has all three.
        elif (host or key == "CFBundleShortVersionString") and info[key] != pim.get(key):
            yield f"Contents/Info.plist: {key} is {info[key]!r}, but Pim has {pim.get(key)!r}"


def embedded_keyboard_errors(app, root=ROOT):
    keyboard = app / KEYBOARD
    if keyboard.is_symlink() or not keyboard.is_dir():
        yield f"{KEYBOARD}: missing or not a folder"
        return
    for error in keyboard_errors(keyboard, root, host=app):
        yield f"{KEYBOARD}: {error}"


def path_errors(app, root=ROOT):
    local = {os.fsencode(path) + b"/" for path in (Path.home(), root) if path != Path("/")}
    pattern = re.compile(b"|".join([HOME, *map(re.escape, sorted(local))]))
    for file in sorted(app.rglob("*")):
        if file.is_symlink():
            data = os.fsencode(os.readlink(file)) + b"/"
        elif file.is_file():
            data = file.read_bytes()
        else:
            continue
        name = file.relative_to(app)
        count = 0
        first_offset = None
        for match in pattern.finditer(data):
            offset = match.start()
            if name == MLX and data.startswith(MLX_BUILD, offset):
                continue
            if first_offset is None:
                first_offset = offset
            count += 1
        if count:
            yield f"{name}: {count} local paths, first at byte offset {first_offset}"


def main(arguments):
    keyboard = len(arguments) == 2 and arguments[0] == "--keyboard"
    if keyboard:
        arguments = arguments[1:]
    if len(arguments) > 1:
        sys.exit(__doc__)
    errors = [*pin_errors(), *promise_errors(), *source_errors()]
    if arguments:
        app = Path(arguments[0])
        if not (app / "Contents").is_dir():
            sys.exit(f"error: not an app bundle: {app}")
        if keyboard:
            errors += keyboard_errors(app)
        else:
            errors += [*notice_errors(app), *embedded_keyboard_errors(app)]
        errors += path_errors(app)
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
