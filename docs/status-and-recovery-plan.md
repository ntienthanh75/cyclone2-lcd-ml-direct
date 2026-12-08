# LCD touch + FPGA ML: status and recovery plan

Updated: 2026-10-22, Europe/Paris.

This is the handoff for the work in progress. Hardware touch rendering is
still failing. Compilation and programming have succeeded, but they do not
establish that drawing or the integrated ML path works.

Current checkpoint: full-resolution JTAG recorder and host tools are implemented;
nine positive simulation suites pass plus an expected-failure timing control.
The corrected diagnostic fits at 83% logic with capture RAM retained. Final
independent sign-off is BLOCKED by an account usage/model-cost gate. The image
has NOT been programmed; hardware transport and taps remain unverified.
See [the JTAG checkpoint](D:/fpga/cyclone2-lcd-ml-direct/docs/jtag-diagnostic-checkpoint-20261022.md)
and [the prior verification checkpoint](D:/fpga/cyclone2-lcd-ml-direct/docs/recovery-verification-20261022.md).

## 1. Objective and project boundaries

Implement option 2: users draw on the LCD, the FPGA captures the drawing and
runs digit recognition locally, and the PC receives the drawing and result
for storage, grouping and benchmarking. The drawing must appear immediately
under the stylus. Recognition returns a digit 0–9 or a rejected/unrecognizable
result. Training remains on the PC.

- Active project: `D:/fpga/cyclone2-lcd-ml-direct`.
- Reusable trained model, inference and PC benchmark reference:
  `D:/fpga/cyclone2-handwriting-ml`.
- Known-good LCD/touch reference: `D:/fpga/lcd_touch`.
- Additional LCD reference: `D:/fpga/lcd_photo_hdl`.
- The former `lcd_touch_ml` planning project was consolidated into the direct
  integration project; avoid creating another duplicate project.
- Principal implementation language: SystemVerilog. Prefer UVM verification
  where supported; the existing immediate regressions use ModelSim SV tests.
- Keep Nios out of the direct FPGA implementation. Study its reference source;
  do not load a Nios image without a new user instruction.

## 2. Current physical failure

The user reports that a first touch can appear correctly, but later touches
at the same physical position produce a line at changing positions. Earlier
builds showed stripes, colored bands, white-only output, or no touch mark.

Four-sample averaging and a 100 ms release gate did not resolve the reported
movement. The cause is not yet isolated between touch sampling and LCD writes.
There is no recorded user result for the newest coordinate-LED diagnostic.

The current display implementation is temporary: every accepted touch starts
a white frame redraw with a short black range injected into the pixel stream.
It replaces the previous mark and does not implement persistent handwriting,
continuous strokes, or the required immediate drawing experience.

## 3. Last programmed image and local source state

- Device: CoreEP2C5 / Cyclone II `EP2C5T144C8`.
- Board oscillator: 50 MHz; processing domain: 5 MHz.
- Current source SPI: 625 kHz (`CLOCK_DIV=4` in the 5 MHz domain).
  The previously programmed diagnostic used approximately 833 kHz; the new
  divider is not claimed to be loaded on the board.
- Last successfully programmed SOF checksum: `0x0020BA10`.
- Programming occurred on 2026-10-19; this is historical evidence, not a fresh
  confirmation that the board is powered or still holds that image today.
- SOF: `rtl/output_files_hw/cyclone2_lcd_ml_hw.sof`.
- Top/project: `rtl/cyclone2_lcd_ml_hw.sv` / `rtl/cyclone2_lcd_ml_hw.qpf`.
- `TOUCH_DEBUG_MODE=1`; `STATIC_TEST_POINT=1` enables stream mark injection.
- Last local commit inspected: `e169d82` — `Fix delayed touch sample publication`.
- Current debug changes are uncommitted. No commit or push was performed for
  this handoff. Preserve existing source changes and synthesis artifacts.

Latest measured diagnostic build: `artifacts/recovery/20261020-125848-635627-quartus`.
All 15 recorded build-input hashes still match the current tree on 2026-10-22.
This is historical compile evidence for unchanged RTL, not a new compile or
hardware test. Its manifest explicitly records `programmed: false`.

| Measurement | Latest diagnostic build |
|---|---:|
| Logic elements | 2,622 / 4,608 (57%) |
| Registers | 293 |
| Block-memory bits | 0 / 119,808 |
| Embedded 9-bit multiplier elements | 8 / 26 |
| Slow setup slack, 50 MHz input domain | +18.487 ns |
| Slow setup slack, 5 MHz processing domain | +53.000 ns |
| Slow hold slack, each domain | +0.499 ns |

