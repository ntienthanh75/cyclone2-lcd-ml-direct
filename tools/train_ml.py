"""Train the 196->32->10 digit MLP and export FPGA MIFs.

Dataset: labeled mirror frames. Real captures from D:/fpga/live_*.csv are
labeled via LABELS below (file, session) -> digit; synthetic font digits for
all 10 classes plus jittered/thickened augmentations of the real frames.

Quantization matches ml_inference_scanpipe.sv integer datapath:
  hidden = max(0, (sum(pixel*w1) + (b1<<4)) >> 4)
  score  = (sum(hidden*w2) + (b2<<7)) >> 7
with w1i = round(W1*A), b1i = round(b1*A), w2i = round(W2*B), b2i = round(b2*B).
A,B are grid-searched so the integer model matches the float model best.

Usage: python tools/train_ml.py [--epochs 4000] [--out artifacts]
Backs up existing artifacts/*.mif to artifacts/backup-<ts>/ first.
"""
import argparse, csv, datetime, re, shutil
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
ART = ROOT / "artifacts"
sys_path = str(ROOT / "tools")
import sys
sys.path.insert(0, sys_path)
from eval_ml import FONT, load_mif, predict_int  # noqa: E402

# real captures: (csv filename, session) -> label
LABELS = {
    ("live_live5.csv", 1): 7,
    ("live_live7.csv", 4): 2,
}


def synth_frame(digit, thick=2, dx=0, dy=0):
    img = np.zeros((10, 7), dtype=np.float64)
    for r, row in enumerate(FONT[str(digit)]):
        for c, ch in enumerate(row):
            if ch == "1":
                img[r, c] = 1.0
    big = np.kron(img, np.ones((1, 2)))  # 10x14
    frame = np.zeros((14, 14))
    frame[2:12, :] = big
    if thick > 1:
        for _ in range(thick - 1):
            frame = np.maximum(frame, np.roll(frame, 1, 0))
            frame = np.maximum(frame, np.roll(frame, 1, 1))
    frame = np.roll(np.roll(frame, dy, 0), dx, 1)
    return (frame * 15).clip(0, 15)


def mirror_frames_from_csv(path):
    ws = [int(r["word"], 16) for r in csv.DictReader(open(path))]
    out = []
    i = 0
    while i + 108 <= len(ws):
        if ws[i] == 0x5AA5:
            sess = ws[i + 1]
            pix = []
            for k in range(3, 101):
                w = ws[i + k]
                pix.append(w & 0xF)
                pix.append((w >> 4) & 0xF)
            out.append((sess, np.array(pix[:196], dtype=np.float64)))
            i += 108
        else:
            i += 1
    return out


def real_txt_frames():
    """Real 14x14 mirror captures saved as D:/fpga/real_<label>_<n>.txt
    (196 hex nibbles, frame-index order, already upright -- NO rot90)."""
    out = []
    for f in sorted(Path("D:/fpga").glob("real_*.txt")):
        m = re.match(r"real_(\d+)_", f.name)
        if not m:
            continue
        px = [int(c, 16) for c in f.read_text().strip() if c in "0123456789ABCDEF"]
        if len(px) >= 196 and sum(px[:196]) > 20:
            out.append((np.array(px[:196], dtype=np.float64), int(m.group(1))))
    return out


def build_dataset():
    X, Y = [], []
    ddir = Path("D:/fpga")
    real = []
    for f in sorted(ddir.glob("live*.csv")):
        for sess, frame in mirror_frames_from_csv(f):
            if (f.name, sess) in LABELS and frame.sum() > 20:
                real.append((frame, LABELS[(f.name, sess)], True))
    real += [(f, l, False) for f, l in real_txt_frames()]
    for frame, label, do_rot in real:
        if do_rot:
            # old captures are in raw (transposed) orientation; rotate to upright
            frame = np.rot90(frame.reshape(14, 14), 1).flatten()
        g = frame.reshape(14, 14)
        # repeat real samples with strong augmentation: wide jitter + thickening,
        # so the model does not overfit to a single stroke placement
        for _ in range(3):
            X.append(frame / 15.0); Y.append(label)
            for dx in (-3, -2, -1, 0, 1, 2, 3):
                for dy in (-3, -2, -1, 0, 1, 2, 3):
                    f2 = np.roll(np.roll(g, dy, 0), dx, 1).flatten()
                    X.append(f2 / 15.0); Y.append(label)
            f3 = np.maximum(g, np.roll(g, 1, 0))
            f3 = np.maximum(f3, np.roll(f3, 1, 1))
            X.append(f3.flatten() / 15.0); Y.append(label)
            f4 = np.maximum(g, np.roll(g, 0, 1))
            f4 = np.maximum(f4, np.roll(f4, 0, 1))
            X.append(f4.flatten() / 15.0); Y.append(label)
    for d in range(10):
        for thick in (1, 2, 3):
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    X.append(synth_frame(d, thick, dx, dy).flatten() / 15.0)
                    Y.append(d)
    return np.array(X), np.array(Y)


