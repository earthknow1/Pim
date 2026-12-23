#!/usr/bin/env python3
"""Check offline, paired text-model judgments for Pim's download and import catalog."""

import json
import math
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = "Sources/TypingAssistant/LocalModels.swift"
EVALS = ROOT / "docs/evals/model-benchmarks"
BASELINE_FILE = EVALS / "baseline.json"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def declaration(source, name):
    # Read a whole static member. Never accept a literal prefix of a computed list.
    source = re.sub(r"^ *//.*$", "", source, flags=re.M)
    members = re.findall(
        rf"^  static (?:let|var) {name}\b(.*?)(?=^  \w|^}})", source, re.M | re.S
    )
    require(len(members) == 1, f"expected one LocalModel.{name} declaration")
    return " ".join(members[0].split())


def identity(source, name, pack):
    # Keep the accepted Swift syntax narrow so a refactor cannot silently drop a model.
    url = (r'(?:URL\(string: "[^"]+"\)!|\w+\.url)' if pack else
           r'gguf\( *"[^"]+", revision: ("[a-f0-9]{40}"|\w+), file: "[^"]+"\)')
    match = re.fullmatch(
        r'= LocalModel\( *id: "([A-Za-z0-9][A-Za-z0-9._-]*)", title: "[^"]+", url: '
        + url + r', bytes: (?P<bytes>[0-9_]+), sha256: "(?P<sha>[a-f0-9]{64})", profile: \.\w+\)',
        declaration(source, name),
    )
    require(match, f"unrecognized LocalModel.{name} identity or URL")
    revision = None
    if not pack:
        value = match[2]
        if not value.startswith('"'):
            value = declaration(source, value).removeprefix("= ")
        require(re.fullmatch(r'"[a-f0-9]{40}"', value), f"unresolved revision for {name}")
        revision = value.strip('"')
    return {"id": match[1], "revision": revision, "bytes": int(match["bytes"]), "sha256": match["sha"]}


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True)


def baseline(path=BASELINE_FILE):
    # Only these two pinned artifacts remain eligible without new evidence.
    data = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
    require(isinstance(data, dict) and set(data) == {"chinda4", "gemmaANE"},
            f"expected chinda4 and gemmaANE in {path}")
    for key, model in data.items():
        require(isinstance(model, dict) and set(model) == {"id", "revision", "bytes", "sha256"}
                and text(model["id"]) and type(model["bytes"]) is int
                and re.fullmatch(r"[a-f0-9]{64}", model["sha256"] or ""),
                f"invalid baseline entry for {key}")
    return data


def catalog(source):
    downloads = re.fullmatch(r"= \[([,\w\s]*)\]", declaration(source, "catalog"))
    imports = re.fullmatch(
        r": \[LocalModel\] \{ #if arch\(arm64\) if #available\(macOS 15, \*\) "
        r"\{ return \[([.,\w\s]*)\] \} #endif return \[\] \}",
        declaration(source, "packs"),
    )
    require(downloads and imports, "unrecognized LocalModel.catalog or .packs structure")
    require(declaration(source, "allModels") == ": [LocalModel] { packs + catalog }",
            "unrecognized LocalModel.allModels structure")
    models = {}
    for group, pack in ((downloads, False), (imports, True)):
        if not group[1].strip():
            continue
        for entry in group[1].strip().removesuffix(",").split(","):
            name = entry.strip().removeprefix(".")
            require(re.fullmatch(r"\w+", name), f"unrecognized catalog entry {entry!r}")
            model = identity(source, name, pack)
            require(model["id"] not in models, f"duplicate model ID {model['id']}")
            models[model["id"]] = model
    return models


def unique_object(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs), "duplicate JSON key")
    return result


def text(value):
    return isinstance(value, str) and value.strip()


