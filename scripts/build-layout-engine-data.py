"""Pack the data of the Auto and Suggest engine into the one file that Pim ships, with its notices.

usage: python3 scripts/build-layout-engine-data.py <port data folder> [output]

The folder holds the parts of the frozen engine: `sha`, `meta.json`, `lex.bin`, `net48.bin` and the three forests.
rust/layout-engine/DATA-NOTICE.txt names the texts behind them.
rust/layout-engine/src/pack.rs reads the result and describes the format.
"""

import json
import struct
import sys
from os.path import commonprefix
from pathlib import Path

GENERATION = 11  # The same number as in rust/layout-engine/src/pack.rs.
FORMAT = 3
WIDTH = 48
MOST_SHARED = 74  # chr(ord("0") + 74) is the last letter of ASCII, z.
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
        """The keys in order, each as the number of bytes it shares with the one before it and the rest."""
        rows, before = [], ""
        for key in sorted(values):
            shared = len(commonprefix([before, key]).encode())
            while shared > MOST_SHARED:
                shared -= len(key.encode()[:shared].decode()[-1].encode())
            rows.append(f"{chr(ord('0') + shared)}{key.encode()[shared:].decode()}\t{values[key]!r}")
            before = key
        return table(name, rows)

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


def forest(data):
    """The bias and the trees, with every whole number in two bytes instead of four."""
    numbers = struct.unpack(f"<{(len(data) - 8) // 4}i", data[8:])
    return data[:8] + struct.pack(f"<{len(numbers)}h", *numbers)


def notices():
    """Everything that has to go with a copy of the engine: its data, the word breaker, the crates."""
    rust = REPOSITORY / "rust"
    crates = sorted((rust / "vendor").iterdir())
    names = ", ".join(crate.name for crate in crates)
    texts = dict.fromkeys(
        (crate / "LICENSE-MIT").read_text().strip() for crate in crates
    )
    unicode_tables = next(rust.glob("vendor/regex-syntax-*/src/unicode_tables/LICENSE-UNICODE"))
    parts = [
        "The engine and its data\n\n" + (rust / "layout-engine/DATA-NOTICE.txt").read_text().strip(),
        "The Thai word breaker\n\n" + (rust / "thaibreak/NOTICE.txt").read_text().strip(),
        f"The Rust crates {names}, used under the MIT License\n\n" + "\n\n".join(texts),
        "Unicode tables in regex-syntax\n\n" + unicode_tables.read_text().strip(),
    ]
    return ("\n\n" + "=" * 70 + "\n\n").join(parts) + "\n"


def main(source, output):
    frozen = (source / "sha").read_text().strip()
    sections = [
        f"{GENERATION} ({frozen[:12]})".encode(),
        tables(json.loads((source / "meta.json").read_text())),
        (source / "lex.bin").read_bytes(),
        bytes([WIDTH]) + (source / f"net{WIDTH}.bin").read_bytes(),
        *(forest((source / f"{name}.bin").read_bytes()) for name in ("policy", "delay", "fusion")),
    ]
    body = b"".join(struct.pack("<I", len(section)) + section for section in sections)
    data = b"PIML" + struct.pack("<IIQ", FORMAT, GENERATION, checksum(body)) + body
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(data)
    (output.parent / "NOTICE.txt").write_text(notices())
    print(f"{output}: {len(data):,} bytes, version {sections[0].decode()}")


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        raise SystemExit(__doc__)
    main(Path(sys.argv[1]), Path(sys.argv[2]) if len(sys.argv) == 3 else OUTPUT)
