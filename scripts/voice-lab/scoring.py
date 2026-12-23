import json
import re
import statistics
import unicodedata
from pathlib import Path

from corpus import digest, load, save

STAGES = ("raw", "stream", "field")


def normalized(text):
    return "".join(unicodedata.normalize("NFC", text.casefold()).split())


def edits(ref, text):
    costs = [list(range(len(text) + 1))]
    for i, a in enumerate(ref, 1):
        row = [i]
        prev = costs[-1]
        for j, b in enumerate(text, 1):
            row.append(min(prev[j] + 1, row[-1] + 1, prev[j - 1] + (a != b)))
        costs.append(row)
    i, j = len(ref), len(text)
    counts = {"sub": 0, "ins": 0, "delete": 0, "spaces": 0, "tail": 0}
    while i or j:
        a, b = ref[i - 1 : i], text[j - 1 : j]
        if i and j and a == b:
            i, j = i - 1, j - 1
            continue
        if i and costs[i][j] == costs[i - 1][j] + 1:
            counts["delete"] += 1
            counts["spaces"] += a.isspace()
            if i == len(ref) - counts["tail"]:
                counts["tail"] += 1
            i -= 1
        elif j and costs[i][j] == costs[i][j - 1] + 1:
            counts["ins"] += 1
            counts["spaces"] += b.isspace()
            j -= 1
        else:
            counts["sub"] += 1
            counts["spaces"] += a.isspace() or b.isspace()
            i, j = i - 1, j - 1
    return dict(counts, errors=costs[-1][-1], chars=len(ref))


def extra_repeat(ref, text):
    for match in re.finditer(r"(?=(.{2,}?)\1)", text):
        phrase = match[1]
        if text.count(phrase) > ref.count(phrase) and phrase in ref:
            return True
    return False


def measure(ref, text):
    a, b = normalized(ref), normalized(text)
    return {
        "exact": edits(ref, text),
        "normalized": edits(a, b),
        "repeat": bool(a) and extra_repeat(a, b),
        "falseText": not ref and bool(text),
    }


def score(case, delivery):
    outputs = {"raw": case["raw"], "stream": delivery.get("stream"), "field": delivery.get("field")}
    ref = case["text"]
    verified = (
        delivery["verified"]
        and delivery["caret"]
        and outputs["field"] is not None
        and delivery["status"] == ("replaced" if outputs["field"] else "noText")
        and delivery["frames"] == case["frames"]
        and outputs["stream"] is not None
    )
    stages = {k: measure(ref, text) for k, text in outputs.items() if text is not None}
    first = next((k for k in STAGES if k in stages and stages[k]["exact"]["errors"]), None)
    return {
        "key": case["key"],
        "control": not ref,
        "stages": stages,
        "verified": verified,
        "firstDifference": first or (None if verified else "delivery"),
        "streamChanged": outputs["raw"] is not None and outputs["raw"] != outputs["stream"],
        "fieldChanged": outputs["stream"] != outputs["field"],
        "partialFalseText": not ref and any(delivery["partials"]),
        "undo": delivery.get("undo"),
        "status": delivery["status"],
        "streamMS": delivery.get("streamMS"),
        "fieldMS": delivery.get("fieldMS") if verified else None,
        "maxLagMS": delivery["maxLagMS"],
    }


def summarize(rows):
    stats = {
        "cases": len(rows),
        "deliveryFailures": sum(not r["verified"] for r in rows),
        "undoFailures": sum(r["undo"] is False for r in rows),
        "undoChecks": sum(r["undo"] is not None for r in rows),
        "partialFalseText": sum(r["partialFalseText"] for r in rows),
        "maxLagMS": round(max(r["maxLagMS"] for r in rows), 2),
    }
    for stage in STAGES:
        results = [r["stages"][stage] for r in rows if stage in r["stages"]]
        speech = [r for r in results if r["exact"]["chars"]]
        summary = {
            "speech": len(speech),
            "controls": len(results) - len(speech),
            "falseText": sum(r["falseText"] for r in results),
            "spaces": sum(r["exact"]["spaces"] for r in speech),
            "repeats": sum(r["repeat"] for r in speech),
            "endings": sum(r["normalized"]["tail"] > 0 for r in speech),
        }
        for mode in ("exact", "normalized"):
            chars = sum(r[mode]["chars"] for r in speech)
            errors = sum(r[mode]["errors"] for r in speech)
            summary[mode] = {"errors": errors, "chars": chars, "cer": errors / chars if chars else None}
        stats[stage] = summary
    for key in ("streamMS", "fieldMS"):
        values = [r[key] for r in rows if r[key] is not None and not r["control"]]
        if values:
            stats[key] = {
                "n": len(values),
                "median": round(statistics.median(values), 2),
                "low": round(min(values), 2),
                "high": round(max(values), 2),
            }
    return stats


def report(folder):
    manifest = load(folder / "inputs.json")
    rows = [score(case, load(folder / (case["key"] + ".json"))) for case in manifest["cases"]]
    summary = summarize(rows)
    paired = [r for r in rows if all(k in r["stages"] for k in STAGES) and r["verified"]]
    payload = {
        "summary": summary,
        "paired": summarize(paired) if paired else None,
        "rows": rows,
        "inputs": digest(folder / "inputs.json"),
    }
    path = folder / ("scores-" + digest(Path(__file__))[:12] + ".json")
    save(path, payload)
    print(manifest["split"], json.dumps(summary, indent=2))
    if payload["paired"]:
        print("Verified paired cases", len(paired))
        for stage in STAGES:
            totals = payload["paired"][stage]
            print(stage, totals["exact"], totals["normalized"])
    print(path)
    return not summary["deliveryFailures"] and not summary["undoFailures"]
