# JTAG diagnostic checkpoint - 2026-10-22

State: PROGRAMMED; LOSS-FREE SHORT CAPTURE COMPLETE; TOUCH INSTABILITY UNRESOLVED.

Latest result: the operator reported three taps at the same spot and visible
mark movement. `python tools\touch_capture.py dump` returned 0 with
`count=26 lost=0 next_sequence=26 full=0`. It contains 13 coordinate samples:
10 LCD writer accepts and 3 drops. Accepted coordinates span 28 x 28 pixels;
their raw values already span 321 x 434 ADC counts. Every calibrated point
matches the implemented mapping, and every raw/point pair matches one clock
apart. This is upstream variation and unexplained excess sampling, not an
independent physical LCD addressing result. The recorder is frozen.
Evidence: `artifacts/recovery/20261022-221651-636358-touch-dump`.
See [the analysis](touch-capture-analysis-20261022.md) for accepted-only ranges,
limits and the next IRQ/SPI investigation. No further taps are currently needed.

The independent reviewer signed off the corrected build for diagnostic
programming. Quartus II 13.0.1 programmed the exact reviewed SOF to
EP2C5T144@1 using `USB-Blaster [USB-0]`; the device ID was `0x020B10DD`, the
programming checksum was `0x002FF6A5`, and configuration succeeded with zero
errors and warnings. The SOF SHA-256 matches the reviewer-approved
`38acd9cbfaa173c0ee014965b5c6f971b446e9de4c709822bfed73da8cacf170`.
Receipt: `artifacts/recovery/20261022-205800-jtag-program/quartus-pgm.log`.

The first smoke attempt safely stopped at the instance-name guard. A read-only
Quartus query showed the live instance is `HDBG` (index 0, source 16, probe
160), so the stale host selector was corrected. The repeated smoke passed the
empty capture, invalid-slot zero, staged request/ack and frozen-header checks:
`artifacts/recovery/20261022-205757-150196-touch-smoke`. The recorder was then
armed successfully: `artifacts/recovery/20261022-210204-063907-touch-arm`.
The operator reported that the displayed mark moved during ten taps at one
fixed screen position. The first dump retained 32 point records, but the 64
event buffer was full (`count=64`, `lost=18`, `next_sequence=82`); therefore
this is not a loss-free ten-tap dataset. Across the retained points, raw spread
was 1,896 x 1,998 ADC counts and calibrated spread was 164 x 129 pixels; 24
points were accepted by the LCD writer and 8 were dropped. Evidence is retained
at `artifacts/recovery/20261022-211340-954480-touch-dump` and must be treated as
diagnostic only. A fresh smoke and arm passed at
`artifacts/recovery/20261022-211416-042160-touch-smoke` and
`artifacts/recovery/20261022-211420-629339-touch-arm`. The operator repeated
ten taps and again reported that the visible mark moved. The second capture
also filled (`count=64`, `lost=18`, `next_sequence=82`), retaining 32 point
records over about 13.4 seconds. Its raw spread was 1,094 x 734 ADC counts and
calibrated spread was 94 x 47 pixels; 30 points were accepted and 2 dropped.
Evidence is at `artifacts/recovery/20261022-211532-601764-touch-dump`; this is
also diagnostic only. An empty short window (`count=0`, `lost=0`) was recorded
at `artifacts/recovery/20261022-211943-531085-touch-dump`. The recorder is
rearmed at `artifacts/recovery/20261022-211954-082638-touch-arm`; that arm
produced the loss-free short capture summarized above.

Implemented: passive 64-event full-resolution recorder, raw and calibrated
records, sequence/timestamp, offered/ready/actual-acceptance flags, explicit
saturating loss, frozen coherent JTAG reads, guarded clear, source-boundary
propagation, host Tcl/Python capture tools, and protocol documentation.

## Verified evidence

`python verification\run_recovery.py --phase jtag-integrated` returned 0.
Nine positive simulation suites pass; the DIV=3 timing control fails exactly
as expected. Evidence: `artifacts/recovery/20261022-164418-160332-jtag-integrated`.
The wrapper independently checks six recorded raw/point events against its
startup rejection and two actual writer acceptances. Vendor JTAG transport is
black-boxed only in simulation; this does not validate the physical transport.

`python verification\build_recovery.py` returned 0 for the corrected build:
`artifacts/recovery/20261022-184344-198648-quartus`.
Quartus II 13.0.1 Build 232 SP1 SJ Web Edition measured 3,835/4,608 LEs (83%),
1,282 registers, 7,616 block-memory bits (64 x 119 after constant optimization),
38 pins and 8/26 multiplier elements. Slow setup slack is +18.487 ns at 50 MHz
and +55.253 ns at 5 MHz; slow hold slack is +0.499 ns in both domains.
TimeQuest reports 0 errors and 0 warnings; overall compile has 120 warnings.
Existing external I/O remains incompletely constrained, and Cyclone II does
not support this tool's metastability report. This is diagnostic build evidence,
not full external-interface or integrated-ML sign-off.

The first build used an unmatched SDC filter and was rejected for release.
The corrected filter matches the ten retained command_meta bits 9:0 and has
an exact-count failure guard. Reserved source bits 15:10 optimize away. The
vendor hub supplies a 10 MHz reserved TCK and asynchronous clock group. Only
the recorder first-stage selector was added; internal proc-clock paths remain
timed. Saved build input hashes were checked against saved and live sources.

Candidate SOF identity and assembler checksums are saved in the build's
`jtag-release-status.json`, along with the successful programming receipt.

## Independent review and remaining gates

The independent reviewer signed off the diagnostic candidate and verified field widths,
request/read staging, atomic response/ack, invalid zeroing, freeze/clear loss
semantics, reset-qualified acceptance and simulation/build source hashes.
Host checks confirm Quartus 13 passes script arguments through `$argv`, and its
live instance metadata follows `{index source-width probe-width name}`. The
Python wrapper requires explicit `PROTOCOL_SMOKE_PASS`, `ARMED`, and
`CAPTURE_STATUS` markers. The live hardware reported `HDBG`; the host selector
was corrected to that name and the subsequent smoke passed.

Next trace IRQ release/retriggering and individual SPI/ADC conversions to
explain thirteen samples from three reported taps and the upstream variation.
No allowable jitter threshold has yet been agreed. Gate B remains open.
Gate C still requires independent physical fixed-coordinate marks. See
[jtag-touch-capture.md](jtag-touch-capture.md) for the implemented protocol.
