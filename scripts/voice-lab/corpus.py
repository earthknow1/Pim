import array
import hashlib
import json
import math
import os
import random
import re
import tempfile
import wave
from pathlib import Path

ROOT = Path.home() / "Library/Application Support/Pim Voice Lab/v1"
LONG = ROOT.parent / "long-v1"
SPEAKERS = ("earth", "guest")
ARTICLES_SHA = "b3039d88290a00bd169142bf824284474b5ae51933c9f3350c4d874b5771ee92"
DATA = Path.home() / "Models/Pim/Lomasub-20261214"
RATE = 16_000
PROMPTS_SHA = "f52882cb6178776ac025cf5103feec52423fb5281830e55ac64341a77aae6676"
SYNTHETIC_SHA = "9530df9c0448063fdd268719d1f50b50fe64fe633605bec9036654f2c91ea8a7"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def store(path, data):
    if not path.exists():
        with tempfile.NamedTemporaryFile(dir=path.parent) as file:
            file.write(data)
            file.flush()
            os.link(file.name, path)
    if path.read_bytes() != data:
        raise ValueError("Frozen data differs. Keep v1 intact and use a new version")


def save(path, data):
    store(path, json.dumps(data, ensure_ascii=False, indent=2, allow_nan=False).encode())


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def prompts(root=ROOT, expected=PROMPTS_SHA):
    source = root / "prompts.json"
    if digest(source) != expected:
        raise ValueError("Unexpected reading pack")
    return load(source)


def pcm(path, *, limit=20):
    with wave.open(str(path)) as reader:
        frames = reader.getnframes()
        if reader.getparams()[:3] != (1, 2, RATE) or not 4000 <= frames < RATE * limit:
            raise ValueError("Expected 16 kHz mono PCM16 WAV")
        data = reader.readframes(frames)
        if len(data) != frames * 2:
            raise ValueError("Incomplete WAV")
        return data


def freeze(root=ROOT, *, speaker=None, reviewed_split=None):
    if reviewed_split is not None and (speaker is None or reviewed_split not in ("tune", "held")):
        raise ValueError("Select a reader and a complete tune or held split")
    if speaker is None:
        rows = prompts(root)
    else:
        if speaker not in SPEAKERS:
            raise ValueError("Unknown reader")
        rows = prompts(root.parent / "long-v1", ARTICLES_SHA)
        if reviewed_split:
            rows = [row for row in rows if row["split"] == reviewed_split]
        for row in rows:
            row["text"] = " ".join(row["text"].split("\n\n"))
            row["speaker"] = speaker
        root = root.parent / "long-v1" / speaker
    missing = [row["id"] for row in rows if not (root / (row["id"] + ".wav")).is_file()]
    if missing:
        raise ValueError(f"Record and accept {len(missing)} more clips before freezing")
    samples = [(row, pcm(root / (row["id"] + ".wav"), limit=601 if speaker else 20)) for row in rows]
    speech = [data for row, data in samples if row["text"]]
    if len(set(speech)) != len(speech):
        raise ValueError("Duplicate speech audio. Review the accepted takes before freezing")
    if reviewed_split:
        other = "held" if reviewed_split == "tune" else "tune"
        sibling = root / "reviewed-v1" / other / "manifest.json"
        previous = {item["sha256"] for item in verified_rows(sibling)} if sibling.exists() else set()
        for row, data in samples:
            key = row["id"]
            audio_hash = hashlib.sha256(data).hexdigest()
            if audio_hash in previous:
                raise ValueError(f"Duplicate speech audio in {other} for {key}")
            review = load(root / "review-01" / (key + ".json"))
            if (
                not isinstance(review, dict)
                or review.get("id") != key
                or review.get("method") != "heard"
                or review.get("sha256") != audio_hash
                or not isinstance(review.get("text"), str)
                or not review["text"].strip()
            ):
                raise ValueError(f"Missing or mismatched reading review for {key}")
            row["text"] = review["text"].strip()
        return snapshot(root / "reviewed-v1", reviewed_split, samples)
    return snapshot(root, "frozen" if speaker else "earth", samples)


