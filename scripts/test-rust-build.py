"""Exercise the real Cargo script and SwiftPM manifest without changing app sources."""

from pathlib import Path
import shutil
import subprocess
import tempfile

repository = Path(__file__).resolve().parent.parent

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
        "Sources/CTypingAssistantRust/bridge.c",
        "Sources/CTypingAssistantRust/include/TypingAssistantRust.h",
        "Sources/TypingAssistantCore/Resources/Langslip/langslip.js",
        "Sources/TypingAssistantCore/Resources/Langslip/LICENSE.txt",
        "Sources/TypingAssistantCore/Resources/Langslip/NOTICE.md",
        "Tests/TypingAssistantCoreTests/Fixtures/layout-detection.tsv",
    ]:
        destination = root / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(repository / name, destination)
    write("Cargo.toml", '[package]\nname="typing-assistant-core"\nversion="0.1.0"\nedition="2021"\n[lib]\npath="rust/src/lib.rs"\ncrate-type=["staticlib"]\n')
    write("Tests/TypingAssistantCoreTests/Placeholder.swift", "// Build-only fixture.\n")
    write("Sources/TypingAssistantCore/Probe.swift", '''
import CTypingAssistantRust
import Foundation
public func probe() -> UInt32 {
  let url = Bundle.module.url(forResource: "layout-english", withExtension: "lm")!
  precondition(try! Data(contentsOf: url) == Data([84, 65, 76, 77, 0, 255]))
  for (file, ext) in [("langslip", "js"), ("LICENSE", "txt"), ("NOTICE", "md")] {
    precondition(Bundle.module.url(forResource: file, withExtension: ext, subdirectory: "Langslip") != nil)
  }
  return ta_engine_available(nil)
}
''')
    write("Sources/PimVision/Placeholder.swift", "// Build-only fixture.\n")
    write("Sources/PimOCR/main.swift", "// Build-only fixture.\n")
    write("Sources/TypingAssistant/main.swift", "import TypingAssistantCore\nprint(probe())\n")
    for name in ["layout-english.lm", "layout-thai.lm", "en_words.txt", "RightType-LICENSE.txt"]:
        path = root / "Sources/TypingAssistantCore/Resources" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(bytes([84, 65, 76, 77, 0, 255]))

    def rust(value):
        write("rust/src/lib.rs", f'''#[no_mangle]
pub extern "C" fn ta_engine_available(_: *const ()) -> u32 {{
    {value} + if cfg!(debug_assertions) {{ 0 }} else {{ 10 }}
}}
''')

    def build(profile, expected):
        run("sh", "scripts/build-rust.sh", profile)
        run("swift", "build", "--build-system", "native", "-c", profile)
        binary = Path(run("swift", "build", "--build-system", "native", "-c", profile, "--show-bin-path")) / "TypingAssistant"
        assert run(str(binary)) == str(expected), "Swift executable retained the previous Rust engine"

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
    print("Rust-only incremental rebuild, profile switching and default resource build passed")
