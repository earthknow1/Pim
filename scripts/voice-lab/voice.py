import argparse
import os
import plistlib
import struct
import subprocess
import sys
import uuid
import wave
from pathlib import Path

from corpus import LONG, RATE, ROOT, SPEAKERS, digest, freeze, inputs, save, synthetic
from scoring import report

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
BUNDLE = Path("/Applications/Pim.app/Contents")
HELPER = BUNDLE / "Helpers/PimLomasub"
REVISION = "66337ad560b75ac7e440987ba603cf71838e1c95"
MODEL = ROOT.parents[1] / "dev.earthknow.TypingAssistant/Models/Voice/Lomasub" / REVISION
MODEL_SHA = {
    "tokenizer.json": "f36ba4602c85ee730ce15deae1f0c24c62ecd96e5b4e03c46cc064789d178dc9",
    "generation_config.json": "f141f8cc307f7f2cceab8210237453ccfabfebc45b1cd86d66e38a1f3307b307",
    "model.safetensors": "bacf996ff7ccef3fdac3a17eaf8f6be1d707784653a0375dd7b0aa5a2ea66b89",
}


def identity():
    if any(digest(MODEL / name) != value for name, value in MODEL_SHA.items()):
        raise ValueError("Installed Lomasub assets differ")
    info = plistlib.loads((BUNDLE / "Info.plist").read_bytes())
    source = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip()
    shipped = ["Sources", "rust", "native", "Package.swift", "Cargo.toml", "Cargo.lock"]
    subprocess.run(["git", "diff", "--quiet", "HEAD", "--", *shipped], cwd=REPO, check=True)
    installed = info["TACommitHash"]
    matches = (
        subprocess.run(
            ["git", "diff", "--quiet", installed, "HEAD", "--", *shipped], cwd=REPO, check=False
        ).returncode
        == 0
    )
    if not matches:
        print(
            "Warning: checkout code differs from the installed helper's source. Not a matched baseline."
        )
    return {
        "source": source,
        "helper": digest(HELPER),
        "revision": REVISION,
        "model": MODEL_SHA,
        "commit": installed,
        "sourceMatchesInstalled": matches,
        "version": info["CFBundleShortVersionString"],
        "build": info["CFBundleVersion"],
        "chunkFrames": 1600,
        "rate": RATE,
        "field": "NSTextView",
        "runner": digest(REPO / "Tests/TypingAssistantCoreTests/VoiceReplayTests.swift"),
    }


def decode(audio):
    packet = struct.pack("<I", len(audio) // 4) + audio
    result = subprocess.run([HELPER, MODEL], input=packet, capture_output=True, check=True, timeout=60)
    reply = result.stdout
    if len(reply) < 8 or reply[:4] != b"PIM1" or struct.unpack("<I", reply[4:8])[0] != len(reply) - 8:
        raise ValueError("Invalid helper reply")
    return reply[8:].decode()


def replay(split, repeats, selected=None, *, speaker=None, reviewed=False):
    meta = identity()
    rows = list(inputs(split, speaker=speaker, reviewed=reviewed))
    if selected:
        if split != "synthetic":
            raise ValueError("Only synthetic runs allow case selection")
        rows = [(row, audio) for row, audio in rows if row["id"] == selected]
    if not rows or repeats < 1:
        raise ValueError("No inputs")
    run = (LONG / speaker if speaker else ROOT) / "runs" / str(uuid.uuid4())
    run.mkdir(parents=True, mode=0o700)
    print(f"{split} · {len(rows)} clips × {repeats} · {run}", flush=True)
    subprocess.run(["swiftc", HERE / "Field.swift", "-o", run / "Field"], check=True)
    cases = []
    for trial in range(repeats):
        for row, audio in rows:
            key = f"{trial + 1:03}-{row['id']}"
            path = run / (key + ".pcm")
            path.write_bytes(audio)
            raw = decode(audio) if row["frames"] <= 20 * RATE else None
            cases.append(dict(row, trial=trial + 1, key=key, raw=raw, pcm=digest(path)))
    save(run / "inputs.json", dict(meta, split=split, speaker=speaker, reviewed=reviewed, cases=cases))
    env = dict(os.environ, PIM_VOICE_REPLAY=str(run), PIM_VOICE_MODEL=str(MODEL))
    print("Keep the temporary field focused until playback finishes.", flush=True)
    subprocess.run(
        ["sh", "scripts/test.sh", "--filter", "voiceLabReplay"],
        cwd=REPO,
        env=env,
        check=True,
        stdout=subprocess.DEVNULL,
    )
    for case in cases:
        if digest(run / (case["key"] + ".pcm")) != case["pcm"]:
            raise ValueError("PCM changed during replay")
    return run


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="action", required=True)
    snapshot = sub.add_parser("freeze")
    snapshot.add_argument("--reader", choices=SPEAKERS)
    snapshot.add_argument(
        "--reviewed-split", choices=["tune", "held"], help="Freeze one reviewed long reading set"
    )
    run = sub.add_parser("replay")
    run.add_argument("split", choices=["synthetic", "tune", "held"])
    run.add_argument("--reader", choices=SPEAKERS, help="Long readings for this speaker only")
    run.add_argument(
        "--reviewed", action="store_true", help="Use reviewed references for the selected set"
    )
    run.add_argument("--repeat", type=int, default=1)
    run.add_argument("--case", help="Single synthetic case for repeatability checks")
    sub.add_parser("score").add_argument("run", type=Path)
    args = parser.parse_args()
    if args.action == "freeze":
        freeze(speaker=args.reader, reviewed_split=args.reviewed_split)
        return
    if args.action == "replay":
        if args.split == "synthetic":
            synthetic()
        folder = replay(args.split, args.repeat, args.case, speaker=args.reader, reviewed=args.reviewed)
    else:
        folder = args.run.resolve()
        if folder.parent not in [ROOT / "runs", *(LONG / who / "runs" for who in SPEAKERS)]:
            raise ValueError("Expected a Voice Lab run directory")
    if not report(folder):
        sys.exit("Incomplete or unverified field delivery. Inspect the local scores.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, wave.Error, subprocess.SubprocessError) as error:
        sys.exit(f"Voice Lab stopped: {error}")
