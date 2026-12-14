"""Full-featured PC UI for the FPGA LCD->PC JTAG stream.

Panels:
  - LIVE stroke canvas (320x240): raw touch points streamed from the FPGA,
    drawn as 5x5 marks exactly like the LCD writer
  - ML frame canvas (14x14 downsample) + result line (FPGA + PC model)
  - session history with per-sample labels -> dataset for retraining
  - log viewer (tails D:/fpga/pc_stream_gui.log)

Buttons:
  Reprogram FPGA : run quartus_pgm on the current SOF (needed after power cycle)
  Soft Reset     : write 0xFFFF to the STRM source port (clears shutdown_latched)
  Clear          : clear both canvases
  Quit

Usage (from repo root):  python tools/pc_stream_gui.py
"""

import csv
import datetime
import os
import queue
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STP = Path(r"D:\Program\altera\13.0sp1\quartus\bin64\quartus_stp.exe")
PGM = Path(r"D:\Program\altera\13.0sp1\quartus\bin64\quartus_pgm.exe")
SOF = ROOT / "rtl" / "output_files_hw" / "cyclone2_lcd_ml_hw.sof"
LOG = Path("D:/fpga/pc_stream_gui.log")
DATASET = Path("D:/fpga/dataset")
sys.path.insert(0, str(ROOT / "tools"))
from fx2_pc_link import MIRROR_MARKER, RESULT_MARKER, MIRROR_WORDS, RESULT_WORDS, decode_packet  # noqa: E402
from eval_ml import load_model, predict_int  # noqa: E402

import tkinter as tk
from tkinter import ttk, scrolledtext

N = 14
SCALE = 1.2
W_PX, H_PX = int(320 * SCALE), int(240 * SCALE)
WORDS = 320  # one capture batch covers a full PKT_BIG frame (2x156 words)
POINT_MARKER = 0x5150
BIG_MARKER = 0x5B5B
BIG_WORDS = 156   # 0x5B5B, session, chunk, 152 pixel words, 0xB5B5 (80x60 1-bit frame, 2 chunks)


def downsample_1414(bitmap) -> list:
    """Area-average a 320x240 binary bitmap to 14x14 (matches adapter cell grid)."""
    import numpy as np
    img = np.asarray(bitmap, dtype=np.float64).reshape(240, 320)
    out = []
    for r in range(14):
        y0, y1 = int(r * 240 / 14), int((r + 1) * 240 / 14)
        for c in range(14):
            x0, x1 = int(c * 320 / 14), int((c + 1) * 320 / 14)
            out.append(int(round(img[y0:y1, x0:x1].mean() * 15)))
    return out


def log(msg: str):
    try:
        LOG.parent.mkdir(exist_ok=True)
        with open(LOG, "a") as fh:
            fh.write(f"{datetime.datetime.now():%Y-%m-%d %H:%M:%S} {msg}\n")
    except Exception:
        pass


def capture_once(out: Path) -> list:
    """Read up to WORDS words from the STRM probe.

    quartus_stp blocks until WORDS words are sampled, so an idle link hits the
    subprocess timeout -- that is benign (link alive, no new data). The TCL
    exports the CSV only when acquisition completes, so on timeout we parse
    the CSV only if it was freshly written during this call.
    """
    if out.exists():
        out.unlink()
    cmd = [str(STP), "-t", str(ROOT / "tools" / "pc_stream.tcl"), "read", str(out), str(WORDS)]
    try:
        res = subprocess.run(cmd, cwd=ROOT, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, timeout=90)
    except subprocess.TimeoutExpired:
        if out.exists():
            try:
                with open(out, newline="") as fh:
                    return [(int(r["seq"]), int(r["word"], 16)) for r in csv.DictReader(fh)]
            except Exception:
                pass
        return []
    if res.returncode != 0:
        log("capture failed: " + " | ".join(res.stdout[-300:].splitlines()))
        raise RuntimeError(res.stdout[-300:] or "quartus_stp failed")
    with open(out, newline="") as fh:
        return [(int(r["seq"]), int(r["word"], 16)) for r in csv.DictReader(fh)]


