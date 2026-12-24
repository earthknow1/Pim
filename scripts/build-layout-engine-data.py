"""Pack the data of the Auto and Suggest engine into the one file that Pim ships, with its notices.

usage: python3 scripts/build-layout-engine-data.py <port data folder> [output]

The folder is the `data/` that the port's `extract.mjs` writes from the frozen engine.
rust/layout-engine/src/pack.rs reads the result and describes the format.
"""

import json
import struct
import sys
from pathlib import Path

GENERATION = 10  # The same number as in rust/layout-engine/src/pack.rs.
FORMAT = 1
WIDTH = 32
REPOSITORY = Path(__file__).resolve().parent.parent
OUTPUT = REPOSITORY / "Sources/TypingAssistantCore/Resources/LayoutEngine/engine.bin"


def checksum(data):
    value = 0xCBF29CE484222325
    for byte in data:
        value = (value ^ byte) * 0x100000001B3 & 0xFFFFFFFFFFFFFFFF
    return value


def table(name, rows):
    rows = list(rows)
    if any(row.count("\t") > 1 or "\n" in row for row in rows):
        raise SystemExit(f"error: a row of {name} holds a separator")
    return "".join(line + "\n" for line in [f"{name}\t{len(rows)}", *rows])


def tables(meta):
    if meta.pop("profile") != "full":
        raise SystemExit("error: only the full profile is supported")

    def counts(name, values):
        return table(name, (f"{key}\t{value!r}" for key, value in values.items()))

    vocab, context = meta.pop("vocab"), meta.pop("context")
    text = "".join(
        counts(name, values)
        for name, values in [
            ("before", vocab.pop("before")),
            ("after", vocab.pop("after")),
            ("pairs", meta.pop("pairs")),
            ("strong", context.pop("strong")),
            ("adjacent", context.pop("adjacent")),
            ("borrowed", context.pop("borrowed")),
        ]
    )
    text += table("standard", meta.pop("standard"))
    text += table("keys", meta.pop("keys"))
    text += table("network_keys", meta.pop("netkeys"))
    text += table(
        "thresholds",
        (f"{family}\t{' '.join(map(repr, values))}" for family, values in meta.pop("thresholds").items()),
    )
    if meta or vocab or context:
        raise SystemExit(f"error: data that this format does not know: {[*meta, *vocab, *context]}")
    return text.encode()


def notices(data_notice):
    """Everything that has to go with a copy of the engine: its data, the word breaker, the crates."""
    rust = REPOSITORY / "rust"
    crates = sorted((rust / "vendor").iterdir())
    names = ", ".join(crate.name for crate in crates)
    texts = dict.fromkeys(
        (crate / "LICENSE-MIT").read_text().strip() for crate in crates
    )
    unicode_tables = next(rust.glob("vendor/regex-syntax-*/src/unicode_tables/LICENSE-UNICODE"))
    parts = [
        "The engine and its data\n\n" + data_notice.strip(),
        "The Thai word breaker\n\n" + (rust / "thaibreak/NOTICE.txt").read_text().strip(),
        f"The Rust crates {names}, used under the MIT License\n\n" + "\n\n".join(texts),
        "Unicode tables in regex-syntax\n\n" + unicode_tables.read_text().strip(),
    ]
    return ("\n\n" + "=" * 70 + "\n\n").join(parts) + "\n"


def main(source, output):
    notice, frozen = (source / "NOTICE").read_text().strip().rsplit("\n", 1)
    sections = [
        f"{GENERATION} ({frozen[:12]})".encode(),
        tables(json.loads((source / "meta.json").read_text())),
        (source / "lex.bin").read_bytes(),
        bytes([WIDTH]) + (source / f"net{WIDTH}.bin").read_bytes(),
        *((source / f"{name}.bin").read_bytes() for name in ("policy", "delay", "fusion")),
    ]
    body = b"".join(struct.pack("<I", len(section)) + section for section in sections)
    data = b"PIML" + struct.pack("<IIQ", FORMAT, GENERATION, checksum(body)) + body
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(data)
    (output.parent / "NOTICE.txt").write_text(notices(notice))
    print(f"{output}: {len(data):,} bytes, version {sections[0].decode()}")


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        raise SystemExit(__doc__)
    main(Path(sys.argv[1]), Path(sys.argv[2]) if len(sys.argv) == 3 else OUTPUT)
