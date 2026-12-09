"""GUI viewer for the JTAG (USB-Blaster) PC stream.

Opens a window showing the 14x14 frame the FPGA captured, scaled up, plus
the ML result (digit/confidence). Each joystick-k1 submit on the board pops
a new frame into the window. Close the window or Ctrl+C to quit.

Usage (from repo root):
  python tools/pc_stream_gui.py
"""

import csv
import queue
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STP = Path(r"D:\Program\altera\13.0sp1\quartus\bin64\quartus_stp.exe")
sys.path.insert(0, str(ROOT / "tools"))
from fx2_pc_link import MIRROR_MARKER, RESULT_MARKER, MIRROR_WORDS, RESULT_WORDS, decode_packet  # noqa: E402

import tkinter as tk

CELL = 28          # px per 14x14 cell on screen
N = 14
WORDS = 132        # mirror(108) + result(12) + margin


def capture_once(out: Path) -> list:
    cmd = [str(STP), "-t", str(ROOT / "tools" / "pc_stream.tcl"), "read", str(out), str(WORDS)]
    res = subprocess.run(cmd, cwd=ROOT, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, text=True, timeout=600)
    if res.returncode != 0:
        raise RuntimeError(res.stdout[-800:])
    with open(out, newline="") as fh:
        return [int(r["word"], 16) for r in csv.DictReader(fh)]


def split_packets(words: list) -> list:
    packets, i = [], 0
    while i < len(words):
        w = words[i]
        if w == MIRROR_MARKER and i + MIRROR_WORDS <= len(words):
            packets.append(decode_packet(words[i:i + MIRROR_WORDS])); i += MIRROR_WORDS
        elif w == RESULT_MARKER and i + RESULT_WORDS <= len(words):
            packets.append(decode_packet(words[i:i + RESULT_WORDS])); i += RESULT_WORDS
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
            q.put({"type": "error", "msg": str(e)})


def main() -> int:
    root = tk.Tk()
    root.title("FPGA LCD -> PC (USB-Blaster JTAG stream)")
    canvas = tk.Canvas(root, width=N * CELL, height=N * CELL, bg="white",
                       highlightthickness=1, highlightbackground="#888")
    canvas.pack(padx=8, pady=8)
    info = tk.Label(root, text="waiting for a drawing... (draw on LCD, flick joystick k1)",
                    font=("Consolas", 12))
    info.pack(pady=(0, 8))
    result = tk.Label(root, text="", font=("Consolas", 28, "bold"), fg="#0a7")
    result.pack(pady=(0, 8))

    q: queue.Queue = queue.Queue()
    stop = threading.Event()
    t = threading.Thread(target=poller, args=(q, stop), daemon=True)
    t.start()

    seen = set()

    def draw_frame(pixels):
        canvas.delete("all")
        for r in range(N):
            for c in range(N):
                v = pixels[r * N + c]
                if v:
                    shade = 255 - min(v, 15) * 17
                    canvas.create_rectangle(c * CELL, r * CELL, (c + 1) * CELL, (r + 1) * CELL,
                                            fill=f"#{shade:02x}{shade:02x}{shade:02x}", outline="")

    def pump():
        try:
            while True:
                p = q.get_nowait()
                if p["type"] == "mirror":
                    sess = p["session"]
                    if sess in seen:
                        continue
                    seen.add(sess)
                    draw_frame(p["pixels"])
                    info.config(text=f"session 0x{sess:04X} - frame captured from FPGA")
                elif p["type"] == "result":
                    sess = p["session"]
                    if sess in seen and any(s == sess for s in seen):
                        pass
                    seen.add(sess)
                    acc = "OK" if p["accepted"] else "rejected"
                    result.config(text=f"digit = {p['digit']}   ({acc}, conf {p['confidence']}/255)")
                elif p["type"] == "error":
                    info.config(text="capture error (retrying): " + p["msg"][:80])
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
