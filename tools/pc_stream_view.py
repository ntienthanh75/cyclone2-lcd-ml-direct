"""Live viewer for the JTAG (USB-Blaster) PC stream: repeatedly captures
mirror+result packets from the STRM probe and renders the 14x14 frame.

Usage:
  python tools/pc_stream_view.py [--png PREFIX] [--once]
    default: loop until Ctrl+C, print each new session's frame as ASCII
             and save <prefix>-s<session>.png
    --once:  capture once and exit (like pc_stream_capture --words 120)
"""

import argparse
import csv
import datetime
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STP = Path(r"D:\Program\altera\13.0sp1\quartus\bin64\quartus_stp.exe")
sys.path.insert(0, str(ROOT / "tools"))
from fx2_pc_link import (  # noqa: E402
    MIRROR_MARKER, RESULT_MARKER, MIRROR_WORDS, RESULT_WORDS,
    decode_packet, ProtocolError,
)

RAMP = " .:-=+*#%@"


def capture_once(words: int, out: Path) -> list:
    cmd = [str(STP), "-t", str(ROOT / "tools" / "pc_stream.tcl"), "read", str(out), str(words)]
    res = subprocess.run(cmd, cwd=ROOT, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, text=True, timeout=600)
    if res.returncode != 0:
        raise RuntimeError(f"quartus_stp failed:\n{res.stdout[-1500:]}")
    ws = []
    with open(out, newline="") as fh:
        for row in csv.DictReader(fh):
            ws.append(int(row["word"], 16))
    return ws


def split_packets(words: list):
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


def render_frame(pixels) -> str:
    # pixels: 196 nibbles, row-major 14x14
    lines = []
    for r in range(14):
        row = "".join(RAMP[min(p, len(RAMP) - 1)] * 2 for p in pixels[r * 14:(r + 1) * 14])
        lines.append(row)
    return "\n".join(lines)


def save_png(pixels, path: Path):
    # minimal 8-bit grayscale PNG, no external deps
    import struct, zlib
    w = h = 14 * 16
    raw = bytearray()
    for r in range(h):
        raw.append(0)
        for c in range(w):
            p = pixels[(r // 16) * 14 + (c // 16)]
            v = 255 - min(p, 15) * 17
            raw.append(v)
    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    png = (b"\x89PNG\r\n\x1a\n"
           + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 0, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(bytes(raw)))
           + chunk(b"IEND", b""))
    path.write_bytes(png)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--png", default="artifacts/view")
    ap.add_argument("--once", action="store_true")
    a = ap.parse_args()
    tmp = Path(tempfile.gettempdir()) / "pc_stream_view.csv"
    seen = set()
    while True:
        try:
            words = capture_once(132, tmp)
        except RuntimeError as e:
            print("capture error:", e)
            return 1
        packets = split_packets(words)
        printed = False
        for p in packets:
            kind = p.get("type")
            sess = p.get("session")
            if kind == "mirror" and sess not in seen:
                seen.add(sess)
                print(f"\n== mirror session=0x{sess:04X} "
                      f"({datetime.datetime.now():%H:%M:%S}) ==")
                print(render_frame(p["pixels"]))
                png = Path(f"{a.png}-s{sess:04X}.png")
                save_png(p["pixels"], png)
                print(f"saved {png}")
                printed = True
            elif kind == "result" and sess not in seen:
                seen.add(sess)
                print(f"result session=0x{sess:04X}: digit={p['digit']} "
                      f"confidence={p['confidence']} accepted={p['accepted']} "
                      f"margin=0x{p['margin']:04X}")
                printed = True
        if a.once:
            return 0
        if not printed:
            print(".", end="", flush=True)


if __name__ == "__main__":
    sys.exit(main())