def write_source(value: int):
    cmd = [str(STP), "-t", str(ROOT / "tools" / "pc_stream.tcl"), "write", str(value)]
    res = subprocess.run(cmd, cwd=ROOT, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, text=True, timeout=60)
    log(f"write_source 0x{value:04X} rc={res.returncode}")
    return res.returncode == 0


def reprogram() -> str:
    cmd = [str(PGM), "-c", "USB-Blaster [USB-0]", "-m", "jtag", "-o", f"p;{SOF}"]
    res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         text=True, timeout=180)
    ok = res.returncode == 0
    log(f"reprogram rc={res.returncode}")
    return ("OK" if ok else "FAIL: " + " | ".join(res.stdout[-300:].splitlines()))


def split_packets(words: list) -> list:
    packets, i = [], 0
    while i < len(words):
        w = words[i]
        if w == MIRROR_MARKER:
            if i + MIRROR_WORDS > len(words): break
            packets.append(decode_packet(words[i:i + MIRROR_WORDS])); i += MIRROR_WORDS
        elif w == RESULT_MARKER:
            if i + RESULT_WORDS > len(words): break
            packets.append(decode_packet(words[i:i + RESULT_WORDS])); i += RESULT_WORDS
        elif w == POINT_MARKER:
            if i + 3 > len(words): break
            packets.append({"type": "point", "x": words[i + 1] & 0x1FF, "y": words[i + 2] & 0x1FF})
            i += 3
        elif w == 0x4A4A:
            if i + 2 > len(words): break
            packets.append({"type": "joy", "ch": words[i + 1] & 0x3, "pressed": (words[i + 1] >> 2) & 1})
            i += 2
        elif w == BIG_MARKER:
            if i + BIG_WORDS > len(words): break
            packets.append({"type": "big", "session": words[i + 1], "chunk": (words[i + 2] >> 6) & 0x3,
                            "words": words[i + 3:i + BIG_WORDS - 1]}); i += BIG_WORDS
        else:
            i += 1
    return packets


def poller(q: queue.Queue, stop: threading.Event):
    import itertools
    tmpgen = (Path(tempfile.gettempdir()) / f"pc_stream_gui_{os.getpid()}_{n}.csv"
              for n in itertools.count())
    buf = []  # rolling buffer: packets may straddle capture boundaries
    stuck = 0  # polls with no parse progress while head marker is incomplete
    last_seq = -1
    while not stop.is_set():
        try:
            words = capture_once(next(tmpgen))
            if not words:
                # idle link (timeout, no new words): if the head marker is stuck
                # incomplete for many idle polls, the send was aborted -> drop it
                if buf and buf[0] in (MIRROR_MARKER, RESULT_MARKER, POINT_MARKER, 0x4A4A, BIG_MARKER):
                    stuck += 1
                    if stuck > 200:
                        log("poller: dropping stuck marker 0x%04X" % buf[0])
                        buf = buf[1:]
                        stuck = 0
                continue
            stuck = 0  # words are flowing; a partial packet at head may still complete
            if last_seq >= 0 and words[0][0] < last_seq:
                # FPGA was reset (soft reset / reprogram): seq restarted, any
                # buffered partial packet is stale -> drop the whole buffer
                log("poller: seq wrapped (%d -> %d), flushing buffer" % (last_seq, words[0][0]))
                buf = []
            last_seq = words[-1][0]
            buf += [w for _, w in words]
            packets = []
            i = 0
            while i < len(buf):
                w = buf[i]
                if w == MIRROR_MARKER:
                    if i + MIRROR_WORDS > len(buf): break  # wait for more words
                    packets.append(decode_packet(buf[i:i + MIRROR_WORDS])); i += MIRROR_WORDS
                elif w == RESULT_MARKER:
                    if i + RESULT_WORDS > len(buf): break
                    packets.append(decode_packet(buf[i:i + RESULT_WORDS])); i += RESULT_WORDS
                elif w == POINT_MARKER:
                    if i + 3 > len(buf): break
                    packets.append({"type": "point", "x": buf[i + 1] & 0x1FF, "y": buf[i + 2] & 0x1FF}); i += 3
                elif w == 0x4A4A:
                    if i + 2 > len(buf): break
                    packets.append({"type": "joy", "ch": buf[i + 1] & 0x3, "pressed": (buf[i + 1] >> 2) & 1}); i += 2
                elif w == BIG_MARKER:
                    if i + BIG_WORDS > len(buf): break
                    packets.append({"type": "big", "session": buf[i + 1], "chunk": (buf[i + 2] >> 6) & 0x3,
                                    "words": buf[i + 3:i + BIG_WORDS - 1]}); i += BIG_WORDS
                else:
                    i += 1
            buf = buf[i:]
            for p in packets:
                if p["type"] == "point":
                    if p["x"] or p["y"]:  # drop (0,0) garbage samples
                        log(f"RX point  x={p['x']} y={p['y']}")
                    p["drawn"] = True  # GUI applies its own deadband before drawing
                elif p["type"] == "mirror":
                    log(f"RX mirror session=0x{p['session']:04X} cells={sum(1 for v in p['pixels'] if v)}")
                elif p["type"] == "result":
                    log(f"RX result session=0x{p['session']:04X} digit={p['digit']} conf={p['confidence']} margin={p['margin']} accepted={p['accepted']}")
                elif p["type"] == "joy":
                    log(f"RX joy k{p['ch']+1} {'pressed' if p['pressed'] else 'released'}")
                q.put(p)
        except Exception as e:
            log("poller error: " + repr(e))
            q.put({"type": "error", "msg": str(e)})


