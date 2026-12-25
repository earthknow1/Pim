"""Exercise the real Cargo script and SwiftPM manifest without changing app sources."""

from pathlib import Path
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
    write("Sources/TypingAssistant/main.swift", "import TypingAssistantCore\nprint(probe())\n")
    for name in [
        "layout-english.lm", "layout-thai.lm", "en_words.txt", "RightType-LICENSE.txt", "DATA-NOTICE.md",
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

    rust(1)
    run("cargo", "generate-lockfile", "--offline")
    build("debug", 1)
    header = root / ".build/rust/lib/RustBuildIdentity.h"
    modified = header.stat().st_mtime_ns
    run("sh", "scripts/build-rust.sh")
    assert header.stat().st_mtime_ns == modified, "An unchanged Rust build invalidated SwiftPM"
    rust(2)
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
    print("Rust-only incremental rebuild, profile switching and packaged resources passed")