def synthetic():
    manifest = ROOT / "synthetic/manifest.json"
    if manifest.exists():
        if digest(manifest) != SYNTHETIC_SHA:
            raise ValueError("Wrong synthetic snapshot")
        return manifest
    texts = [
        "สวัสดีครับ พรุ่งนี้ขอเลื่อนประชุมจากบ่าย 2 โมงเป็น 4 โมงครึ่งได้ไหมครับ",
        "รบกวนเช็ก API เวอร์ชัน 2.3 แล้วส่งไฟล์ PDF ให้ทีมทางอีเมลก่อน 5 โมงเย็นครับ",
        "ฝากเปิด PR ใน GitHub แล้วแจ้งทีมใน Slack หน่อยครับ",
        "ช่วยตรวจสอบ Docker กับ Kubernetes ให้หน่อยครับ",
        "ผมใช้ Codex กับ Gemini ช่วยเขียนโค้ด",
        "ขอเลื่อนนัดจากวันจันทร์เป็นวันพุธที่ 15 ตอน 10 โมงครึ่งครับ",
        "พรุ่งนี้อย่าลืมซื้อข้าวกับไข่แล้วแวะไปหาคุณแม่ด้วยนะ",
        "ช่วยส่งลิงก์ Google Drive กับไฟล์ Excel มาให้หน่อยครับ",
    ]
    clips = [pcm(DATA / f"trim{i}.wav") for i in range(len(texts))]
    samples = [(f"trim{i}", text, clip) for i, (text, clip) in enumerate(zip(texts, clips))]
    gap = bytes(RATE * 2)
    minute = clips[0].ljust(50 * RATE * 2, b"\0") + clips[1]
    if len(minute) > 60 * RATE * 2:
        raise ValueError("Wrong minute fixtures")
    randomizer = random.Random(42)
    noise = array.array("h", (round(randomizer.gauss(0, 164)) for _ in range(RATE * 3)))
    hum = array.array("h", (round(328 * math.sin(i * math.pi / 160)) for i in range(RATE * 3)))
    samples.extend(
        [
            ("join", texts[0] + " " + texts[1], clips[0] + gap + clips[1]),
            ("repeat", texts[2] + " " + texts[2], clips[2] + gap + clips[2]),
            ("silence", "", gap * 3),
            ("noise", "", noise.tobytes()),
            ("hum", "", hum.tobytes()),
            ("minute", texts[0] + " " + texts[1], minute.ljust(60 * RATE * 2, b"\0")),
        ]
    )
    return snapshot(
        ROOT,
        "synthetic",
        [({"id": name, "split": "synthetic", "text": text}, clip) for name, text, clip in samples],
    )


def snapshot(root, name, samples):
    folder = root / name
    folder.mkdir(mode=0o700, exist_ok=True, parents=True)
    rows = []
    for row, data in samples:
        key = hashlib.sha256(data).hexdigest()
        rows.append(dict(row, sha256=key, frames=len(data) // 2))
    manifest = folder / "manifest.json"
    if manifest.exists() and load(manifest) != rows:
        raise ValueError("Frozen inputs differ. Keep v1 intact and use a new version")
    if name == "synthetic":
        data = json.dumps(rows, ensure_ascii=False, indent=2).encode()
        if hashlib.sha256(data).hexdigest() != SYNTHETIC_SHA:
            raise ValueError("Wrong Kanya fixtures for this baseline")
    for row, (_, data) in zip(rows, samples):
        store(folder / (row["sha256"] + ".s16"), data)
    save(manifest, rows)
    if name != "synthetic":
        store(folder / "manifest.sha256", digest(manifest).encode())
    print(name, len(rows), digest(manifest))
    return manifest


def verified_rows(manifest, expected=None):
    if expected is None:
        expected = manifest.with_suffix(".sha256").read_text()
    if digest(manifest) != expected:
        raise ValueError("Frozen manifest changed")
    return load(manifest)


def inputs(split, root=ROOT, *, speaker=None, reviewed=False):
    if speaker is not None:
        if speaker not in SPEAKERS or split not in ("tune", "held"):
            raise ValueError("Invalid reader or collection")
        reader = root.parent / "long-v1" / speaker
        folder = reader / "reviewed-v1" / split if reviewed else reader / "frozen"
    elif split == "synthetic":
        if reviewed:
            raise ValueError("Synthetic inputs have no reading review")
        folder = root / "synthetic"
    else:
        folder = root / ("reviewed-v1" if reviewed else "earth")
    manifest = folder / "manifest.json"
    rows = verified_rows(manifest, SYNTHETIC_SHA if split == "synthetic" else None)
    for row in rows:
        if row.get("speaker") != speaker:
            raise ValueError("Snapshot belongs to a different reader")
        if row["split"] != split:
            continue
        if not re.fullmatch("[a-z0-9]+", row["id"]) or not re.fullmatch("[a-f0-9]{64}", row["sha256"]):
            raise ValueError("Invalid manifest")
        path = manifest.with_name(row["sha256"] + ".s16")
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != row["sha256"] or len(data) != row["frames"] * 2:
            raise ValueError("Audio digest mismatch")
        floats = array.array("f", (v / 32768 for v in array.array("h", data)))
        yield row, floats.tobytes()
