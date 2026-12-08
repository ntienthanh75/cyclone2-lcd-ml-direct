# Pixel mapping repair - 2026-11-15

Implemented logical (x,y) -> GRAM (y,319-x) for R03=0x1030 and
stream origin (0,319). The old x*240+y selected GRAM (y,(319+x)%320).
The new index is ((320-x)%320)*240+y, implemented with a conditional
subtraction and explicit 17-bit multiply/add, without a modulo/divider.
Inputs are clipped to x=0..319,y=0..239 before conversion.

Only the mapping in rtl/lcd_live_writer.sv and its LCD testbench were edited.
Existing uncommitted work was preserved. Before-state copies are under
artifacts/recovery/pixel-map-before-20261115-095103/.
The clear origin, LCD bus timing, touch sampling and 20-pixel diagnostic mark
behavior were preserved. This does not implement continuous persistent strokes
or fix the previously measured raw-coordinate jitter.

## Actual evidence

- Baseline command: python verification/run_recovery.py --phase pixel-map-baseline --suite lcd
  The new independent oracle rejects the old RTL (20 incorrect stream pixels).
  Log: artifacts/recovery/20261115-095104-042072-pixel-map-baseline/lcd.log
- Fixed command: python verification/run_recovery.py --phase pixel-map-fixed
  Results/commands/source hashes/logs/waveforms:
  artifacts/recovery/20261115-095331-825403-pixel-map-fixed/summary.json
  The actual RTL function is checked at all76800 legal coordinates for unique
  reference-correct GRAM positions. Eleven full-frame bus tests cover corners,
  center, boundary, repeated coordinates and clipping. The first actual black
  GRAM address is compared directly with (y,319-x), independently of the index.
  Final result: all10 checks PASS (nine positive suites plus the required
  DIV=3 expected-failure control). Hardware-wrapper simulation also PASS.
- Compile command: python verification/build_recovery.py
  Quartus command inside the hashed snapshot: quartus_sh.exe --flow compile cyclone2_lcd_ml_hw
  Build: artifacts/recovery/20261115-095331-812280-quartus/
  Full compile PASS. Quartus13.0.1 Build232 SP1. ModelSim10.1d. Directed tests;
  no random seed. Existing fitter settings preserved.

Fitter:3842/4608 LEs (83%),1282 registers,7616 memory bits,8 multipliers.
Slow setup: +18.502ns clk50, +57.009ns proc_clk. Slow hold:+0.499ns both.
Fast hold:+0.215ns both. External I/O constraints remain incomplete; internal
slack is not physical LCD/SPI sign-off or integrated ML validation.

New SOF checksum/JTAG usercode:0x00300D5E.
SOF path: artifacts/recovery/20261115-095331-812280-quartus/source/rtl/output_files_hw/cyclone2_lcd_ml_hw.sof
SHA256: 3c4274e371fcb6d8728d962660f36c35c01295913dcd1427236c29408b89dc0b

All compiled inputs still match the working tree at this checkpoint.
No board programming, commit, merge, push, deletion or global config edits.
Physical mark orientation must still be checked on the board before calling
this hardware-verified. No new independent-agent review of this patch is claimed.
