"""GUI viewer for the JTAG (USB-Blaster) PC stream.

Opens a window showing the 14x14 frame the FPGA captured, scaled up, plus
the ML result (digit/confidence). Each joystick-k1 submit on the board pops
a new frame into the window. Close the window or Ctrl+C to quit.

Usage (from repo root):
  python tools/pc_stream_gui.py
"""

import csv
import datetime
import queue
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

LOG = Path("D:/fpga/pc_stream_gui.log")


def log(msg: str):
    try:
        with open(LOG, "a") as fh:
            fh.write(f"{datetime.datetime.now():%Y-%m-%d %H:%M:%S} {msg}\n")
    except Exception:
        pass

ROOT = Path(__file__).resolve().parents[1]
STP = Path(r"D:\Program\altera\13.0sp1\quartus\bin64\quartus_stp.exe")
sys.path.insert(0, str(ROOT / "tools"))
from fx2_pc_link import MIRROR_MARKER, RESULT_MARKER, MIRROR_WORDS, RESULT_WORDS, decode_packet  # noqa: E402
from eval_ml import load_model, predict_int  # noqa: E402

import tkinter as tk

N = 14
SCALE = 1.2
W_PX, H_PX = int(320 * SCALE), int(240 * SCALE)  # match LCD aspect 320x240
WORDS = 132        # mirror(108) + result(12) + margin


def capture_once(out: Path) -> list:
    cmd = [str(STP), "-t", str(ROOT / "tools" / "pc_stream.tcl"), "read", str(out), str(WORDS)]
    log("capture start")
    try:
        res = subprocess.run(cmd, cwd=ROOT, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        log("capture timeout")
        raise RuntimeError("quartus_stp timeout (device busy?)")
    if res.returncode != 0:
        log("capture failed: " + " | ".join(res.stdout[-400:].splitlines()))
        raise RuntimeError(res.stdout[-800:])
    with open(out, newline="") as fh:
        return [int(r["word"], 16) for r in csv.DictReader(fh)]


POINT_MARKER = 0x5150


def split_packets(words: list) -> list:
    packets, i = [], 0
    while i < len(words):
        w = words[i]
        if w == MIRROR_MARKER and i + MIRROR_WORDS <= len(words):
            packets.append(decode_packet(words[i:i + MIRROR_WORDS])); i += MIRROR_WORDS
        elif w == RESULT_MARKER and i + RESULT_WORDS <= len(words):
            packets.append(decode_packet(words[i:i + RESULT_WORDS])); i += RESULT_WORDS
        elif w == POINT_MARKER and i + 3 <= len(words):
            packets.append({"type": "point", "x": words[i + 1] & 0x1FF, "y": words[i + 2] & 0x1FF})
            i += 3
        else:
            i += 1
    return packets


def poller(q: queue.Queue, stop: threading.Event):
    tmp = Path(tempfile.gettempdir()) / "pc_stream_gui.csv"
    while not stop.is_set():
        try:
            words = capture_once(tmp)
            for p in split_packets(words):
                q.put(p)
        except Exception as e:  # keep the UI alive on transient JTAG errors
            log("poller error: " + repr(e))
            q.put({"type": "error", "msg": str(e)})


def main() -> int:
    root = tk.Tk()
    root.title("FPGA LCD -> PC (USB-Blaster JTAG stream)")
    live = tk.Canvas(root, width=W_PX, height=H_PX, bg="white",
                     highlightthickness=1, highlightbackground="#888")
    live.pack(padx=8, pady=8)
    tk.Label(root, text="LIVE stroke (raw touch points, 320x240)").pack()
    frame_cv = tk.Canvas(root, width=W_PX // 2, height=H_PX // 2, bg="white",
                         highlightthickness=1, highlightbackground="#888")
    frame_cv.pack(padx=8, pady=8)
    tk.Label(root, text="ML frame (14x14 downsample)").pack()
    canvas = frame_cv
    info = tk.Label(root, text="waiting for a drawing... (draw on LCD, flick joystick k1)",
                    font=("Consolas", 12))
    info.pack(pady=(0, 8))
    result = tk.Label(root, text="", font=("Consolas", 24, "bold"), fg="#0a7")
    result.pack(pady=(0, 2))
    pcpred = tk.Label(root, text="", font=("Consolas", 14), fg="#06c")
    pcpred.pack(pady=(0, 8))
    try:
        MODEL = load_model()
        log("model loaded")
    except Exception as e:
        MODEL = None
        log("model load failed: " + repr(e))

    q: queue.Queue = queue.Queue()
    stop = threading.Event()
    t = threading.Thread(target=poller, args=(q, stop), daemon=True)
    t.start()

    seen = set()

    def draw_frame(pixels):
        # render the 14x14 frame at the LCD's 320x240 aspect: cell k spans
        # the same pixel range as touch_frame_adapter's map_x/map_y thresholds
        canvas.delete("all")
        cw, ch = (W_PX // 2) / N, (H_PX // 2) / N
        for r in range(N):
            for c in range(N):
                v = pixels[r * N + c]
                if v:
                    shade = 255 - min(v, 15) * 17
                    canvas.create_rectangle(c * cw, r * ch, (c + 1) * cw, (r + 1) * ch,
                                            fill=f"#{shade:02x}{shade:02x}{shade:02x}", outline="")

    def draw_point(x, y):
        # same 5x5 mark the LCD writer draws per touch point
        s = SCALE
        live.create_rectangle(x * s - 2 * s, y * s - 2 * s, x * s + 3 * s, y * s + 3 * s,
                              fill="black", outline="")

    def pump():
        try:
            while True:
                p = q.get_nowait()
                if p["type"] == "point":
                    draw_point(p["x"], p["y"])
                elif p["type"] == "mirror":
                    sess = p["session"]
                    if sess in seen:
                        continue
                    seen.add(sess)
                    live.delete("all")  # new submit = fresh stroke on LCD too
                    draw_frame(p["pixels"])
                    info.config(text=f"session 0x{sess:04X} - frame captured from FPGA")
                    log(f"mirror session=0x{sess:04X} pixels={sum(1 for v in p['pixels'] if v)}")
                    fdir = Path("D:/fpga/gui_frames")
                    fdir.mkdir(exist_ok=True)
                    (fdir / f"s{sess:04X}.txt").write_text(
                        "".join(f"{v:X}" for v in p["pixels"]) + "\n")
                    if MODEL is not None:
                        w1, b1, w2, b2 = MODEL
                        d, conf, margin, _ = predict_int(p["pixels"], w1, b1, w2, b2)
                        pcpred.config(text=f"PC model: digit={d} conf={conf} margin={margin}")
                elif p["type"] == "result":
                    sess = p["session"]
                    if sess in seen and any(s == sess for s in seen):
                        pass
                    seen.add(sess)
                    acc = "OK" if p["accepted"] else "rejected"
                    result.config(text=f"digit = {p['digit']}   ({acc}, conf {p['confidence']}/255)")
                elif p["type"] == "error":
                    info.config(text="capture error (retrying): " + p["msg"][:80])
                    log("UI error shown: " + p["msg"][:200])
        except queue.Empty:
            pass
        root.after(100, pump)

    root.after(100, pump)
    root.protocol("WM_DELETE_WINDOW", lambda: (stop.set(), root.destroy()))
    root.mainloop()
    stop.set()
    return 0


if __name__ == "__main__":
    sys.exit(main())
