"""Exercise the real Cargo script and SwiftPM manifest without changing app sources."""

import os
from pathlib import Path
import json
import runpy
import shutil
import subprocess
import tempfile

repository = Path(__file__).resolve().parent.parent
path_errors = runpy.run_path(repository / "scripts/check-bundle.py")["path_errors"]

with tempfile.TemporaryDirectory(prefix="typing-assistant-rust-build-") as directory:
    root = Path(directory)

    def write(name, content):
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    def run(*arguments):
        result = subprocess.run(arguments, cwd=root, capture_output=True, text=True)
        assert result.returncode == 0, result.stdout[-4000:] + result.stderr[-4000:]
        return result.stdout.strip()

    for name in [
        "Package.swift",
        "scripts/build-rust.sh",
        ".cargo/config.toml",
        "Sources/CTypingAssistantRust/bridge.c",
        "Sources/CTypingAssistantRust/include/TypingAssistantRust.h",
        "Sources/TypingAssistantCore/ResourceBundle.swift",
        "Sources/TypingAssistantCore/Resources/Langslip/langslip.js",
        "Sources/TypingAssistantCore/Resources/Langslip/LICENSE.txt",
        "Sources/TypingAssistantCore/Resources/Langslip/NOTICE.md",
        "Tests/TypingAssistantCoreTests/Fixtures/layout-detection.tsv",
        "Tests/TypingAssistantCoreTests/Fixtures/layout-engine.tsv",
    ]:
        destination = root / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(repository / name, destination)
    write("Cargo.toml", '[package]\nname="typing-assistant-core"\nversion="0.1.0"\nedition="2021"\n[lib]\npath="rust/src/lib.rs"\ncrate-type=["staticlib"]\n[dependencies]\nprobe="1"\n')
    # Panics in a vendored crate name its source file, which must not name the build folder.
    write("rust/vendor/probe/Cargo.toml", '[package]\nname="probe"\nversion="1.0.0"\nedition="2021"\n')
    write("rust/vendor/probe/.cargo-checksum.json", '{"files":{}}')
    write("rust/vendor/probe/src/lib.rs", "pub fn same(value: u32) -> u32 {\n    assert!(std::process::id() != 0);\n    value\n}\n")
    write("Tests/TypingAssistantCoreTests/Placeholder.swift", "// Build-only fixture.\n")
    write("Sources/TypingAssistantCore/Probe.swift", '''
import CTypingAssistantRust
import Foundation
enum LayoutDetection {}
public func probe() -> UInt32 {
  let url = LayoutDetection.resourceBundle.url(forResource: "layout-english", withExtension: "lm")!
  precondition(try! Data(contentsOf: url) == Data([84, 65, 76, 77, 0, 255]))
  for (file, ext) in [("langslip", "js"), ("LICENSE", "txt"), ("NOTICE", "md")] {
    precondition(LayoutDetection.resourceBundle.url(forResource: file, withExtension: ext, subdirectory: "Langslip") != nil)
  }
  return ta_engine_available(nil)
}
''')
    write("Sources/PimVision/Placeholder.swift", "// Build-only fixture.\n")
    write("Sources/PimOCR/main.swift", "// Build-only fixture.\n")
    write("Sources/PimInputKit/include/PimInputKit.h", "// Build-only fixture.\n")
    write("Sources/PimInputKit/Placeholder.m", "// Build-only fixture.\n")
    write("Sources/PimKeyboard/main.swift", "// Build-only fixture.\n")
    write("Sources/TypingAssistant/main.swift", "import TypingAssistantCore\nprint(probe())\n")
    for name in [
        "layout-english.lm", "layout-thai.lm", "en_words.txt", "RightType-LICENSE.txt", "DATA-NOTICE.md",
        "thai-spelling.tsv", "english-spelling.tsv",
    ]:
        path = root / "Sources/TypingAssistantCore/Resources" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(bytes([84, 65, 76, 77, 0, 255]))
    write("Sources/TypingAssistantCore/Resources/LayoutEngine/engine.bin", "Build-only fixture.\n")

    def rust(value):
        write("rust/src/lib.rs", f'''#[no_mangle]
pub extern "C" fn ta_engine_available(_: *const ()) -> u32 {{
    probe::same({value}) + if cfg!(debug_assertions) {{ 0 }} else {{ 10 }}
}}
''')

    def build(profile, expected):
        run("sh", "scripts/build-rust.sh", profile)
        run("swift", "build", "--build-system", "native", "-c", profile)
        binary = Path(run("swift", "build", "--build-system", "native", "-c", profile, "--show-bin-path")) / "TypingAssistant"
        assert run(str(binary)) == str(expected), "Swift executable retained the previous Rust engine"
        if profile == "release":
            check_app(binary, expected)

    def check_app(binary, expected):
        """The packaged app finds its resources without the build folder and does not name it."""
        app = root / "dist/Pim.app"
        shutil.rmtree(app, ignore_errors=True)
        name = "TypingAssistant_TypingAssistantCore.bundle"
        built, hidden = binary.with_name(name), binary.with_name("hidden")
        shutil.copytree(built, app / "Contents/Resources" / name)
        packaged = app / "Contents/MacOS/TypingAssistant"
        packaged.parent.mkdir(parents=True)
        shutil.copy2(binary, packaged)
        run("xcrun", "strip", "-S", str(packaged))
        run("codesign", "--force", "--sign", "-", str(packaged))
        built.rename(hidden)
        try:
            assert run(str(packaged)) == str(expected), "The packaged app cannot find its resources"
        finally:
            hidden.rename(built)
        errors = list(path_errors(app, root))
        assert not errors, errors

    write("sysroot-tools/fake rustc", """#!/bin/sh
printf '%s\\n' "$*" >> rustc-calls
echo /private/compiler-diagnostic >&2
printf '%s' "$SYSROOT_OUTPUT"
exit "$SYSROOT_STATUS"
""")
    write("sysroot-tools/cargo", """#!/bin/sh
printf '%s\\n' "$@" > cargo-args
exit 97
""")
    compiler = root / "sysroot-tools/fake rustc"
    compiler.chmod(0o755)
    (root / "sysroot-tools/cargo").chmod(0o755)

    def probe_sysroot(status, output):
        write("rustc-calls", "")
        result = subprocess.run(
            ["sh", "scripts/build-rust.sh"], cwd=root, capture_output=True, text=True,
            env={
                "PATH": f"{root}/sysroot-tools:/usr/bin:/bin",
                "RUSTC": str(compiler),
                "SYSROOT_STATUS": str(status),
                "SYSROOT_OUTPUT": output,
            },
        )
        assert (root / "rustc-calls").read_text().splitlines() == ["--print sysroot"]
        return result

    sysroot = "/private/toolchain with spaces"
    cargo_args = root / "cargo-args"
    for status, output in [
        (17, ""), (17, sysroot + "\n"), (0, ""), (0, "relative/path\n"),
        (0, sysroot + "\n/second\n"), (0, sysroot + "\n\n"), (0, sysroot + "\r/second"),
    ]:
        result = probe_sysroot(status, output)
        assert not cargo_args.exists(), f"Cargo ran for invalid sysroot response {status, output!r}"
        assert result.returncode != 0 and "sysroot" in result.stderr
        assert "/private/" not in result.stdout + result.stderr
        assert "relative/path" not in result.stdout + result.stderr
    for path in [sysroot, "/private/O'Brien", "/private/O'Brien \"nightly\"\\bin"]:
        result = probe_sysroot(0, path + "\n")
        assert result.returncode == 97
        assert "/private/" not in result.stdout + result.stderr
        args = cargo_args.read_text().splitlines()
        assert args.count("--config") == 1
        key, _, value = args[args.index("--config") + 1].partition("=")
        assert key == "build.rustflags"
        assert json.loads(value) == [
            f"--remap-path-prefix={path}=/rust",
            f"--remap-path-prefix={root.resolve()}=/pim",
        ]

    rust(1)
    run("cargo", "generate-lockfile", "--offline")
    build("debug", 1)
    header = root / ".build/rust/lib/RustBuildIdentity.h"
    modified = header.stat().st_mtime_ns
    run("sh", "scripts/build-rust.sh")
    assert header.stat().st_mtime_ns == modified, "An unchanged Rust build invalidated SwiftPM"
    rust(2)
    library = header.with_name("libtyping_assistant_core.a")
    previous_library = library.read_bytes()
    previous_header = header.read_bytes()
    stub = root / "fake tools/shasum"
    for output, status in [("a" * 64 + "  -", 7), ("", 0), ("a" * 63, 0), ("g" * 64, 0)]:
        write(stub, f"#!/bin/sh\necho '{output}'\nexit {status}\n")
        stub.chmod(0o755)
        result = subprocess.run(
            ["sh", "scripts/build-rust.sh"], cwd=root, capture_output=True,
            env={**os.environ, "PATH": f"{stub.parent}{os.pathsep}{os.environ['PATH']}"},
        )
        assert result.returncode != 0, f"Build accepted shasum output {output!r} with status {status}"
        assert library.read_bytes() == previous_library, "Failed hash replaced the active Rust library"
        assert header.read_bytes() == previous_header, "Failed hash changed the Rust build identity"
        assert header.stat().st_mtime_ns == modified, "Failed hash invalidated SwiftPM"
    build("debug", 2)
    build("release", 12)
    build("debug", 2)
    # The default build system must copy binary .lm resources, rather than invoke Lex.
    for profile, expected in [("debug", 2), ("release", 12)]:
        run("sh", "scripts/build-rust.sh", profile)
        run("swift", "build", "-c", profile)
        binary = Path(run("swift", "build", "-c", profile, "--show-bin-path")) / "TypingAssistant"
        assert run(str(binary)) == str(expected), f"Default {profile} build linked the wrong Rust profile"
        if profile == "release":
            check_app(binary, expected)

    write("bin/xcrun", """#!/bin/sh
if [ "$1" = otool ] && [ "$2" = -l ]; then
  echo "$TEST_LOAD_COMMANDS"
  echo 'synthetic otool' >&2
  exit "$TEST_OTOOL_STATUS"
fi
exec /usr/bin/xcrun "$@"
""")
    (root / "bin/xcrun").chmod(0o755)
    for commands, status, allowed in [
        ("minos 14.0", 1, False),
        ("", 0, False),
        ("minos unknown", 0, False),
        ("minos 14.0\nminos 14.0.1", 0, False),
        ("cmd LC_VERSION_MIN_MACOSX\nversion 10.12", 0, True),
        ("minos 14.0.0", 0, True),
    ]:
        result = subprocess.run(
            ["sh", "scripts/build-rust.sh"], cwd=root, capture_output=True, text=True,
            env={**os.environ, "PATH": f"{root / 'bin'}:{os.environ['PATH']}",
                 "TEST_LOAD_COMMANDS": commands, "TEST_OTOOL_STATUS": str(status)},
        )
        assert "synthetic otool" in result.stderr, result.stderr
        assert (result.returncode == 0) == allowed, (commands, status, result.stderr)
    print("Rust-only incremental rebuild, profile switching and packaged resources passed")
