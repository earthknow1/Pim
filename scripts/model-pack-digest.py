#!/usr/bin/env python3
"""Derive the immutable size and SHA-256 pinned by Pim for a prepared Core ML pack."""

import hashlib
import sys
from pathlib import Path


def fingerprint(root):
    if root.is_symlink() or not root.is_dir():
        raise ValueError("Expected a model directory")
    total = 0
    result = hashlib.sha256()
    for path in sorted(root.rglob("*"), key=lambda p: p.relative_to(root).as_posix()):
        if path.is_symlink():
            raise ValueError(f"Unexpected symlink: {path}")
        if path.is_dir() or path.name == ".DS_Store":
            continue
        if not path.is_file():
            raise ValueError(f"Unexpected file type: {path}")
        name = path.relative_to(root).as_posix()
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                total += len(chunk)
                digest.update(chunk)
        result.update(name.encode("utf-8") + b"\x00" + digest.digest())
    return total, result.hexdigest()


if __name__ == "__main__":
    for name in sys.argv[1:]:
        print(name, *fingerprint(Path(name)), flush=True)
