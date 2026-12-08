# Full-resolution passive JTAG touch capture, protocol 1

The diagnostic observes the existing Nios-free design without changing its
sampling, gating or LCD writes. `touch_event_capture` stores the first 64 events
in a capture epoch (normally two per tap); it never overwrites a record. Full
buffer and simultaneous raw/point events increment a saturating loss counter.
A simultaneous event retains the point with its sequence number and reports
the omitted raw event. Ticks and sequence numbers are unsigned 32-bit modulo
counters; ticks run at 5 MHz and wrap after 858.9934592 seconds. Clear resets
records/count/loss/sequence validity, not ticks or the functional design.

`touch_jtag_probe` uses Altera `altsource_probe`, instance `TOUCHDBG`, source
width 16, probe width 160, no new pins. Transport controls affect only this
recorder. Its source bus crosses two synchronizer stages; host controls/address
settle for 10 ms before the request toggle changes. Frozen must be observed on
two processing edges. Requests latch metadata and register RAM read data, then
publish the entire response and acknowledgment together; it remains stable
until the next request. Unfrozen or invalid-index reads return invalid plus
zero payload. Clear requires frozen state. Freeze wins over events on the edge
where the synchronized freeze level is observed. Events while frozen are
intentionally outside the epoch and not counted as losses.

Source bits: 0 freeze; 6:1 record address; 7 request toggle; 8 clear;
9 header select; 10 enable extra per-conversion/idle-IRQ events; 15:11 reserved zero. Host retains freeze throughout dumping.

Response envelope: 159:144 magic `4C43`; 143:140 version 1; 139 invalid;
138 lost; 137:131 count; 130 frozen; 129 header; 128 acknowledgment.
Payload (127:0): 127:120 magic `D6`; 119:116 version 1; 115:112 kind
(0 raw publication, 1 calibrated point, 2 header); 111:80 sequence;
79:48 timestamp; 47:36 raw X; 35:24 raw Y; 23:15 calibrated X;
14:6 calibrated Y; 5 point_valid; 4 offered to LCD; 3 writer ready;
2 actual acceptance; 1 synchronized active-low IRQ; 0 pipeline_reset_n.
Calibrated fields on raw records are stale and must be ignored. The present
calibrator produces its point one processing cycle after the raw event;
raw fields remain stable for that associated point. Actual acceptance requires
point_valid, offered, writer ready and pipeline_reset_n at the same pre-edge.

Header payload changes 111:80 to next sequence, 79:48 current tick, 47:16
lost_count, 15:9 count, 8:3 requested index, 2 full, 1 frozen, 0 detailed-diagnostic capability (1 on new image, 0 on old).
Clearing a buffer invalidates old RAM slots; it does not reset every RAM bit.

## Commands

From the project root, after the reviewed diagnostic image is programmed:

```powershell
python tools\touch_capture.py smoke
python tools\touch_capture.py arm
# Perform ten taps at one fixed position, with full release between taps.
python tools\touch_capture.py dump
```

Each operation writes an isolated timestamped evidence directory, Tcl snapshot,
command, log and manifest. Dump freezes the buffer, validates the protocol and
writes CSV plus spread measurements. Overflow causes failure while preserving
diagnostic evidence. Arm explicitly freezes/clears then releases capture.
The tool selects exactly one EP2C5 and exactly one matching TOUCHDBG instance;
it stops on ambiguity or mismatched protocol. It never programs hardware.
Probe enumeration identifies protocol, not a unique SOF: associate records with
the programming receipt and confirm no intervening reprogram/reset. No physical
taps or mark positions are inferred from simulation or JTAG detection.

The vendor simulator model for altsource_probe is a black box. Wrapper tests
set ENABLE_JTAG=0 only for that transport; pure recorder tests exercise its
real control protocol. Quartus fit and a post-program hardware protocol smoke
are required to validate the physical transport. Neither proves physical
coordinate stability or LCD address correctness.

References: [Altera Sources/Probes Tcl interface](https://www.intel.com/content/www/us/en/docs/programmable/683819/25-1/tcl-interface-for-the-in-system-sources.html),
installed Quartus II 13.0sp1 altsource_probe declaration and Tcl commands.


## Per-conversion diagnostics (2026-11-15)

`python tools\touch_capture.py arm-detail` checks capability, freezes/clears the recorder and enables added events. `arm` retains legacy raw/point-only capture. Mode bit10 is retained across all dump transactions. Older images refuse arm-detail instead of silently returning incomplete detail. Envelope/header version and raw/point payload layouts remain protocol1.

Additional kind3 uses ADC47:36, ordinal26:24 (X0,Y0,...,X3,Y3), flags3=CS_n,2=reader_busy,1=IRQ_n,0=pipeline_reset_n; remaining low48bits reserved0. Kind4 records IRQ transitions only while CS high AND reader idle; ADC/ordinal0. IRQ baseline updates during busy/frozen periods, so returning idle does not fabricate an edge. Flags/timestamp describe the recorder clock, not the analog acquisition instant. Conversion valid/data are registered at the last SPI fallingedge and recorded one processing clock later.

Logical capacity remains64x128-bit slots, never overwrite. Detail adds8conversion events per batch, plus raw/point and idle IRQ edges: normally about12events/press. Use ONE press/release initially; do not request ten taps in this mode. Priority point>raw>conversion>IRQ retains one event on collisions, reports all others lost. Any loss invalidates a complete-diagnosis claim.

CSV appends conversion_index,conversion_axis (0=X/1=Y),conversion_adc,reader_busy,touch_cs_n. Unrelated fields are blank. Dump saves conversion-analysis.json if detailed events exist. The offline analyzer recomputes per-axis floor means only for ordered0..7, requires matching adjacent raw/point sequence and tick, checks reset/loss/continuity, and labels incomplete/cancelled epochs explicitly. Within-batch span does not establish controlled pen jitter or analog settling. Capture saves and hashes the exact analyzer bytes it executes.

Offline validations: actual Tcl procedures with mocked transport (no JTAG), Python analyzer synthetic tests, pin-level reader and recorder simulations. Physical Sources/Probes smoke passes only transport; it does not prove touch stability.
