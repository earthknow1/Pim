"""Exercise the signed MLX helper using the synthetic Kanya samples in the evaluation."""
import array
import pathlib
import struct
import subprocess
import sys
import wave


def packet(samples):
    return struct.pack("<I", len(samples)) + samples.tobytes()


def clip(path):
    with wave.open(str(path)) as reader:
        assert (reader.getsampwidth(), reader.getframerate(), reader.getnchannels()) == (2, 16000, 1)
        samples = array.array("h", reader.readframes(reader.getnframes()))
    return packet(array.array("f", (sample / 32768 for sample in samples)))


helper = pathlib.Path(sys.argv[1])
root = pathlib.Path(sys.argv[2])
result = subprocess.run(
    [helper, root / "hf"],
    input=clip(root / "trim1.wav"),
    capture_output=True,
    timeout=60,
    check=True,
)
assert result.stdout[:4] == b"PIM1"
size, = struct.unpack_from("<I", result.stdout, 4)
text = result.stdout[8:].decode()
assert len(result.stdout) == 8 + size
assert text == "รบกวนเช็ก API เวอร์ชัน 2.3 แล้วส่งไฟล์ PDF ให้ทีมทางอีเมลก่อน 5 โมงเย็นครับ", text
print("Lomasub MLX INT8 synthetic speech matched.")
