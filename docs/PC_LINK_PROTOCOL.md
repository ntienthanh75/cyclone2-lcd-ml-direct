# PC ↔ FPGA link protocol (USB-Blaster / JTAG, no Nios, no FX2)

## Physical channels

| Channel | Direction | Transport | Used for |
|---|---|---|---|
| JTAG cable (USB-Blaster) | both | `altsource_probe` instance **STRM**, probe_width=32, source_width=16 | all runtime data + commands |
| STRM **probe port** (32-bit) | FPGA → PC | `probe_word = {seq[15:0], word[15:0]}` | packet words, read by `quartus_stp` |
| STRM **source port** (16-bit) | PC → FPGA | host writes a consumed `seq` = ACK; host writes `0xFFFF` = **soft reset** | flow control + reset command |

JTAG uses dedicated pins only — no extra wiring on the board. The FX2 (CY7C68013A)
link remains available as an optional faster path (`FX2_ENABLE=1`), never required.

## Flow

```
LCD touch ──► touch_capture_top ──► touch_frame_adapter (14x14 frame RAM)
                                          │ point_valid/point_x/point_y ──► pc_stream_link ──► point packets (live)
                                          │ start_stream (joystick k1) ──► stream 196 px ──► mirror packet
                                          │ result_valid (ML done) ────────────────────────► result packet
pc_stream_link TX FSM ──► STRM probe {seq, word} ──► USB-Blaster ──► quartus_stp ──► PC tools
PC tools ──► write seq back on STRM source ──► FPGA advances to next word (no overrun)
PC tools ──► write 0xFFFF on STRM source ──► soft reset (clears shutdown_latched)
```

Only ONE `quartus_stp` may hold the cable at a time (kill leftovers with
`taskkill //F //IM quartus_stp.exe` before starting another tool).

## Packet formats (16-bit words, same framing as the FX2 link)

| Packet | Marker | Length | Layout |
|---|---|---|---|
| point (live) | `0x5150` | 3 words | `0x5150, x[8:0], y[8:0]` — raw touch point, streamed as it happens |
| mirror | `0x5AA5` | 108 words | `0x5AA5, session, 0x0000, 98 pixel words (2 nibbles each, 196 px), 0xA55A, 6× pad` |
| result | `0xC33C` | 12 words | `0xC33C, session, 0x0000, {accepted,3'b0,digit}, confidence, margin, cycles_lo, cycles_hi, 0x3CC3, 3× pad` |

## Joystick (board side)

| Channel | Action |
|---|---|
| k1 (LED1) | submit: stream mirror + run ML + send result |
| k2 / k3 | clear frame + clear LCD |
| k4 | shutdown latch (avoid; recover via RESET button or PC soft reset) |

## PC tools

| Tool | Purpose |
|---|---|
| `tools/pc_stream_gui.py` | full UI: live 320×240 stroke canvas, 14×14 ML frame, results, history/labels, log viewer, Reprogram/Soft-reset buttons |
| `tools/pc_stream_view.py` | terminal live viewer (ASCII + PNG) |
| `tools/pc_stream_capture.py` | one-shot capture to CSV/PNG |
| `tools/pc_dbg.tcl` | raw DBG probe reader (debug builds only) |
| `tools/train_ml.py` / `tools/eval_ml.py` | retrain / evaluate the on-FPGA MLP from labeled frames |

## Logs

- GUI + tools log to `D:/fpga/pc_stream_gui.log` (every RX packet, TX command, errors)
- captured frames: `D:/fpga/gui_frames/s<session>.txt` (196 hex nibbles)
- labeled training samples: `D:/fpga/dataset/<digit>_s<session>.txt`

## Volatile note

JTAG programming is volatile: after every board power cycle, reprogram with
`quartus_pgm -c "USB-Blaster [USB-0]" -m jtag -o "p;rtl/output_files_hw/cyclone2_lcd_ml_hw.sof"`
(or the GUI **Reprogram FPGA** button).

## Dual-channel architecture (FX2_ENABLE=1)

Purpose: two independent PC<->board channels, no conflict (separate cables/drivers):

- **JTAG / USB-Blaster** = control + low-latency channel: live point packets
  (0x5150,x,y), ACK flow control, soft reset (write 0xFFFF). Always present.
- **FX2 slave FIFO (header H2)** = bulk data channel: mirror (108w) + result
  (12w) packets at USB2 speed, for full-frame archival / PC-side full-res ML.

When `FX2_ENABLE=1`, `pc_stream_link` runs with `PACKETS_ENABLE=0` (points +
control only on JTAG) so both fit in the EP2C5 (4408/4608 LE, 96%). The FX2
pins are the H2 header; without FX2, JTAG alone carries everything
(`FX2_ENABLE=0` -> `PACKETS_ENABLE=1`).