def judgment(row, label):
    require(isinstance(row, dict) and set(row) <= {"output", "failure", "score", "note", "ms"},
            f"{label}: unexpected result fields")
    score = row.get("score")
    require(type(score) is int and score in (0, 1, 2), f"{label}: expected score 0, 1 or 2")
    if "note" in row:
        require(text(row["note"]), f"{label}: invalid note")
    if "ms" in row:
        ms = row["ms"]
        require(type(ms) in (float, int) and 0 < ms < math.inf, f"{label}: invalid ms")
    if "failure" in row:
        require(text(row["failure"]) and "output" not in row and score == 0,
                f"{label}: failure requires score 0 and no output")
        return 0, 0
    require(text(row.get("output")), f"{label}: missing output or failure")
    require(score == 2 or text(row.get("note")), f"{label}: explain score {score}")
    return int(score == 2), int(score == 0)


def compare(proof, incumbent, candidate):
    fields = {"incumbent", "candidate", "task", "criteria", "build", "mode", "method", "cases"}
    require(isinstance(proof, dict) and set(proof) == fields, f"expected fields {sorted(fields)}")
    for side, model in (("incumbent", incumbent), ("candidate", candidate)):
        require(proof[side] == model and type(proof[side]["bytes"]) is int,
                f"expected {side} {model}")
    require(proof["task"] in ("translation", "rewrite"), "expected translation or rewrite")
    require(all(text(proof[key]) for key in ("criteria", "build", "mode", "method")),
            "missing shared criteria, build, mode or method")
    cases = proof["cases"]
    require(isinstance(cases, list) and cases, "expected paired cases")
    seen = set()
    ready = [0, 0]
    errors = [0, 0]
    for case in cases:
        shared = {"id", "source", "instruction", "check"}
        require(isinstance(case, dict) and set(case) == shared | {"incumbent", "candidate"}
                and all(text(case[k]) for k in shared), "invalid or unpaired case")
        key = case["id"].strip()
        require(key not in seen, f"duplicate case {key}")
        seen.add(key)
        for i, side in enumerate(("incumbent", "candidate")):
            good, serious = judgment(case[side], f"{key} {side}")
            ready[i] += good
            errors[i] += serious
        old, new = case["incumbent"], case["candidate"]
        if "output" in old and old["output"] == new.get("output"):
            require(old["score"] == new["score"], f"{key}: inconsistent scores for identical output")
    summary = (f"{proof['task']} (n={len(cases)}), ready {ready[0]} -> {ready[1]}, "
               f"serious errors {errors[0]} -> {errors[1]}")
    require(ready[1] > ready[0] and errors[1] <= errors[0], f"no quality win: {summary}")
    return summary


def history():
    # A PR merge checkout has the target branch as its first parent. Skip later
    # edits that kept the same weights so accepted evidence remains reproducible.
    revisions = git("log", "--first-parent", "--format=%H", "--", SOURCE)
    for revision in revisions.splitlines():
        yield catalog(git("show", f"{revision}:{SOURCE}"))


def incumbent_for(candidate, pinned, snapshots):
    for previous in snapshots:
        old = previous.get(candidate["id"])
        if old != candidate:
            if old is not None:
                return old
            recommended = previous.get(pinned["chinda4"]["id"])
            require(recommended, "identify the new Recommended incumbent for this catalog")
            return recommended
    return next((m for m in pinned.values() if m["id"] == candidate["id"]), pinned["chinda4"])


def check(source, pinned, directory, snapshots=history):
    models = catalog(source)
    previous = {model["id"]: model for model in pinned.values()}
    for name, candidate in models.items():
        if candidate == previous.get(name):
            continue
        path = directory / f"{name}.json"
        require(path.is_file() and not path.is_symlink(),
                f"{name}: missing benchmark {path}")
        try:
            proof = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
            incumbent = incumbent_for(candidate, pinned, snapshots())
            print(name, compare(proof, incumbent, candidate))
        except ValueError as error:
            raise ValueError(f"{path}: {error}") from error
    return len(models)


if __name__ == "__main__":
    try:
        require(EVALS.resolve() == EVALS, f"unexpected symlink in {EVALS}")
        count = check((ROOT / SOURCE).read_text(encoding="utf-8"), baseline(), EVALS)
        print(f"Checked {count} active local text models.")
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"Model benchmark check failed: {error}")