These numbers are for the diagnostic build. Zero block-memory usage and prior
messages about removed ROMs indicate that ML storage was optimized away.
Investigate weights, initialization-file resolution and output observability
before treating any later image as a functional ML implementation. Positive
internal slack does not prove external LCD/SPI timing; previous reports also
identified incompletely constrained I/O paths.

## 4. What is implemented in the current source

The source hierarchy is:

```text
50 MHz clock -> 5 MHz processing clock
  touch IRQ/MISO synchronizers
    -> touch_ml_scanpipe_top
       -> touch_capture_top
          -> xpt2046_reader -> xpt2046_calibrator
             -> 14x14 touch_frame_adapter -> serialized ML inference source
             -> calibrated point debug outputs
    -> one-touch gate -> lcd_live_writer -> LCD
    -> latched coarse-coordinate LEDs
```

- Reader: X command `0xD0`, Y command `0x90`, mode-0-style SPI, 16 response
  clocks per conversion, extract response bits `[14:3]`, average four pairs,
  then allow a 50-cycle PENIRQ settling interval, publish only if still pressed,
  and wait for release.
- Calibrator: raw range 200–3900, mapped to X=0–319 and Y=0–239. This now uses
  full-resolution coordinates; the updated tests cover all 4096 raw codes on each axis; older narrative
  documentation is historical.
- LCD writer: ILI9325-style initialization, white fill, provisional stream
  index `point_x * 240 + point_y`, black range of 20 stream pixels.
- Writer only accepts point pulses in its idle state. There is no pending-point
  handshake, so points arriving during a redraw can be lost.
- Coordinate LEDs latch when the top gate accepts a point, even if the writer
  is busy. Therefore an LED update alone is not a drawing acknowledgment.

## 5. Current LED diagnostic and its limits

The four LEDs are active-low and currently display calibrated coordinate bits:

| LEDs | Latched signal | Meaning |
|---|---|---|
| LED1 | X bit 7 | Coarse X bit |
| LED2 | X bit 8 | Coarse X bit |
| LED3 | Y bit 6 | Coarse Y bit |
| LED4 | Y bit 7 | Coarse Y bit |

Tap the same fixed position 5–10 times with full release, waiting for each
redraw to finish. Record LED patterns and mark positions for each tap.

- Different LED patterns support coordinate instability or crossing a bin edge.
- Identical LED patterns do NOT prove stable coordinates: X bins span 128
  pixels and Y bins span 64 pixels. Large changes can remain hidden.
- Stable full-resolution coordinates with a moving mark would isolate the LCD
  transaction/address path. Full-resolution capture is still needed.
- This temporary diagnostic overrides the usual joystick LED behavior. Restore
  channel-matched LEDs and center=all LEDs when leaving this diagnostic.
- Joystick directions are named channel/LED1–4, not up/down/left/right. User
  observed opposite pairs 1/4 and 2/3; center lights all LEDs in normal mode.

## 6. Comparison with the known-good LCD/touch project

Reference files:

- `D:/fpga/lcd_touch/software/lcd_touch/main.c`
- `D:/fpga/lcd_touch/software/lcd_touch/LCD32.c`
- `D:/fpga/lcd_touch/software/lcd_touch/LCD32.h`
- `D:/fpga/lcd_touch/software/lcd_touch_bsp/system.h`

The reference polls while pressed, reads one X/Y pair, draws, prints raw and
mapped coordinates, then waits 20 ms. It joins successive points into lines.
The HDL currently publishes one averaged pair per press, so it is not yet
equivalent to the reference continuous-drawing flow.

Both use commands `0xD0/0x90`, response shifted by three, and range 200–3900.
The reference SPI configuration is CPOL=0, CPHA=0, target 1 MHz. The direct SPI
uses 833 kHz and synchronized MISO; actual edge and sampling behavior needs
verification against the reference waveform.

Reference orientation 90 maps logical `(x,y)` to GRAM `(y,319-x)`. This proves
the reference cursor transformation, not the provisional direct stream index.
The reference holds RS/data stable, pulses WR low then high, and releases CS
after each register transaction. The current source preserves DATA/RS/CS for an extra processing cycle after
WR rises. The pin-level regression passes modeled setup/hold and pulse-width
checks. Physical LCD timing and the reference transaction differences still
need measurement.

## 7. Corrections to earlier explanations

1. The stale counter/shift-register failure was found while implementing the
   new four-pair averaging loop. It was repaired before programming that
   version. It is not established as the original repeated-touch root cause.
   Earlier documentation saying it explained later presses is too strong.
2. The verification agent suggested that the fourth X sample is omitted.
   Current code adds X4 in the X transaction, then calculates `raw_x` during
   the later Y4 transaction. The sum is already updated by then. Unequal-sample tests now demonstrate that X4 is included; the first test
   gives floor averages `(1540,1793)`, and a second press gives `(2350,1029)`.
   No fourth-X omission was reproduced.
