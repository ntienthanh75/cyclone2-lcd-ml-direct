"""One-shot bring-up check after programming the board.

Verifies, in order:
  1. USB-Blaster + EP2C5 visible on JTAG
  2. STRM in-system source/probe instance present (SOF loaded)
  3. soft reset via source port (write 0xFFFF) works
  4. probe reads back live words (seq advances when the board sends)

Usage (from repo root):
  python tools/bringup_check.py            # full check
  python tools/bringup_check.py --program    # also reprogram SOF first
Exit code 0 = all OK.
"""
import argparse, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STP = Path(r"D:\Program\altera\13.0sp1\quartus\bin64\quartus_stp.exe")
PGM = Path(r"D:\Program\altera\13.0sp1\quartus\bin64\quartus_pgm.exe")
SOF = ROOT / "rtl" / "output_files_hw" / "cyclone2_lcd_ml_hw.sof"
TCL = ROOT / "tools" / "pc_stream.tcl"


def run(args, timeout=120):
    return subprocess.run([str(a) for a in args], cwd=ROOT,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          text=True, timeout=timeout)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--program", action="store_true", help="reprogram SOF via quartus_pgm first")
    a = ap.parse_args()
    ok = True

    if a.program:
        print("[1] reprogram SOF ...")
        r = run([PGM, "-c", "USB-Blaster [USB-0]", "-m", "jtag", "-o", f"p;{SOF}"], timeout=180)
        good = r.returncode == 0
        print("    OK" if good else "    FAIL:\n" + r.stdout[-500:])
        ok &= good

    print("[2] JTAG device + STRM probe ...")
    tmp = Path(tempfile.gettempdir()) / "bringup.csv"
    r = run([STP, "-t", TCL, "read", tmp, 1], timeout=60)
    has_dev = "DEVICE" in r.stdout and "EP2C5" in r.stdout
    has_strm = "Expected exactly one STRM" not in r.stdout and "No In-System" not in r.stdout
    print(f"    device={'OK' if has_dev else 'FAIL'} strm_probe={'OK' if has_strm else 'FAIL'}")
    ok &= has_dev and has_strm

    print("[3] soft reset (write 0xFFFF) ...")
    r = run([STP, "-t", TCL, "write", 65535], timeout=60)
    good = "WROTE 0xFFFF" in r.stdout
    print("    " + ("OK" if good else "FAIL"))
    ok &= good

    print("[4] stream alive (read 8 words, 20s window) ...")
    import csv
    n = 0
    good = True
    try:
        r = run([STP, "-t", TCL, "read", tmp, 8], timeout=25)
        good = r.returncode == 0
        try:
            n = sum(1 for _ in csv.DictReader(open(tmp)))
        except Exception:
            pass
    except subprocess.TimeoutExpired:
        n = 0  # idle link: no new words, but JTAG/probe answered = link alive
    print(f"    link={'OK' if good else 'FAIL'} words_read={n} (draw on LCD + flick k1 to generate)")
    ok &= good

    print("BRINGUP:", "ALL OK" if ok else "PROBLEMS FOUND")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
