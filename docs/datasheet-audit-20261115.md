# Datasheet audit - LCD/touch, 2026-11-15

This audit changes no RTL and does not label the sensor faulty.

## Primary references

- XPTEK XPT2046 datasheet, pp17-18 (touch-screen settling),21-23
  (24-clock framing, control byte and conversion),24-25 (PENIRQ),27 (timing):
  https://files.waveshare.com/wiki/common/XPT2046_Datasheet.pdf
- ILI Technology ILI9325 V0.35, pp55-56 (R03 AM/ID),68 (GRAM cursor):
  https://files.waveshare.com/upload/6/62/ILI9325_datasheet.pdf
- Existing reference software LCD32.c LCD_SetCursor and main.c clamp_map.
  Read only; no reference-project changes.

## What the documents establish

The ADC reports a12-bit ratiometric position, not an LCD pixel. ADC acquisition
begins within the command and lasts three DCLK periods. Figure12 specifies a
24-clock transaction. The timing table gives acquisition1.5us, DIN setup100ns,
DIN hold50ns, DOUT-valid delay up to200ns, DCLK high/low at least200ns.
PENIRQ is disabled/forced low during X/Y conversion and becomes usable again
after conversion with PD0=0. It is not continuous physical-contact proof.

The settling section explicitly distinguishes analog panel/reference settling
from ADC digital timing. It recommends extending acquisition by slowing or
pausing DCLK, or keeping drivers on across repeated differential conversions
until the last power-down conversion. It does not prescribe one universal
settling delay for all panels; RC/noise/pressure must be evaluated.

ILI9325 R03=0x1030 has AM=0 and ID=11: hardware X increments first,
then hardware Y. Starting at(0,319), the implemented inverse stream-row formula
matches the reference cursor transform(y,319-x). This is an address-model
result, not a measured calibration or physical interface sign-off.

## Current implementation comparison

- Command0xD0/0x90,24 clocks and response[14:3] match the reference transaction
  structure. Current board SPI625kHz has800ns half-periods and nominal4.8us
  three-cycle acquisition. This meets the listed digital minimum; it does not
  prove panel-specific analog settling.
- Two MISO synchronizer stages have a passing worst-case200ns digital slave
  regression at DIV4. This is not an oscilloscope measurement on the board.
- Every X/Y pair switches the driven axis and uses PD0=0. Four-pair averaging
  does not establish that individual conversions were settled or in contact.
- Final IRQ checking has a50-cycle allowance, but rearming the reader in S_WAIT
  requires only one sampled high IRQ. Stable physical release is not verified.
  Top-level100ms LCD rearm is a separate gate, not a reader release filter.
- Calibration hardcodes200..3900 for both axes. Reference main.c explicitly
  calls these typical limits that should be adjusted after observations.
  They were not measured for this panel. Axis direction/cross coupling and
  offset/scale calibration cannot be established from generic extrema.
- The display still redraws a white frame for each accepted sample. It does
  not preserve a stroke. The20-pixel stream marker can cross a row boundary,
  so its complete shape must not be treated as a precise pen footprint.

## New physical recording

Operator described a five-position check and observed jumping. The recorder
retained54 consecutive events,27 raw/point pairs, loss0,22 writer accepts,
5 writer drops, over14.9365982s. Every calibrated point matches the current
formula. Its total raw spread across DIFFERENT positions is NOT a jitter metric.
This recording cannot reliably associate each sample with one requested target:
there is no target ID or independent pen-up history. We cannot conclude that
there were exactly five physical electrical contacts or that the sensor is bad.

The earlier stationary-position attempt had three samples, three accepts, no
loss and7x6 pixel spread, but the operator explicitly said the contact locations
could differ; that is not a controlled noise measurement either.

## Required corrective sequence

1. Verify the acquisition/response/PENIRQ model directly against Figure12,
   including command-relative acquisition boundaries; do not just echo RTL
   timing in the slave. Record actual per-conversion results and IRQ release
   history before deciding on settling or filtering changes.
2. Independently validate physical LCD cursor writes with fixed synthetic
   targets. The touch controller must not select those target positions.
3. Associate raw readings with explicit on-screen target IDs. Solve and
   validate calibration on held-out targets only after raw acquisition is
   repeatable. Do not hand-pick new axis inversions or extrema from this log.
4. Implement specified pen acceptance/release rules and persistent drawing.
   Never call pressure/RC/IRQ chatter the root cause until evidence isolates it.

No additional board image was programmed during this audit. Current recorded
programming identity remains0x00300D5E, subject to external resets/reprogramming.
The current recorder is frozen after the dump. No more manual taps requested.


## Actual RTL characterization after the audit

Command: python verification/run_recovery.py --phase datasheet-irq-characterization --suite reader-retrigger reader reader-release-irq reader-sync-safe
Evidence: artifacts/recovery/20261115-112059-619725-datasheet-irq-characterization/
Tool: ModelSim ALTERA10.1d, directed stimulus, no random seed.
All four selected checks returned success. The new characterization injects
one200ns HIGH pulse at the synchronized reader IRQ input after the first
published batch, then returns LOW. The actual reader emits a second batch
(eight additional SPI transactions), even though the synthetic physical pen
is modeled as continuously held. Both batches use identical ADC codes.

