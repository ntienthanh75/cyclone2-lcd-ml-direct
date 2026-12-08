# Recovery verification checkpoint - 2026-10-22

## Outcome

Eight directed recovery suites passed. A separate negative control reproduced
the former DIV=3 synchronized-MISO failure and exited 1 as expected. Physical
touch/LCD behavior remains unverified and the integrated handwriting/ML/PC
objective is incomplete. Independent review of this checkpoint is pending.

The existing RTL changes were already present when work resumed. This session
changed the wrapper test, recovery runner and documentation; it did not create
or program a new FPGA image. Existing source changes and synthesis outputs were
preserved. No commit or push was performed.

## Reproduction and evidence

From `D:/fpga/cyclone2-lcd-ml-direct`:

```powershell
python verification\run_recovery.py --phase gate-a-20261022
```

The process exited 0. Evidence directory:
`artifacts/recovery/20261022-111414-034312-gate-a-20261022`.
The `summary.json` records exact subprocess commands, SHA-256 hashes and results.
The runner now compiles its saved source bytes instead of mutable working-tree
paths. For the wrapper it also saves the vendor model and four trained MIF files;
test-only ROM parameter overrides point at these snapshots. This does not prove
ML inference accuracy, retention in synthesis, or default MIF path resolution.

Tools: Model Technology ModelSim ALTERA STARTER EDITION vsim 10.1d and
ALTERA vlog 10.1d, Simulator/Compiler 2012.11, Nov 2 2012.
All stimulus is directed; there is no random seed.

| Suite | Result |
|---|---|
| reader | PASS |
| calibration | PASS |
| lcd-full | PASS |
| reader-release | PASS |
| reader-release-irq | PASS |
| reader-sync-safe | PASS |
| capture | PASS |
| wrapper | PASS |
| reader-sync-bound | Expected fatal observed, simulator exit 1 |

The negative control must match its specific coordinate-mismatch fatal and
exit nonzero. A timeout or unexpected pass fails the regression. To reproduce
it as an ordinary failing suite, use `--suite reader-sync` instead.

Each suite has a `.log`, `.do` and `.wlf`. Waveforms intentionally contain only
the first 500 us; the wrapper CSV records all point events across its 204.471 ms
simulation. Vendor ROM models emit missing-connection warnings for unused ports;
no memory-file read failure was reported. These warnings are not a hardware check.

## Wrapper test repaired

The former smoke test expected normal center-button LEDs while the source was
in coordinate-debug mode. It also printed failures and finished without a fatal
result, lacked a pass flag/watchdog, omitted LCD wiring and used a legacy run
script that selected another project's work directory and deleted a library.
The new recovery command uses an isolated work library and fatal assertions.
The old `hardware_wrapper_run.do` is retained as historical material; use the
recovery runner for current checks.

The new test uses the actual 50-to-5 MHz divider, actual two-stage MISO/IRQ
synchronizers, 200 ns synthetic ADC output delay, board-selected DIV=4 and the
real 100 ms LCD-gate rearm interval. Only LCD startup delays/frame length are
accelerated. It checks commands and 24-clock transactions, three separate taps,
diagnostic LED latching, submit/clear/shutdown controls and buzzer mute.

Pre-edge records from `wrapper-points.csv`:

| Time (ms) | Raw X/Y | Calibrated X/Y | Offered to writer | Writer ready / actual accept |
|---|---|---|---|---|
| 0.321190 | 2050 / 3150 | 159 / 190 | 1 | 0 / 0 |
| 103.268190 | 3900 / 200 | 319 / 0 | 1 | 1 / 1 |
| 203.995390 | 200 / 3900 | 0 / 239 | 1 | 1 / 1 |

The first point changes the coordinate LEDs while the LCD initializes, but is
not drawn and is not queued. Thus an LED change cannot acknowledge a drawing.
The CSV is simulated evidence, not a hardware capture path.

## Findings preserved from existing recovery work

Unequal conversion values demonstrate inclusion of the fourth X sample.
With a 200 ns delayed slave and two-stage synchronization, DIV=3 returns
`(2817,2944)` instead of `(1540,1793)`; DIV=4 passes. This is a reproduced
model timing failure, not proof of the reported physical repeated-touch cause.
The current reader checks PENIRQ after its final settling delay; it cannot
prove uninterrupted contact over the batch or model analog IRQ settling.

The pin/GRAM model verifies stream restart and indices 0, 239, 240, 319, 320,
38520, 76560 and 76799, repeated end-of-frame marks, clipping and busy drops.
A 76,800-pixel redraw completes in 384,021 cycles / 76.8042 ms at 5 MHz.
Marks still replace the previous frame; persistent strokes and immediate
stylus tracking remain unimplemented. The model validates configured GRAM
traversal, not physical logical orientation on the attached panel.

## Hardware/build boundary and next task

Read-only command executed:

```powershell
& 'D:\Program\altera\13.0sp1\quartus\bin64\jtagconfig.exe'
```

Output: `USB-Blaster [USB-0]`, `020B10DD EP2C5`. This establishes JTAG visibility
at that instant, not the loaded SOF identity or LCD functionality.

All 15 inputs in the historical diagnostic build manifest
`artifacts/recovery/20261020-125848-635627-quartus/manifest.json` still match
current SHA-256 hashes. That build used Quartus II 13.0.1 Build 232 SP1 SJ Web
Edition and returned 0; its manifest says `programmed: false`. It measured
2,622/4,608 LEs, 293 registers, zero block-memory bits and 8/26 multiplier
elements, with slow setup slack +18.487 ns (50 MHz) / +53.000 ns (5 MHz).
These are historical results for unchanged source. External I/O is not fully
constrained and no ML functionality claim follows from this diagnostic build.

Next: implement and independently review a Nios-free full-resolution capture
path, measure its fit/timing, and record ten fixed-location physical taps with
raw/calibrated coordinates and writer acceptance. Repeat fixed-coordinate LCD
marks independently. Keep gates B/C open until these physical records exist;
then address persistent drawing, ML retention/inference and PC collection.