3. Averaging reduces some noise; it cannot guarantee rejection of a bad sample.
   The current reader checks PENIRQ after conversion and a 50-cycle settling
   interval; modeled early and late releases suppress publication. It does
   not prove continuous contact throughout the batch or model analog settling.
4. A passing single constant-response test is insufficient proof for repeated
   presses, actual ADC timing, or hardware drawing.
5. A 3–4 second wait was a conservative manual instruction, not measured
   rendering latency. Measure ready/busy and elapsed time in the regression.

## 8. Agent review and verified gaps

Two agents were called and completed read-only reviews:

- Architecture reviewer Hilbert (`01a15596-8f81-7342-aea3-94ea2f9c39c8`):
  compare reference flow, SPI timing, coordinate transform and LCD bus behavior.
- Verification/debugger Euler (`01a15596-91cc-7c90-a8e6-6b572b463575`):
  inspect tests, repeated conversions, writer stream and event handling.

Both identified insufficient evidence for the original root cause. Their
shared recommendations are stronger repeated-press tests, precise coordinate
observability, independent LCD address tests, and SPI waveform inspection.

Verified on 2026-10-22 with ModelSim 10.1d (directed, no random seed):

| Check | Evidence/status |
|---|---|
| Reader | PASS: four presses, unequal averages including X4, all-zero/all-max values, MOSI, 24 clocks, gaps, held press, reset and idle |
| Calibrator | PASS: full-resolution endpoints, clipping and all 4096 raw codes on both axes |
| LCD writer | PASS: pin timing, controller register/GRAM scoreboard, repeated full frames, boundary indices and existing busy-drop policy |
| Release checks | PASS: early/late release suppression, next-press recovery and modeled conversion-time PENIRQ masking |
| Synchronized MISO | PASS with DIV=4 and 200 ns slave delay |
| Former DIV=3 timing bound | EXPECTED FAILURE: wrong averages `(2817,2944)` instead of `(1540,1793)`; simulator exit 1 |
| Capture integration | PASS: three presses, calibrated coordinates, cancelled-press isolation, 196 ordered pixels and clear |
| Hardware wrapper | PASS in simulation: actual two-stage synchronizers, delayed ADC, startup drop, two later writer acceptances, real 100 ms rearm, debug LEDs and controls |
| Historical full compile | Successful; unchanged input hashes verified, no fresh build/program during this resumption |
| Physical repeated touch / LCD | Movement unresolved; no new physical measurement |
| JTAG enumeration | USB-Blaster [USB-0], ID 020B10DD, EP2C5 detected; this does not identify the loaded image |

All commands, versions, source snapshots, hashes and log names are in
`artifacts/recovery/20261022-111414-034312-gate-a-20261022/summary.json`.
Waveforms cover the first 500 us of each suite. `wrapper-points.csv` records
all three wrapper point events, including those after that waveform window.
These are simulated records, not captured hardware coordinates.

The requested project roles are orchestrator, project manager, architect,
designer, verification and reviewer. Only the two review agents above were
actually invoked for this debugging round. Do not claim all six are active.

## 9. Ordered recovery plan and acceptance gates

### A. Repair the verification baseline

- [x] Test at least two separate presses, each with different X/Y values.
- [x] Give all four pairs distinct values; check exact sums and floor averages.
- [x] Check MOSI commands, 24 clocks per transaction, CS gaps and response bits.
- [x] Test reset during transfer, early release, held press, bounce and idle.
- [x] Update calibration tests for full-resolution endpoints and intermediate values.
- [x] Replace obsolete LCD assertions with a controller bus/GRAM scoreboard.
- [x] Check data, RS and CS setup/hold around WR rising, including transitions
  from `S_FILL_PULSE` to `S_FILL_NEXT` and initialization pulse to next state.
  The existing RTL hold state now preserves RS/data/CS across these edges;
  the pin model passes. Physical validation is still required.
- [x] Check cursor restart and repeated full-frame writes from the same origin.
- [x] Model busy-time points and prove a defined queue/drop policy.

Simulation acceptance met for the listed directed tests. The independent
pin model decodes register settings and rejects unsupported traversal modes.
Failures propagate through the simulator and runner; only the explicitly named
negative timing control treats its exact expected fatal result as success.
Independent review and physical gates B/C remain open.

### B. Obtain full-resolution touch evidence

- [ ] Capture raw X/Y, calibrated X/Y, point pulse, writer-ready and actual
  writer acceptance for ten taps at one position and several distinct points.
- [ ] Use a Nios-free diagnostic path (for example a suitable JTAG debug core
  or existing proven PC link); evaluate fit before adding instrumentation.
