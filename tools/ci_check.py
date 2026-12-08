#!/usr/bin/env python3
"""Offline CI checks for cyclone2-lcd-ml-direct.

Regression guards for the 2026-12-08 "hollow build" bugs:
  1. ML weight/bias MIFs must exist and every init_file referenced from RTL must
     resolve to a real file (previously ../../artifacts/*.mif silently loaded as
     all-zero in ModelSim, producing PASS with confidence=0).
  2. The board top must default to PRODUCTION mode (TOUCH_DEBUG_MODE=0,
     TARGET_TEST_MODE=0, HOLD_COMPARISON_MODE=0) — with debug modes on, Quartus
     prunes the whole ML core from the bitstream.
Plus: python tools compile, and every source listed in hardware_wrapper_run.do exists.

No FPGA tools, no network, no inference. Exit 0 = OK.
"""
import py_compile
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
failures = []


def check(name, ok, detail=""):
    print(("PASS" if ok else "FAIL") + f": {name}" + (f" ({detail})" if detail and not ok else ""))
    if not ok:
        failures.append(name)


# 1. MIF files exist and are non-empty
for mif in sorted((ROOT / "artifacts").glob("*.mif")):
    check(f"mif non-empty: {mif.name}", mif.stat().st_size > 0, f"{mif.stat().st_size} bytes")

# 2. every init_file in RTL resolves (absolute D:/... paths map onto this repo root)
init_re = re.compile(r'init_file\("([^"]+)"\)')
for sv in sorted((ROOT / "rtl").rglob("*.sv")):
    for m in init_re.finditer(sv.read_text(encoding="utf-8")):
        ref = m.group(1)
        if re.match(r"^[A-Za-z]:[\\/]", ref) or ref.startswith("/"):
            # absolute build-machine path (e.g. D:/fpga/...): map onto this
            # repo root by filename - portable across Windows and CI Linux
            name = Path(ref.replace("\\", "/")).name
            cand = ROOT / "artifacts" / name
            if cand.exists():
                p = cand
            else:
                hits = list(ROOT.rglob(name))
                p = hits[0] if hits else cand
        else:
            p = (sv.parent / ref).resolve()
        check(f"init_file resolves: {sv.relative_to(ROOT)} -> {ref}", p.exists() and p.stat().st_size > 0, str(p))

# 3. production defaults in the board top
top = (ROOT / "rtl" / "cyclone2_lcd_ml_hw.sv").read_text(encoding="utf-8")
for param in ("TOUCH_DEBUG_MODE", "TARGET_TEST_MODE", "HOLD_COMPARISON_MODE"):
    m = re.search(param + r"\s*=\s*(\d+)", top)
    check(f"production default {param}=0", bool(m) and m.group(1) == "0", m.group(0) if m else "not found")

# 4. python tools compile
for py in sorted(list((ROOT / "tools").glob("*.py")) + list((ROOT / "verification").glob("*.py"))):
    try:
        py_compile.compile(str(py), doraise=True)
        check(f"py_compile: {py.relative_to(ROOT)}", True)
    except py_compile.PyCompileError as e:
        check(f"py_compile: {py.relative_to(ROOT)}", False, str(e))

# 5. hardware_wrapper_run.do references the right project and existing files
do = (ROOT / "verification" / "hardware_wrapper_run.do").read_text(encoding="utf-8")
check("wrapper .do uses this project", "cyclone2-lcd-ml-direct" in do and "cyclone2-handwriting-ml" not in do)
for m in re.finditer(r'"(D:/[^"]+\.sv)"', do):
    p = ROOT / Path(m.group(1)).relative_to("D:/fpga/cyclone2-lcd-ml-direct") if m.group(1).startswith("D:/fpga/cyclone2-lcd-ml-direct") else Path(m.group(1))
    check(f".do source exists: {Path(m.group(1)).name}", p.exists(), m.group(1))

print()
if failures:
    print(f"CI CHECK FAILED: {len(failures)} failure(s)")
    sys.exit(1)
print("CI CHECK OK")