This proves sensitivity to a sampled release indication. It does NOT prove
such a pulse occurred on the board, reproduce coordinate corruption, prove
analog settling failure, or prove a faulty sensor. Existing fixed-value,
released-pen and delayed/synchronized-MISO regressions still pass.
Only testbench/runner files changed. Functional RTL and loaded SOF unchanged.


## Implemented release qualification and independent review (11:29 update)

This section supersedes the earlier statements that functional RTL was unchanged and that S_WAIT used one sampled high in the working source. The loaded board image has NOT changed.

Added RELEASE_CONFIRM_CYCLES, forwarded through capture/pipeline, set to 500000 at the board wrapper (100 ms at 5 MHz). This reuses the existing LCD release policy. It is an application policy, not an XPT2046 specified constant or proof of the physical failure cause. Short high indications reset on a low; N consecutive highs rearm. Default N=1 preserves other clients. ADC commands, timing, averaging, calibration and LCD mapping are unchanged.

Focused six-check evidence: artifacts/recovery/20261115-112628-418264-qualified-reader-focused/. Full command: python verification/run_recovery.py --phase datasheet-qualified-full. All 11 checks met their oracle (10 positive simulations and one deliberately unsafe timing case with expected failure). Evidence: artifacts/recovery/20261115-112821-534021-datasheet-qualified-full/summary.json. ModelSim ALTERA 10.1d, directed stimuli, no random seed.

Quartus command: python verification/build_recovery.py. Successful isolated build: artifacts/recovery/20261115-112821-497782-quartus/. Quartus 13.0.1 Build232; EP2C5T144C8; 3925/4608 logic elements (85%), 1301 registers. Slow setup slack: clk50 +18.502 ns, proc_clk +52.244 ns; slow hold +0.499 ns; fast hold +0.215 ns. Incomplete I/O constraints remain: this is not physical interface timing signoff. SOF checksum/usercode 0x0030DCC5. This image was built, not programmed. Board identity remains last recorded 0x00300D5E.

User requested mandatory delegation and persistent rules. Saved project AGENTS.md. Two actual independent Codex-platform agent tasks completed:
- /root/touch_rtl_review: read-only review of the release counter, parameter forwarding and tests. No blocker for configured N=500000. Nonblocking findings: N must be >=1 (invalid values currently deadlock rearming); reset during partial release qualification and non-power-of-two test coverage remain absent. These findings were accepted as limitations, not described as tested.
- /root/datasheet_check: public XPT2046 datasheet audit. Confirmed digital framing/timing consistency and distinction between ADC wake-up and panel RC settling. PD=00 does not mandate first-sample discard. Alternating axes with PD0=0 does not implement the keep-driver-on settling option. The 10 us publication allowance and 100 ms release policy are not universal datasheet constants.

These agents used the collaboration tool; they were not OpenCode/DeepSeek inference runs. No private source was sent to an external provider in this review. Their recommendations do not establish analog stability or solve panel calibration. Pending work remains per-conversion and physical IRQ evidence, independent fixed LCD targets, target-associated calibration validation, and persistent drawing. Do not label the sensor faulty or the coordinate jumping fixed.


## Detailed capture implemented and loaded (latest checkpoint)

See docs/touch-diagnostic-status-20261115.json for agent assignments, exact runs and limitations. Added passive per-conversion ADC/ordinal outputs and optional JTAG detail mode; functional ADC timing/commands/averaging/calibration unchanged. Three agents produced implementation/test/review deliverables. One agent reached its usage limit after changing SDC; manager checked the actual change and successful build rather than claiming its final review completed.

Regression: 12 suite oracles satisfied across integrated run20261115-120008-203230 and corrective capture run20261115-123011-434062. The integrated run initially failed capture elaboration because its wildcard TB lacked the newports; connecting and asserting allconversion forwarding corrected it. No production RTL change was needed for that failure. Includes11positive suites plus deliberately unsafe DIV3 expected failure. Legal zero padding nowdefault; poisoned padding separate robustness case. Timing checks use absolute datasheet minima; the precise Fig12 acquisition boundary was not visually established and no guessed edge assertion was added.

First Quartus build failed the existing exact10-bit CDC guard when newcommandbit10 becameused. Narrow SDC update nowrequires11first-stage command_meta registers; same firststage-only falsepath, no broad exception. Rebuild20261115-122925-310279 passed:3971/4608LE86%,1330registers,7744memorybits; slowsetup+18.488ns(clk50),+57.003ns(proc_clk),slowhold+0.499ns. External pin timing remains incompletelyconstrained.

Programmed confirmed SOF checksum0x003197AE, SHA2567fafd664ebbca913d9565d94b31e24d575ec442f6629484bd4f6411551bd0e4b. Programmer receipt20261115-133023-621438. Actual board protocolsmoke20261115-133038-562980 passed; arm-detail20261115-135257-146977 passed and recorder isarmed for ONE nextpress/release. No new physical touch dataset yet. Do not infer rootcause or say jumping fixed. No commit/push performed.