def main() -> int:
    root = tk.Tk()
    root.title("FPGA LCD -> PC (USB-Blaster JTAG stream)")
    try:
        MODEL = load_model()
        log("model loaded")
    except Exception as e:
        MODEL = None
        log("model load failed: " + repr(e))

    top = tk.Frame(root); top.pack()
    live = tk.Canvas(top, width=W_PX, height=H_PX, bg="white",
                     highlightthickness=1, highlightbackground="#888")
    live.pack(side=tk.LEFT, padx=6, pady=6)
    tk.Label(top, text=f"LCD frame 80x60 raw (320x240 / 4x4), canvas {W_PX}x{H_PX}px").pack()
    right = tk.Frame(top); right.pack(side=tk.LEFT)
    frame_cv = tk.Canvas(right, width=W_PX // 2, height=H_PX // 2, bg="white",
                         highlightthickness=1, highlightbackground="#888")
    frame_cv.pack(padx=6, pady=6)
    tk.Label(right, text="ML frame 14x14 (196->32->10 input), canvas %dx%d" % (W_PX // 2, H_PX // 2)).pack()
    result = tk.Label(right, text="", font=("Consolas", 22, "bold"), fg="#0a7")
    result.pack()
    pcpred = tk.Label(right, text="", font=("Consolas", 13), fg="#06c")
    pcpred.pack()

    btns = tk.Frame(root); btns.pack(fill=tk.X)
    tk.Label(root, text="waiting for drawing... (draw on LCD, flick joystick k1 to submit)",
             font=("Consolas", 11)).pack()
    state = {"seen_mirror": set(), "seen_result": set(), "last_sess": None, "bmp": [[0] * 320 for _ in range(240)]}

    hist = ttk.Treeview(root, columns=("sess", "pred", "conf", "margin", "true", "ok"), height=6)
    for c, w in (("sess", 60), ("pred", 40), ("conf", 50), ("margin", 60), ("true", 50), ("ok", 40)):
        hist.heading(c, text=c); hist.column(c, width=w)
    hist.pack(fill=tk.X, padx=6)
    lbl = tk.Frame(root); lbl.pack(fill=tk.X, padx=6)
    tk.Label(lbl, text="true digit:").pack(side=tk.LEFT)
    true_ent = tk.Entry(lbl, width=3); true_ent.pack(side=tk.LEFT)
    acc_lbl = tk.Label(lbl, text="accuracy: -"); acc_lbl.pack(side=tk.LEFT, padx=12)

    logbox = scrolledtext.ScrolledText(root, height=10, font=("Consolas", 9))
    logbox.pack(fill=tk.BOTH, expand=True, padx=6, pady=4)

    def do_reprogram():
        log("TX cmd: reprogram FPGA (quartus_pgm SOF)")
        r = reprogram()
        logbox.insert(tk.END, f"reprogram: {r}\n"); logbox.see(tk.END)

    def do_soft_reset():
        log("TX cmd: soft reset = write 0xFFFF to STRM source port")
        ok = write_source(0xFFFF)
        logbox.insert(tk.END, f"soft reset (write 0xFFFF): {'OK' if ok else 'FAIL'}\n")
        logbox.see(tk.END)

    def do_clear():
        live.delete("all"); frame_cv.delete("all")
        state["bmp"] = [[0] * 320 for _ in range(240)]
        state["last_drawn"] = (-99, -99)

    def do_label():
        t = true_ent.get().strip()
        if t.isdigit() and state["last_sess"] is not None:
            sess = state["last_sess"]
            fdir = Path("D:/fpga/gui_frames")
            src = fdir / f"s{sess:04X}.txt"
            if src.exists():
                DATASET.mkdir(exist_ok=True)
                dst = DATASET / f"{t}_s{sess:04X}.txt"
                dst.write_text(src.read_text())
                full = fdir / f"full{sess:04X}.txt"
                if full.exists():
                    (DATASET / f"{t}_full{sess:04X}.txt").write_text(full.read_text())
                log(f"labeled session {sess} as {t} -> {dst}")
                hist.item(str(sess), values=(f"0x{sess:04X}", hist.item(str(sess), 'values')[1],
                                             *hist.item(str(sess), 'values')[2:4], t,
                                             "" if hist.item(str(sess), 'values')[1] == t else "X"))
                n = sum(1 for i in hist.get_children() if i and hist.item(i, 'values')[4] != "")
                if n:
                    ok = sum(1 for i in hist.get_children()
                             if hist.item(i, 'values')[4] and hist.item(i, 'values')[1] == hist.item(i, 'values')[4])
                    acc_lbl.config(text=f"accuracy: {ok}/{n}")

    tk.Button(btns, text="Reprogram FPGA", command=do_reprogram).pack(side=tk.LEFT, padx=4, pady=4)
    tk.Button(btns, text="Soft Reset (JTAG)", command=do_soft_reset).pack(side=tk.LEFT, padx=4)
    tk.Button(btns, text="Clear", command=do_clear).pack(side=tk.LEFT, padx=4)
    tk.Button(btns, text="Label sample", command=do_label).pack(side=tk.LEFT, padx=4)
    tk.Button(btns, text="Quit", command=root.destroy).pack(side=tk.RIGHT, padx=4)

    q: queue.Queue = queue.Queue()
    stop = threading.Event()
    threading.Thread(target=poller, args=(q, stop), daemon=True).start()

    def draw_frame(pixels):
        frame_cv.delete("all")
        cw, ch = (W_PX // 2) / N, (H_PX // 2) / N
        for r in range(N):
            for c in range(N):
                v = pixels[r * N + c]
                if v:
                    shade = 255 - min(v, 15) * 17
                    frame_cv.create_rectangle(c * cw, r * ch, (c + 1) * cw, (r + 1) * ch,
                                              fill=f"#{shade:02x}{shade:02x}{shade:02x}", outline="")

    def pump():
        try:
            while True:
                p = q.get_nowait()
                t = p["type"]
                if t == "point":
                    if not (p["x"] or p["y"]):
                        continue  # drop (0,0) garbage samples
                    lx, ly = state.get("last_drawn", (-99, -99))
                    if abs(p["x"] - lx) + abs(p["y"] - ly) <= 2:
                        continue  # resting-pen jitter deadband
                    state["last_drawn"] = (p["x"], p["y"])
                    s = SCALE
                    live.create_rectangle(p["x"] * s - 2 * s, p["y"] * s - 2 * s,
                                          p["x"] * s + 3 * s, p["y"] * s + 3 * s,
                                          fill="black", outline="")
                    x, y = p["x"], p["y"]
                    if 0 <= x < 320 and 0 <= y < 240:
                        for dy in range(-2, 3):
                            for dx in range(-2, 3):
                                if 0 <= x + dx < 320 and 0 <= y + dy < 240:
                                    state["bmp"][y + dy][x + dx] = 1
                elif t == "mirror":
                    sess = p["session"]
                    if state["last_sess"] is not None and sess <= state["last_sess"]:
                        # FPGA rebooted (reprogram/soft reset): session seq restarted
                        state["seen_mirror"].clear(); state["seen_result"].clear()
                        state.setdefault("big_chunks", {}).clear()
                    if sess in state["seen_mirror"]:
                        continue
                    state["seen_mirror"].add(sess)
                    state["last_sess"] = sess
                    draw_frame(p["pixels"])
                    fdir = Path("D:/fpga/gui_frames"); fdir.mkdir(exist_ok=True)
                    (fdir / f"s{sess:04X}.txt").write_text("".join(f"{v:X}" for v in p["pixels"]) + "\n")
                    # PC model cross-check: run the same MIFs on this exact mirror
                    # frame (the frame the FPGA ML core consumed) -> must match FPGA
                    if MODEL is not None:
                        w1, b1, w2, b2 = MODEL
                        d, c, m, _ = predict_int(p["pixels"], w1, b1, w2, b2)
                        pcpred.config(text=f"PC model: digit={d} conf={c} margin={m}")
                    # full-res live stroke collected from point packets (kept after submit)
                    (fdir / f"full{sess:04X}.txt").write_text(
                        "".join(f"{v:X}" for row in state["bmp"] for v in row) + "\n")
                    log(f"mirror session=0x{sess:04X} cells={sum(1 for v in p['pixels'] if v)}")
                elif t == "result":
                    sess = p["session"]
                    if state["last_sess"] is not None and sess <= state["last_sess"]:
                        state["seen_mirror"].clear(); state["seen_result"].clear()
                        state.setdefault("big_chunks", {}).clear()
                    if sess in state["seen_result"]:
                        continue
                    state["seen_result"].add(sess)
                    state["last_sess"] = sess
                    acc = "OK" if p["accepted"] else "rejected"
                    result.config(text=f"FPGA: digit={p['digit']} ({acc}, conf {p['confidence']})")
                    if hist.exists(str(sess)):
                        hist.delete(str(sess))
                    hist.insert("", tk.END, iid=str(sess),
                                values=(f"0x{sess:04X}", p["digit"], p["confidence"], p["margin"], "", ""))
                elif t == "big":
                    sess = p["session"]
                    # order-independent assembly: chunks may arrive 0->1 or 1->0
                    # (big_chunk can be left at 1 by an interrupted previous send);
                    # only a chunk 0 AFTER a completed 2-chunk frame restarts it
                    bc = state.setdefault("big_chunks", {})
                    chunks = bc.setdefault(sess, {})
                    if p["chunk"] == 0 and len(chunks) >= 2:
                        chunks = {}
                        bc[sess] = chunks
                    chunks[p["chunk"]] = p["words"]
                    if set(chunks.keys()) == {0, 1}:  # both 80x60 chunks received -> assemble and draw
                        bits = []
                        for ch in (0, 1):
                            for wd in chunks[ch]:
                                for b in range(16):
                                    bits.append((wd >> b) & 1)
                        bits = bits[:4800]
                        fdir = Path("D:/fpga/gui_frames"); fdir.mkdir(exist_ok=True)
                        (fdir / f"big{sess:04X}.txt").write_text("".join(map(str, bits)) + "\n")
                        # 80x60 raw LCD frame on the big canvas. Storage bit i = r*60+c
                        # (r = 79-(x>>2), c = y>>2). Empirically (main-stroke IoU 0.53
                        # vs 0.31 on big0003) the big frame's column is mirrored vs the
                        # 14x14 mirror canvas, so draw at x = 59-c to match the small
                        # canvas and the physical LCD. Display-only flip: dumps and the
                        # PC-filter mapping below still use raw storage orientation.
                        # Speck filter: keep the largest connected component plus any
                        # component whose bbox is within 10 cells of it (intentional
                        # tap dots near the digit); drop isolated specks far away /
                        # at the LCD edge (resting-pen blob) so the canvas shows the
                        # drawn figure, not extra edge dots. The RTL pending latch
                        # ensures tap points are present in big_ram.
                        comps = []
                        seen = [False] * 4800
                        for i0 in range(4800):
                            if bits[i0] and not seen[i0]:
                                stack = [i0]; seen[i0] = True; comp = []
                                while stack:
                                    j = stack.pop(); comp.append(j)
                                    rj, cj = divmod(j, 60)
                                    for dr in (-1, 0, 1):
                                        for dc in (-1, 0, 1):
                                            rr, cc = rj + dr, cj + dc
                                            if 0 <= rr < 80 and 0 <= cc < 60:
                                                k = rr * 60 + cc
                                                if bits[k] and not seen[k]:
                                                    seen[k] = True; stack.append(k)
                                comps.append(comp)
                        comps.sort(key=len, reverse=True)
                        keep = set()
                        if comps:
                            main = comps[0]
                            keep.update(main)
                            rs = [j // 60 for j in main]; cs = [j % 60 for j in main]
                            r0, r1, c0, c1 = min(rs), max(rs), min(cs), max(cs)
                            for comp in comps[1:]:
                                rs = [j // 60 for j in comp]; cs = [j % 60 for j in comp]
                                if (min(rs) <= r1 + 10 and max(rs) >= r0 - 10 and
                                        min(cs) <= c1 + 10 and max(cs) >= c0 - 10):
                                    keep.update(comp)
                        s = min(W_PX / 60, H_PX / 80)
                        ox, oy = (W_PX - 60 * s) / 2, (H_PX - 80 * s) / 2
                        for r in range(80):
                            row = bits[r * 60:(r + 1) * 60]
                            for c in range(60):
                                if row[c] and (r * 60 + c) in keep:
                                    live.create_rectangle(ox + (59 - c) * s, oy + r * s,
                                                          ox + (60 - c) * s, oy + (r + 1) * s,
                                                          fill="black", outline="")
                        # PC-side filter: big 80x60 frame -> 14x14 in FPGA cell order
                        # (cell = (13-mx)*14+my; big row R ~ x=(79-R)*4, col C ~ y=C*4)
                        pc = [0] * 196
                        for r in range(80):
                            for c in range(60):
                                if bits[r * 60 + c]:
                                    x = (79 - r) * 4 + 2  # big row R = 79-(x>>2)
                                    y = c * 4 + 2
                                    mx = min(13, x * 14 // 320)
                                    my = min(13, y * 14 // 240)
                                    pc[(13 - mx) * 14 + my] = 15
                        (fdir / f"pc{sess:04X}.txt").write_text("".join(f"{v:X}" for v in pc) + "\n")
                        if MODEL is not None:
                            w1, b1, w2, b2 = MODEL
                            d, cf, m, _ = predict_int(pc, w1, b1, w2, b2)
                            log(f"PC-filter(80x60) session=0x{sess:04X} cells={sum(1 for v in pc if v)} pred={d} conf={cf}")
                            # authoritative PC cross-check: run the same MIFs on the
                            # 14x14 mirror (the exact frame the FPGA ML core consumed)
                            sf = fdir / f"s{sess:04X}.txt"
                            if sf.exists():
                                fr = [int(c, 16) for c in sf.read_text().strip()]
                                d2, c2, m2, _ = predict_int(fr, w1, b1, w2, b2)
                                pcpred.config(text=f"PC model: digit={d2} conf={c2} margin={m2}")
                        log(f"RX big frame session=0x{sess:04X} cells={sum(bits)}")
                elif t == "joy":
                    logbox.insert(tk.END, "joystick k%d %s\n" % (p["ch"] + 1, "pressed" if p["pressed"] else "released"))
                    logbox.see(tk.END)
                    if p["pressed"] and p["ch"] in (1, 2):  # k2/k3 clear the LCD -> sync GUI
                        live.delete("all"); frame_cv.delete("all")
                        state["bmp"] = [[0] * 320 for _ in range(240)]
                        state["last_drawn"] = (-99, -99)
                elif t == "error":
                    logbox.insert(tk.END, "capture error (retrying): " + p["msg"][:100] + "\n")
                    logbox.see(tk.END)
        except queue.Empty:
            pass
        except Exception as e:
            import traceback
            log("PUMP ERROR: " + traceback.format_exc())
        root.after(100, pump)

    def logpump():
        try:
            if LOG.exists():
                lines = LOG.read_text().splitlines()[-6:]
                logbox.delete("1.0", tk.END)
                logbox.insert(tk.END, "\n".join(lines) + "\n")
        except Exception:
            pass
        root.after(1000, logpump)

    root.after(100, pump)
    root.after(1000, logpump)
    root.mainloop()
    stop.set()
    return 0


if __name__ == "__main__":
    sys.exit(main())
