# Fixed-position physical touch capture — 2026-10-22

The operator reported three fully released taps at one fixed spot and visible
mark movement. A complete JTAG dump returned 26 events with no losses:
`count=26 lost=0 next_sequence=26 full=0`. The dump command returned 0.

Evidence: `artifacts/recovery/20261022-221651-636358-touch-dump/` contains
`touch-events.csv`, the exact host Tcl snapshot, `quartus-stp.log` and
`manifest.json`. Command: `python tools\touch_capture.py dump`.
Tool: Quartus II 13.0.1 Build 232 SP1; USB-Blaster [USB-0]; EP2C5
`0x020B10DD`; HDBG instance 0, source/probe widths 16/160.
The loaded SOF is the independently reviewed diagnostic candidate documented
in `jtag-diagnostic-checkpoint-20261022.md`; no new image was loaded for this run.

## Measurements

The 26 consecutive records form 13 raw/point pairs across 2.7991804 seconds.
Each point follows its matching raw record by one 5 MHz clock (200 ns), with
identical raw X/Y. Ten points were accepted by the LCD writer; three were
dropped. Recorder loss and writer drops are separate counters/observations.

| Samples | Count | Raw X range | Raw Y range | Calibrated X range | Calibrated Y range | Pixel spread X × Y |
| --- | ---: | --- | --- | --- | --- | --- |
| All | 13 | 1547–2887 | 808–2101 | 116–231 | 39–122 | 115 × 83 |
| Writer accepted | 10 | 2566–2887 | 808–1242 | 203–231 | 39–67 | 28 × 28 |
| Writer dropped | 3 | 1547–2372 | 1174–2101 | 116–187 | 62–122 | 71 × 60 |

All 13 calibrated points exactly match the implemented fixed mapping:
clipped `(raw_x-200)*319/3700` and `(raw_y-200)*239/3700`, with integer
division. All acceptance flags equal the recorded valid/offer/ready/reset
operands. Sequence IDs 0–25 are consecutive. These are offline checks of the
physical recording, not new EDA simulation evidence.

The three dropped points arrive 59.5580, 50.0062 and 42.7266 ms after the
preceding point. They have both offer and ready low. Their large outliers must
not be included when describing coordinates accepted by the LCD writer.

## Finding and limits

The accepted coordinates vary by 28 pixels on each axis, consistent with the
operator's reported movement. Their raw inputs already vary by 321 ADC counts
in X and 434 in Y. Calibration does not introduce a mismatch in this dataset.
This establishes variation upstream of LCD acceptance; it does not independently
validate physical LCD addressing or prove that touch variation is its only fault.

Three reported taps produced 13 coordinate samples. The current reader waits
for a high pen IRQ after publishing, but permits re-entry after observing a
single high clock. The capture only records IRQ at sample events (all low);
it does not record release transitions, the four individual ADC conversions,
or SPI pin edges. IRQ chatter/retriggering, serial sampling, analog settling,
contact movement and wiring remain hypotheses. Do not label any one as the
root cause or add filtering/debounce solely to hide this measurement.

Earlier ten-tap attempts overflowed (18 lost events each). Their recordings
are retained, but this loss-free short run is the current diagnostic baseline.
Gate B remains open: ten distinct taps have not been isolated, no jitter limit
has been agreed, and excess samples remain unexplained. Gate C still requires
independent fixed synthetic LCD marks; ML and live drawing remain unverified.

## Next investigation

Trace IRQ transitions and reader state alongside individual ADC conversions and
SPI framing, beginning with the detected-release/retrigger path. Establish
whether extra samples occur within one physical tap before choosing debounce,
sampling or analog changes. Compare against the known reference transaction.
Any change needs simulation, fit/timing and independent review before another
hardware load. The recorder is frozen after this dump; no further taps are needed
until the next diagnostic capture is prepared.