def train(X, Y, epochs=4000, lr=0.05, seed=0):
    rng = np.random.default_rng(seed)
    W1 = rng.normal(0, 0.1, (196, 32)); b1 = np.zeros(32)
    W2 = rng.normal(0, 0.1, (32, 10)); b2 = np.zeros(10)
    Yh = np.eye(10)[Y]
    n = len(X)
    for ep in range(epochs):
        h = np.maximum(X @ W1 + b1, 0)
        s = h @ W2 + b2
        s -= s.max(1, keepdims=True)
        p = np.exp(s); p /= p.sum(1, keepdims=True)
        g = (p - Yh) / n
        gW2 = h.T @ g; gb2 = g.sum(0)
        gh = g @ W2.T
        gh[h <= 0] = 0
        gW1 = X.T @ gh; gb1 = gh.sum(0)
        W2 -= lr * gW2; b2 -= lr * gb2
        W1 -= lr * gW1; b1 -= lr * gb1
        if ep % 500 == 0:
            acc = ((h @ W2 + b2).argmax(1) == Y).mean()
            print(f"epoch {ep} float acc {acc:.3f}")
    return W1, b1, W2, b2


def export_mif(path, arr, width):
    depth = len(arr)
    mask = (1 << width) - 1
    with open(path, "w", newline="") as fh:
        fh.write(f"WIDTH={width};\nDEPTH={depth};\n")
        fh.write("ADDRESS_RADIX=UNS;\nDATA_RADIX=HEX;\nCONTENT BEGIN\n")
        for i, v in enumerate(arr):
            fh.write(f"{i} : {int(v) & mask:0{width // 4}X};\n")
        fh.write("END;\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--epochs", type=int, default=4000)
    ap.add_argument("--out", default=str(ART))
    a = ap.parse_args()
    X, Y = build_dataset()
    print(f"dataset: {len(X)} samples")
    W1, b1, W2, b2 = train(X, Y, a.epochs)
    acc = ((np.maximum(X @ W1 + b1, 0) @ W2 + b2).argmax(1) == Y).mean()
    print(f"final float acc {acc:.3f}")

    best = None
    for A in (102.093 * 16 / 15, 102.093, 64.0, 128.0):
        for B in (128.0, 102.093, 64.0, 256.0):
            w1i = np.clip(np.round(W1 * A), -128, 127).astype(np.int64).reshape(196 * 32)
            b1i = np.round(b1 * A).astype(np.int64)
            w2i = np.clip(np.round(W2 * B), -128, 127).astype(np.int64).reshape(32 * 10)
            b2i = np.round(b2 * B).astype(np.int64)
            ok = 0
            for x, y in zip(X, Y):
                d, _, _, _ = predict_int((x * 15).astype(np.int64), w1i.reshape(196, 32), b1i, w2i.reshape(32, 10), b2i)
                ok += d == y
            iacc = ok / len(X)
            if best is None or iacc > best[0]:
                best = (iacc, A, B, w1i, b1i, w2i, b2i)
            print(f"A={A:.1f} B={B:.1f} int acc {iacc:.3f}")
    iacc, A, B, w1i, b1i, w2i, b2i = best
    print(f"best: A={A:.1f} B={B:.1f} int acc {iacc:.3f}")

    out = Path(a.out)
    bak = out / f"backup-{datetime.datetime.now():%Y%m%d-%H%M%S}"
    bak.mkdir(exist_ok=True)
    for f in out.glob("*.mif"):
        shutil.copy(f, bak / f.name)
    export_mif(out / "weights_l1.mif", w1i, 8)
    export_mif(out / "weights_l2.mif", w2i, 8)
    export_mif(out / "bias_l1.mif", b1i, 32)
    export_mif(out / "bias_l2.mif", b2i, 32)
    print(f"wrote MIFs to {out} (backup in {bak.name})")


if __name__ == "__main__":
    main()
