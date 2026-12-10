"""Evaluate the FPGA MLP (artifacts/*.mif) in exact integer emulation.

Emulates ml_inference_scanpipe.sv: 196 -> 32 (ReLU) -> 10 (argmax).
Input pixels are uint4 (0..15). Quantization per RTL comments:
  w_int = round(w_float * 102.093); b_int = round(b_float * 102.093)
  h = max(0, (sum(pixel*w1) + (b1<<4)) >> 4)
  s = (sum(h*w2) + (b2<<7)) >> 7
Renders synthetic 14x14 digits 0-9 with a 7x10 font, prints predictions.
"""
import sys
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
ART = ROOT / "artifacts"
S = 102.093
INPUT_SHIFT = 4
WEIGHT_SHIFT = 7


def load_mif(path):
    txt = path.read_text()
    body = txt.split("CONTENT BEGIN")[1].split("END;")[0]
    vals = {}
    for line in body.strip().splitlines():
        line = line.strip()
        if not line:
            continue
        addr, v = line.split(":")
        vals[int(addr.strip())] = int(v.strip().rstrip(";"), 16)
    depth = int([l for l in txt.splitlines() if l.startswith("DEPTH")][0].split("=")[1].rstrip(";"))
    width = int([l for l in txt.splitlines() if l.startswith("WIDTH")][0].split("=")[1].rstrip(";"))
    arr = np.zeros(depth, dtype=np.int64)
    for a, v in vals.items():
        if v >= 1 << (width - 1):
            v -= 1 << width
        arr[a] = v
    return arr


def load_model():
    w1 = load_mif(ART / "weights_l1.mif").reshape(196, 32)
    w2 = load_mif(ART / "weights_l2.mif").reshape(32, 10)
    b1 = load_mif(ART / "bias_l1.mif")[:32]
    b2 = load_mif(ART / "bias_l2.mif")[:10]
    return w1, b1, w2, b2


def predict_int(pixels, w1, b1, w2, b2):
    x = np.asarray(pixels, dtype=np.int64).reshape(196)
    acc = (x @ w1) + (b1.astype(np.int64) << INPUT_SHIFT)
    h = np.maximum(acc >> INPUT_SHIFT, 0)
    acc2 = (h @ w2) + (b2.astype(np.int64) << WEIGHT_SHIFT)
    s = acc2 >> WEIGHT_SHIFT
    digit = int(np.argmax(s))
    order = np.argsort(s)[::-1]
    margin = int(s[order[0]] - s[order[1]])
    conf = int(np.clip(s[order[0]], 0, 255))
    return digit, conf, margin, s


FONT = {  # 7x10 bitmaps, 1 = ink
    "0": ["0111110", "1000001", "1000011", "1000101", "1001001", "1010001", "1100001", "1000001", "1000001", "0111110"],
    "1": ["0001000", "0011000", "0001000", "0001000", "0001000", "0001000", "0001000", "0001000", "0001000", "0011100"],
    "2": ["0111110", "1000001", "0000001", "0000010", "0000100", "0001000", "0010000", "0100000", "1000001", "1111111"],
    "3": ["1111110", "0000001", "0000001", "0000001", "0111110", "0000001", "0000001", "0000001", "0000001", "1111110"],
    "4": ["0000010", "0000110", "0001010", "0010010", "0100010", "1000010", "1111111", "0000010", "0000010", "0000010"],
    "5": ["1111111", "1000000", "1000000", "1111110", "0000001", "0000001", "0000001", "0000001", "1000001", "0111110"],
    "6": ["0011110", "0100000", "1000000", "1000000", "1111110", "1000001", "1000001", "1000001", "1000001", "0111110"],
    "7": ["1111111", "0000001", "0000010", "0000100", "0001000", "0001000", "0010000", "0010000", "0010000", "0010000"],
    "8": ["0111110", "1000001", "1000001", "1000001", "0111110", "1000001", "1000001", "1000001", "1000001", "0111110"],
    "9": ["0111110", "1000001", "1000001", "1000001", "0111111", "0000001", "0000001", "0000010", "0000100", "0111000"],
}


def synth(digit, thick=1):
    f = FONT[str(digit)]
    img = np.zeros((10, 7), dtype=np.int64)
    for r, row in enumerate(f):
        for c, ch in enumerate(row):
            if ch == "1":
                img[r, c] = 1
    # scale 7x10 -> 10x14 (2x horizontal), place vertically centered in 14x14
    big = np.kron(img, np.ones((1, 2), dtype=np.int64))
    frame = np.zeros((14, 14), dtype=np.int64)
    frame[2:12, :] = big
    if thick > 1:
        for _ in range(thick - 1):
            frame = np.maximum(frame, np.roll(frame, 1, 0))
            frame = np.maximum(frame, np.roll(frame, 1, 1))
    return (frame * 15).flatten()


def main():
    w1, b1, w2, b2 = load_model()
    print("synthetic font digits, current FPGA weights:")
    ok = 0
    for d in range(10):
        px = synth(d, thick=2)
        digit, conf, margin, s = predict_int(px, w1, b1, w2, b2)
        mark = "OK " if digit == d else "BAD"
        ok += digit == d
        print(f"  true={d} pred={digit} conf={conf} margin={margin} {mark}")
    print(f"synthetic accuracy: {ok}/10")

    # real captured frames, if present: D:/fpga/live_*.csv (label from filename)
    import csv
    ddir = Path("D:/fpga")
    if ddir.exists():
        print("\ncaptured frames (label = filename suffix):")
        for f in sorted(ddir.glob("live*.csv")):
            try:
                ws = [int(r["word"], 16) for r in csv.DictReader(open(f))]
            except Exception:
                continue
            i = 0
            while i + 108 <= len(ws):
                if ws[i] == 0x5AA5:
                    sess = ws[i + 1]
                    pix = []
                    for k in range(3, 101):
                        w = ws[i + k]
                        pix.append(w & 0xF)
                        pix.append((w >> 4) & 0xF)
                    # mirror layout: 98 pixel words -> 196 nibbles (lo,hi)
                    frame = pix[:196]
                    if any(frame):
                        digit, conf, margin, _ = predict_int(frame, w1, b1, w2, b2)
                        print(f"  {f.name} session=0x{sess:04X} pred={digit} conf={conf} margin={margin}")
                    i += 108
                else:
                    i += 1


if __name__ == "__main__":
    main()
