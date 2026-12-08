# First detailed physical touch recording — 2026-11-15

Loaded SOF last confirmed0x003197AE. Operator completed the requested single stationary press/hold/release. Evidence: ../artifacts/recovery/20261115-135914-126342-touch-dump/. Recorder frozen after dump.

32 contiguous events(sequence0..31), zero loss, one complete eight-conversion batch, one raw publication, one calibrated point accepted by LCD. Independent agent diagnostic_integration checked the actual retained CSV/JSON and confirmed the following arithmetic and modulo timing.

| Axis | Four individual ADC codes | Span | Floor mean |
| --- | --- | ---: | ---: |
| X |1604,1604,1605,1606|2|1604|
| Y |2683,2588,2676,2714|126|2665|

Sums6419 and10661 produce exact RTL averages1604 and2665. Current fixed200..3900 calibration gives(121,159) exactly. The variation in decoded Y codes occurs BEFORE averaging/calibration/display arithmetic. This rules out those arithmetic stages as the source of that within-batch variation, but does not rule out physical serial sampling, panel/contact settling, noise or sensor/wiring issues. No pin waveform was recorded. Calibration limits/rotation at a controlled physical target remain unvalidated.

First idleIRQlow to first lateIRQhigh:2.5014096s, computed across32-bit tickwrap. Twenty-one late idleIRQedges span79ticks=15.8us, final levelhigh. All areCS1,busy0. Some high indications last only1tick=200ns. No additional ADCbatch or point followed them in this recording; the qualified-release implementation did not re-trigger. Do not conclude that this later burst caused the earlier Y variation.

Initial IRQlow to lastADC:310.2us; rawpublication320.2us; calibratedpoint320.4us. Thus this captures only the start of contact, NOT ADC stability throughout the2.5secondhold. Onepoint means overallpointspread0 is not a jitter pass. No quantified stationary-coordinate jitter acceptance has been met.

Next evidence must separate initial-contact/acquisition settling from steady-hold readings, and validate physical target mapping independently. Do not adjust arbitrary extrema, discard samples as a universal datasheet rule, add guessed delays, or call the sensor faulty on this evidence. No additional programming, re-arm, commit or push was performed during this analysis.