- [ ] Compare coordinates before and after MISO synchronization if necessary.
- [ ] Inspect SPI waveforms and ADC bit alignment if raw values vary widely.
- [ ] Quantify spread and define allowable jitter before choosing filtering.

Acceptance: repeatable coordinates and no unexplained accepted samples after
release. Coarse LEDs alone cannot close this gate.

### C. Prove LCD addressing independently

- [ ] Generate marks from fixed synthetic coordinates without using ADC values.
- [ ] Repeat the identical coordinate/frame several times and verify stability.
- [ ] Test center, corners, row boundaries and indices 0, 239, 240, 319, 320,
  and 76799 using visible markers where needed.
- [ ] Establish controller traversal from observed or modeled register settings.
- [ ] Correct write-edge timing and cursor/stream mapping only with evidence.

Acceptance: fixed marks appear at the expected physical locations every time,
with no stripes, leftover bands or cursor drift.

### D. Restore live handwriting

- [ ] Combine the verified touch and LCD paths with an explicit acceptance handshake.
- [ ] Poll while pressed at a defined interval, as in the reference flow.
- [ ] Add persistent marks and connect consecutive points into strokes.
- [ ] Clear both LCD contents and the ML frame together; handle pen-up correctly.
- [ ] Restore channel-based joystick/LED feedback and observable submit/result states.
- [ ] Measure rendering latency and agree an immediate-feedback acceptance limit.

Acceptance: writing follows the stylus, remains visible, and supports clear,
submit and a new drawing without unexplained loss or movement.

### E. Restore and validate ML plus PC collection

- [ ] Verify trained weight files and effective ROM contents in the integrated build.
- [ ] Confirm synthesis retains the inference state, weight storage and result path.
- [ ] Run a known frame through the integrated design and compare with the PC model.
- [ ] Define and verify drawing preprocessing to the model's 14x14, 4-bit input.
- [ ] Transfer drawing IDs, frames and results to PC and store them together.
- [ ] Benchmark accuracy, rejection and processing time on real LCD drawings.

Acceptance: validated inference, correctly paired PC records, saved benchmark
results and reproducible timing/resource reports for the real integrated build.

### F. Documentation, history and review at every gate

- [ ] Record each finding with reproduction, evidence, cause, fix and limitations.
- [ ] Correct earlier README/plan root-cause claims using section 7 above.
- [ ] Review `docs/milestone-verification-plan.md` and update only proven items.
- [ ] Save synthesis experiments and comparison reasons as reference.
- [ ] Commit and push a documented checkpoint before the next milestone, per
  user instruction. Failed checkpoints may be saved as diagnostic work, but
  must never be labeled hardware-verified.
- [ ] Keep source, expected data, logs and generated simulator libraries distinct;
  inspect untracked files before staging. Preserve current work.

## 10. Exact resumption point

The diagnostic recorder passed independent review and was programmed from
`artifacts/recovery/20261022-184344-198648-quartus`; the documented loaded
checksum is now `0x002FF6A5`, SOF SHA-256
`38acd9cbfaa173c0ee014965b5c6f971b446e9de4c709822bfed73da8cacf170`.
The programming receipt is under `artifacts/recovery/20261022-205800-jtag-program`.
Quartus 13 argument/instance compatibility is checked, the host requires
explicit action success markers, and the physical JTAG protocol smoke passed.
The integrated regression rerun passed nine positive suites plus the expected
negative DIV=3 control: `artifacts/recovery/20261022-205246-502414-jtag-integrated`.

Two ten-tap attempts overflowed. The subsequent three-tap attempt is complete:
`artifacts/recovery/20261022-221651-636358-touch-dump`, 26 events, zero loss,
13 coordinate samples, 10 writer accepts and 3 drops. The operator reported
visible movement. Accepted samples span 28 x 28 pixels with upstream raw spread
321 x 434 ADC counts. All points match the calibration formula, all acceptance
flags match their operands, and paired raw/point records match one clock apart.

Resume from [the capture analysis](touch-capture-analysis-20261022.md) and
[the JTAG checkpoint](jtag-diagnostic-checkpoint-20261022.md): investigate IRQ
release/retriggering and individual SPI/ADC conversions to explain excess
samples and raw-coordinate variation. The current recorder does not trace
release edges or individual conversions. Do not declare IRQ chatter, SPI
sampling or analog settling the root cause without that evidence, or apply
filtering merely to conceal variation. The recorder is frozen after the dump;
no further physical taps are currently requested.

Gate B remains open: isolate ten physical taps, obtain distinct-point evidence,
explain extra samples and agree a jitter limit. Gate C still needs independent
fixed synthetic LCD marks. Live drawing and integrated ML remain unverified.
