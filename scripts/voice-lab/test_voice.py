import hashlib
import json
import os
import shutil
import tempfile
import unittest
import wave
from pathlib import Path
from unittest.mock import patch

import corpus
from scoring import measure, score, summarize


class Metrics(unittest.TestCase):
    def test_review_changes_only_the_reference(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            row = {"id": "h01", "text": "สี่", "split": "held"}
            audio = bytes(16_000)
            corpus.snapshot(root, "earth", [(row, audio)])
            corpus.snapshot(root, "reviewed-v1", [(dict(row, text="ห้า"), audio)])
            original, data = next(corpus.inputs("held", root))
            reviewed, same_data = next(corpus.inputs("held", root, reviewed=True))
            self.assertEqual((original["text"], reviewed["text"]), ("สี่", "ห้า"))
            self.assertEqual(data, same_data)
            self.assertFalse(list(corpus.inputs("tune", root, reviewed=True)))

    def test_spacing_and_case(self):
        result = measure("ลอง API", "ลองapi")
        self.assertEqual(result["exact"]["spaces"], 1)
        self.assertEqual(result["exact"]["errors"], 4)
        self.assertEqual(result["normalized"]["errors"], 0)
        self.assertEqual(measure("รุ่น 2.3", "รุ่น 23")["normalized"]["errors"], 1)
        self.assertEqual(measure("ดี มาก", "ดี  มาก")["exact"]["spaces"], 1)

    def test_endings_and_repeats(self):
        self.assertEqual(measure("ไปด้วยนะ", "ไปด้วย")["normalized"]["tail"], 2)
        self.assertFalse(measure("ลอง ลอง", "ลอง ลอง")["repeat"])
        self.assertTrue(measure("ส่ง PDF", "ส่ง PDF ส่ง PDF")["repeat"])
        self.assertTrue(measure("ลอง ลอง", "ลอง ลอง ลอง")["repeat"])
        self.assertEqual(measure("ลอง", "")["normalized"]["tail"], 3)

    def test_delivery_and_silence(self):
        case = {"key": "t01", "text": "ไป", "frames": 16000, "raw": "ไป"}
        delivery = {
            "field": "ไป",
            "stream": "ไป",
            "frames": 16000,
            "status": "unverified",
            "partials": [],
            "verified": False,
            "caret": True,
            "fieldMS": 10,
            "maxLagMS": 2,
        }
        row = score(case, delivery)
        self.assertEqual(row["firstDifference"], "delivery")
        self.assertEqual(summarize([row])["deliveryFailures"], 1)
        self.assertIsNone(row["fieldMS"])
        delivery.update(status="replaced", verified=True, field="ไป ไป", stream="ไป ไป")
        self.assertEqual(score(case, delivery)["firstDifference"], "stream")
        delivery.update(stream="ไป")
        self.assertEqual(score(case, delivery)["firstDifference"], "field")
        case.update(raw="", text="")
        delivery.update(partials=["ไป"])
        totals = summarize([score(case, delivery)])
        self.assertEqual(totals["partialFalseText"], 1)
        self.assertEqual(totals["field"]["falseText"], 1)
        self.assertIsNone(totals["field"]["exact"]["cer"])
        self.assertEqual(totals["raw"]["falseText"], 0)


class ReviewedReadings(unittest.TestCase):
    def test_long_split_requires_own_matching_review_and_distinct_audio(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "v1"
            pack = root.parent / "long-v1"
            reader = pack / "earth"
            reviews = reader / "review-01"
            reviews.mkdir(parents=True)
            articles = [
                {"id": "r01", "text": "หนึ่ง", "split": "tune"},
                {"id": "r02", "text": "สอง", "split": "held"},
            ]
            corpus.save(pack / "prompts.json", articles)
            with patch.object(corpus, "ARTICLES_SHA", corpus.digest(pack / "prompts.json")):
                self.exercise_splits(root, reader, reviews)

    def exercise_splits(self, root, reader, reviews):
        def write_audio(key, value):
            audio = bytes([value, 0]) * 8000
            with wave.open(str(reader / (key + ".wav")), "wb") as wav:
                wav.setparams((1, 2, corpus.RATE, 0, "NONE", ""))
                wav.writeframes(audio)
            return hashlib.sha256(audio).hexdigest()

        def freeze(split):
            return corpus.freeze(root, speaker="earth", reviewed_split=split)

        def read(split):
            return [
                row["text"] for row, _ in corpus.inputs(split, root, speaker="earth", reviewed=True)
            ]

        review = {"id": "r01", "method": "heard", "text": "อ่านหนึ่ง", "sha256": write_audio("r01", 1)}
        path = reviews / "r01.json"
        with self.assertRaisesRegex(ValueError, "1 more"):
            corpus.freeze(root, speaker="earth")
        with self.assertRaisesRegex(ValueError, "1 more"):
            freeze("held")
        with self.assertRaises(ValueError):
            corpus.freeze(root, reviewed_split="tune")
        for bad in [
            [],
            None,
            dict(review, id="r02"),
            dict(review, method="raw"),
            dict(review, text=" "),
        ]:
            path.write_text(json.dumps(bad))
            with self.assertRaisesRegex(ValueError, "r01"):
                freeze("tune")
        path.write_text(json.dumps(review))
        write_audio("r01", 2)
        with self.assertRaisesRegex(ValueError, "r01"):
            freeze("tune")
        write_audio("r01", 1)
        freeze("tune")
        self.assertFalse((reader / "frozen").exists())
        self.assertFalse((reader / "reviewed-v1/held").exists())
        path.write_text(json.dumps(dict(review, text="เปลี่ยนบท")))
        with self.assertRaisesRegex(ValueError, "Frozen inputs differ"):
            freeze("tune")
        self.assertEqual(read("tune"), ["อ่านหนึ่ง"])
        write_audio("r01", 3)
        for value in (1, 2):
            other = dict(review, id="r02", text="อ่านสอง", sha256=write_audio("r02", value))
            (reviews / "r02.json").write_text(json.dumps(other))
            if value == 1:
                with self.assertRaisesRegex(ValueError, "Duplicate"):
                    freeze("held")
            else:
                freeze("held")
        self.assertEqual(read("held"), ["อ่านสอง"])
        self.assertEqual(read("tune"), ["อ่านหนึ่ง"])


@unittest.skipUnless(os.environ.get("VOICE_LAB_FIXTURES"), "Needs the local v1 pack and Kanya WAV")
class Freeze(unittest.TestCase):
    def test_split_and_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            shutil.copyfile(corpus.ROOT / "prompts.json", root / "prompts.json")
            with self.assertRaises(ValueError):
                corpus.freeze(root)
            rows = corpus.prompts(root)
            for i, row in enumerate(rows):
                shutil.copyfile(corpus.DATA / f"trim{i % 8}.wav", root / (row["id"] + ".wav"))
            with self.assertRaisesRegex(ValueError, "Duplicate"):
                corpus.freeze(root)
            for i, row in enumerate(rows):
                path = root / (row["id"] + ".wav")
                frames = corpus.pcm(path)
                with wave.open(str(path), "wb") as wav:
                    wav.setparams((1, 2, corpus.RATE, 0, "NONE", ""))
                    wav.writeframes(frames + bytes(2 * i))
            manifest = corpus.freeze(root)
            self.assertEqual(corpus.freeze(root), manifest)
            tune = list(corpus.inputs("tune", root))
            held = list(corpus.inputs("held", root))
            for split, count in ((tune, 24), (held, 16)):
                self.assertEqual(len(split), count)
                self.assertEqual(sum(not x["text"] for x, _ in split), 2)
            self.assertTrue({x["id"] for x, _ in tune}.isdisjoint(x["id"] for x, _ in held))
            shutil.copyfile(corpus.DATA / "trim1.wav", root / "t01.wav")
            with self.assertRaises(ValueError):
                corpus.freeze(root)
            self.assertEqual(tune[0], next(corpus.inputs("tune", root)))
            key = tune[0][0]["sha256"]
            manifest.with_name(key + ".s16").write_bytes(b"bad")
            with self.assertRaises(ValueError):
                next(corpus.inputs("tune", root))

    def test_long_reads_have_independent_snapshots(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            root = base / "v1"
            pack = base / "long-v1"
            pack.mkdir()
            shutil.copyfile(corpus.LONG / "prompts.json", pack / "prompts.json")
            rows = corpus.prompts(pack, corpus.ARTICLES_SHA)
            self.assertEqual(len(rows), 8)
            self.assertEqual(len({r["id"] for r in rows}), 8)
            for speaker in corpus.SPEAKERS:
                target = pack / speaker
                target.mkdir()
                with self.assertRaisesRegex(ValueError, "8 more clips"):
                    corpus.freeze(root, speaker=speaker)
                for i, row in enumerate(rows):
                    data = corpus.pcm(corpus.DATA / f"trim{i}.wav")
                    path = target / (row["id"] + ".wav")
                    with wave.open(str(path), "wb") as wav:
                        wav.setparams((1, 2, corpus.RATE, 0, "NONE", ""))
                        wav.writeframes(data + bytes(640_000 + (2 if speaker == "guest" else 0)))
                    with self.assertRaises(ValueError):
                        corpus.pcm(path)
                frozen = corpus.freeze(root, speaker=speaker)
                self.assertEqual(frozen.parent, target / "frozen")
                self.assertFalse((root / "earth").exists())
            for split, count in [("tune", 5), ("held", 3)]:
                a = list(corpus.inputs(split, root, speaker="earth"))
                b = list(corpus.inputs(split, root, speaker="guest"))
                self.assertEqual((len(a), len(b)), (count, count))
                for (one, audio), (two, other) in zip(a, b):
                    self.assertEqual(one["id"], two["id"])
                    self.assertEqual(one["text"], two["text"])
                    self.assertNotIn("\n", one["text"])
                    self.assertEqual((one["speaker"], two["speaker"]), ("earth", "guest"))
                    self.assertNotEqual(audio, other)
            with self.assertRaises(ValueError):
                next(corpus.inputs("held", root, speaker="../v1"))
            with self.assertRaises(ValueError):
                next(corpus.inputs("synthetic", root, speaker="guest"))
            for name in ("manifest.json", "manifest.sha256"):
                shutil.copyfile(pack / "earth/frozen" / name, pack / "guest/frozen" / name)
            with self.assertRaisesRegex(ValueError, "different reader"):
                next(corpus.inputs("held", root, speaker="guest"))


if __name__ == "__main__":
    unittest.main()
