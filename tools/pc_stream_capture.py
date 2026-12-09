"""PC-side capture for the JTAG (USB-Blaster) stream link (rtl/pc_stream_link.sv).

Reads packet words from the STRM in-system source/probe via quartus_stp
(USB-Blaster, no Nios, no FX2), decodes the FX2-framing packets
(mirror 108 words / result 12 words, reused from tools/fx2_pc_link.py),
prints the 14x14 frame and the ML result, optionally saves PNG/CSV.

CLI:
  --words N     max words to read (default 132 = mirror 108 + result 12 + margin)
  --out FILE    raw word CSV path (default artifacts/pc-stream-<ts>.csv)
  --show-frame  print the 14x14 mirror as hex nibbles
  --png FILE    save the mirror frame as a PNG image
"""

import argparse
import csv
import datetime
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STP = Path(r"D:\Program\altera\13.0sp1\quartus\bin64\quartus_stp.exe")
sys.path.insert(0, str(ROOT / "tools"))
from fx2_pc_link import (  # noqa: E402
    MIRROR_MARKER, RESULT_MARKER, MIRROR_WORDS, RESULT_WORDS,
    decode_packet, ProtocolError,
)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--words", type=int, default=132)
    ap.add_argument("--out", default="")
    ap.add_argument("--show-frame", action="store_true")
    ap.add_argument("--png", default="")
    a = ap.parse_args()

    out = a.out or str(ROOT / "artifacts" / (
        datetime.datetime.now().strftime("%Y%m%d-%H%M%S") + "-pc-stream.csv"))
    cmd = [str(STP), "-t", str(ROOT / "tools" / "pc_stream.tcl"), "read", out, str(a.words)]
    print("running:", " ".join(cmd))
    res = subprocess.run(cmd, cwd=ROOT, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, text=True, timeout=600)
    print(res.stdout[-2000:])
    if res.returncode != 0:
        print("FAIL: quartus_stp exited", res.returncode)
        return 1

    words = []
    with open(out, newline="") as fh:
        for row in csv.DictReader(fh):
            words.append(int(row["word"], 16))
    print(f"read {len(words)} words from STRM probe")

    # assemble packets
    packets = []
    i = 0
    while i < len(words):
        w = words[i]
        if w == MIRROR_MARKER and i + MIRROR_WORDS <= len(words):
            packets.append(decode_packet(words[i:i + MIRROR_WORDS])); i += MIRROR_WORDS
        elif w == RESULT_MARKER and i + RESULT_WORDS <= len(words):
            packets.append(decode_packet(words[i:i + RESULT_WORDS])); i += RESULT_WORDS
        else:
            i += 1

    for p in packets:
        if p["type"] == "mirror":
            print(f"mirror session=0x{p['session']:04X} pixels={len(p['pixels'])}")
            if a.show_frame or a.png:
                pix = p["pixels"]
                for r in range(14):
                    print("  " + " ".join(f"{pix[r*14+c]:X}" for c in range(14)))
                if a.png:
                    try:
                        from PIL import Image
                        img = Image.new("L", (14, 14))
                        img.putdata([v * 17 for v in pix])
                        img = img.resize((280, 280), Image.NEAREST)
                        img.save(a.png)
                        print(f"saved {a.png}")
                    except ImportError:
                        print("PIL not available; skipped PNG")
        else:
            print(f"result session=0x{p['session']:04X} accepted={p['accepted']} "
                  f"digit={p['digit']} confidence={p['confidence']} "
                  f"margin=0x{p['margin']:04X} cycles={p['cycles']}")
    print(f"PASS: decoded {len(packets)} packets" if packets else "no packets decoded")
    return 0 if packets else 2


if __name__ == "__main__":
    sys.exit(main())
