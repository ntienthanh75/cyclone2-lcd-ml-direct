# Panel axis calibration correction

Source actual five-target epoch: artifacts/recovery/20261115-151608-410103-touch-dump. 15events, sequence0..14, no loss, targetIDs0..4 bound to metadata/raw/point. Originalboardimage0x00315C7A.

The four corners show LCDX decreases with rawY while LCDY increases with rawX. Existing rawX->X/rawY->Y mapping was wrong for this mounted panel. This is an observed mapping error; it does not prove a faulty sensor or explain every noise source.

| ID | Fixed target | Raw ADC | Old mapped point | New Q16 prediction |
|---|---|---|---|---|
|0|(32,32)|(762,3460)|(48,210)|(33,31)|
|1|(287,32)|(808,583)|(52,24)|(285,34)|
|2|(287,207)|(3454,548)|(280,22)|(289,213)|
|3|(32,207)|(3267,3474)|(264,211)|(31,200)|
|4 HELD OUT|(160,120)|(2055,2017)|(159,117)|(159,118)|

Independent-axis least squares uses ONLY IDs0..3. Coefficients: X=336.6843399202634-0.08787815991085601*rawY; Y=-20.94655205209193+0.06775855846199104*rawX. NearestQ16: Xnumerator22064945-5759*rawY; Ynumerator4441*rawX-1372753. Signed32bit arithmetic, saturate to0..319/0..239 and nearest-round using(+32768)>>>16 only on positive interior values. Max accumulator magnitudes are below23million; no32bit overflow. Legacy mode remains the module default; the board explicitly enables PANEL_CALIBRATION=1. No ADC command/timing/averaging changes.

Reproducible fitter: tools/fit_touch_calibration.py. ExactFraction four-corner evidence, input/helper/calculator snapshots and hashes: artifacts/recovery/20261115-203619-305914-four-corner-calibration/report.json. Independent tests prove changing center cannot change fitted coefficients. All4096codes checked for clamp/monotonicity and Q16pre-round quantization bounds:0.011442pxX/0.023443pxY.

Floating heldoutcenter159.4341,118.2973 hasradialerror1.7943px. Actual INTEGER RTL result159,118 haserror(-1,-2), radius2.2361px. Trainingcorner residuals(1,-1),(-2,2),(2,6),(-1,-7), largestaxis7px/largestradius7.071px. These are not full-panel accuracy or stationaryjitter guarantees. Full affinefit loweredcornertrainingerror but gave essentially noheldoutcenter benefit, so it was not selected from just four manual contacts.

Agent diagnostic_integration independently reproduced coefficients, createdofflinefitter/tests, and reviewed actual RTL signedness/width/rounding/clamp/parameterforwarding with no blocker. Worker quota errors were reported, not treated as authorization for model substitution. A separate synthetic-only DeepSeek1017/Relace arithmeticreview completed via the existingguard with providerfallbackdisabled, cost0.002983348USD. Its input contained inventedtoycoefficients, no LCDsource oractualmeasurements; it does NOTcountas actualprojectRTLverification. Receipt retained in D:/fpga/rtl-ai-team/.ai-team/external-deepseek/20261115-203547-verification-paid-3d088861/result.json.

The first calibration test failed because its hand-entered expectedvector mixed an earlier edge-mean estimate with the selectedOLS model (expectedY30 ratherthan31). Production RTL and independentfit agreed; fixture corrected, then panel4096case passed. Legacy calibration, capture and targetwrapper parameterforwarding also passed. Final build/programming status is recorded in touch-diagnostic-status-20261115.json after completion.

Application-level calibration reference: [TI Calibration in touch-screen systems](https://www.ti.com/lit/an/slyt277/slyt277.pdf). Mechanical coordinate alignment and calibrated display mapping are application responsibilities; do not infer them from generic ADCraw endpoints.

Next physicalcheck: newly measured five-target pass with correctedmapping, reported as freshcontacts. The fourcorner targetlocations are reused; center remains a heldoutlocation for this fittedmodel. Noclaimthat allfive are unseen geometrictargets. Do notrefit usingvalidationdata before reportingerrors. No commit/push.


## Loaded corrected image

All5selected simulation suites passed: artifacts/recovery/20261115-204323-396939-panel-calibration-oracle-fixed/summary.json. Full Quartus build20261115-204336-248181 passed:2531/4608LE55%,1326registers,7680memorybits,0embedded9bitmultipliers. Slowsetup clk50+18.487ns/proc_clk+180.674ns,slowhold+0.499ns. ExternalI/Oconstraints remain incomplete; integratedML behavior remains unverified.

Confirmedprogramming checksum0x0020FAF5, SOFSHA25661e5165a0bfc30f4ab0a0a6a1516ef985a847a3b9eed1fa2d0026498fe3bf241. Receipt20261115-230554-072459-panel-calibration-program. PhysicalJTAGsmoke20261115-230608-280045 passed, recorderarm20261115-230610-610093 succeeded. Samefixedtargets, correctedcalibration, onebatchperpress. No corrected-image physicaldataset yet. No new programming/clear/dump during2026-11-16 resumption. Checkpointdocumentation corrected after previously interrupted write.
