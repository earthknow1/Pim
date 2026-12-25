#!/usr/bin/env python3
"""Check that a built Pim carries its licence notices and no path from the Mac that built it.

usage: check-bundle.py [Pim.app]
Without an app, only check that the notices were reviewed for every pinned version, and that
the Swift sources use nothing that compiles the build folder into the app.
"""

import os
import re
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
NOTICES = "THIRD_PARTY_NOTICES.md"
# Files of the repository that the app has to carry unchanged.
COPIES = {"LICENSE": "LICENSE", "NOTICE": "NOTICE", NOTICES: f"Resources/{NOTICES}"}
CORE = "TypingAssistant_TypingAssistantCore.bundle"
DATA = "DATA-NOTICE.md"
PINNED = ("build-langslip.sh", "build-local-model.sh", "build-voice.sh")
PIN = re.compile(r"^(?:revision|version|sha256|hash)=(\S+)$", re.M)
CRATE = re.compile(r'^name = "(.+)"\nversion = "(.+)"\nsource = ', re.M)
# Some SwiftPM versions build the first one with the build folder's path; the second is a path.
BUILD_PATH = re.compile(r"\bBundle\.module\b|#filePath\b")
HOME = rb"/(?:Users|home)/[^/\x00-\x1f]+/"
MLX = Path("Contents/Frameworks/libmlx.dylib")
# Apple's build server left its own path in the pinned MLX wheel.
MLX_BUILD = b"/Users/runner/actions-runner/_work/mlx/mlx/"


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
        if pin not in notices:
            yield (
                f"{pin}: pinned but not in Resources/{NOTICES};"
                " read the licences of that version, then update the notices"
            )


def source_errors(root=ROOT):
    for file in sorted((root / "Sources").rglob("*.swift")):
        for number, line in enumerate(file.read_text(encoding="utf-8").splitlines(), 1):
            if match := BUILD_PATH.search(line):
                yield (
                    f"{file.relative_to(root)}:{number}: {match[0]} can put the build folder into"
                    " the app; see LayoutDetection.resourceBundle"
                )


def same_bytes(first, second):
    return second.is_file() and first.read_bytes() == second.read_bytes()


def notice_errors(app, root=ROOT):
    resources = app / "Contents/Resources"
    required = [*COPIES, "Rust-COPYRIGHT-library.html", "llama.cpp-LICENSE.txt"]
    if (app / MLX).exists():
        required.append("MLX-LICENSE.txt")
    for name in required:
        file = resources / name
        if not file.is_file() or not file.stat().st_size:
            yield f"Contents/Resources/{name}: missing"
        elif name in COPIES and not same_bytes(file, root / COPIES[name]):
            yield f"Contents/Resources/{name}: differs from {COPIES[name]}"
    # Where the resources lie inside this bundle depends on the SwiftPM build system.
    source = f"Sources/TypingAssistantCore/Resources/{DATA}"
    if not any(same_bytes(file, root / source) for file in (resources / CORE).rglob(DATA)):
        yield f"Contents/Resources/{CORE}: no current copy of {source}"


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
        found = [
            data[match.start() : match.start() + 200].split(b"\0")[0]
            for match in pattern.finditer(data)
            if not (name == MLX and data.startswith(MLX_BUILD, match.start()))
        ]
        if found:
            yield f"{name}: {len(found)} local paths, such as {found[0].decode(errors='replace')}"


def main(arguments):
    if len(arguments) > 1:
        sys.exit(__doc__)
    errors = [*pin_errors(), *source_errors()]
    if arguments:
        app = Path(arguments[0])
        if not (app / "Contents").is_dir():
            sys.exit(f"error: not an app bundle: {app}")
        errors += [*notice_errors(app), *path_errors(app)]
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
