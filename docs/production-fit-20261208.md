# Production build with live ML path — 2026-12-08

## What was wrong (why earlier "green" builds were hollow)

1. `ml_inference_boundary.sv` / `ml_inference_scanpipe.sv` referenced the weight/bias
   MIFs as `../../artifacts/*.mif`. In ModelSim (cwd = `verification/`) that resolved to
   a nonexistent path: ROMs silently loaded as all-zero, so the boundary smoke printed
   PASS with `digit=0 confidence=0 margin=0`. Fixed to absolute
   `D:/fpga/cyclone2-lcd-ml-direct/artifacts/*.mif` (matches the absolute paths already
   used by the `.do` scripts and accepted by Quartus).
2. `cyclone2_lcd_ml_hw.sv` had `TOUCH_DEBUG_MODE=1` / `TARGET_TEST_MODE=1` as defaults,
   which makes the LED mux ignore `result_digit`/`ml_busy` — Quartus then pruned the
   entire ML core from the bitstream (fit report had zero `ml_path` rows, only 2 M4K,
   2574 LE). Fixed: both are now header parameters defaulting to **0 (production)**;
   the wrapper testbench defparams them on for its diagnostic-LED checks.
   `rtl/touch_ml_top.sv` instantiated a nonexistent `ml_inference` module; now points
   to `ml_inference_boundary`.
3. `verification/hardware_wrapper_run.do` pointed at the wrong project dir
   (`cyclone2-handwriting-ml`) and omitted `touch_target_test.sv`, `touch_jtag_probe.sv`,
   `lcd_live_writer.sv`, `touch_event_capture.sv` — the full top could not even load in
   sim. Rewritten with the correct dir and complete source list. The tb's MIF defparams
   also used a stale relative `source/artifacts/...` path; fixed to absolute.

## Verified results (2026-12-08, this machine)

ModelSim (vsim 10.1d, `/d/Program/altera/13.0sp1`):

- `boundary_run.do`: PASS — touch-to-ML with REAL weights: digit=7 confidence=89
  margin=29 cycles=13412 accepted=1 (previously hollow: confidence=0).
- `scanpipe_run.do`: PASS — digit=7 confidence=89 margin=57 cycles=13420.
- `hardware_wrapper_run.do`: PASS — full top: synchronizers, delayed ADC, three
  full-res taps, startup drop, 100ms rearm, diagnostic LEDs, controls, muted buzzer.
- `lcd_live_writer_run.do`: PASS (76800 unique reference-correct mappings + pin timing).
- `xpt2046_reader_run.do`, `joystick_diag_run.do`, `touch_capture_top_tb`,
  `touch_event_capture_tb`, `touch_frame_adapter_tb`, `touch_target_test_tb`,
  `xpt2046_calibrator_tb`: all PASS.

Quartus II 13.0sp1 full compile of `cyclone2_lcd_ml_hw` (EP2C5T144C8), production mode:

- Compilation successful, TimeQuest 0 errors.
- **Total logic elements 4,284 / 4,608 (93%)**, pins 38 / 89 (43%),
  memory bits 63,632 / 119,808 (53%), 9-bit multipliers 5 / 26 — **fits the SPEC
  section-9 feasibility gate**, and the ML core (`ml_path`, 285 fit rows, weight ROMs in
  M4K) is now actually present in the bitstream. SOF regenerated:
  `rtl/output_files_hw/cyclone2_lcd_ml_hw.sof`.

## Still open toward the full main goal

- FX2/PC frame-mirror + result packet link (SPEC section 7) — 51 pins remain; not yet
  implemented in the top.
- Hardware end-to-end: draw a known digit on the panel, verify LED/result against the PC
  reference model (needs physical board session).
- Stage `touch` open analysis (13 samples / 3 taps, IRQ release-retrigger trace) from
  the 2026-11-15/16 dumps remains to be written up.
