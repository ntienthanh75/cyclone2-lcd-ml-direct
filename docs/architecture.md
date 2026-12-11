# Kiến trúc hệ thống — FPGA LCD draw → PC (song song JTAG + FX2)

Sơ đồ: `docs/architecture.png` (render từ `docs/architecture.dot` bằng Graphviz).

## Flow dữ liệu khi bạn vẽ một nét

```
1. Chạm LCD (XPT2046) ──SPI──► xpt2046_reader (sample liên tục khi bút chạm)
2. reader ──► xpt2046_calibrator: raw 12-bit ──► tọa độ 320x240
3. calibrator rẽ 3 nhánh:
   a) ──► lcd_live_writer ──► LCD: vẽ nét đen 5x5 ngay trên màn hình (bạn thấy nó)
   b) ──► pc_stream_link (JTAG): gói point 0x5150,x,y ──► USB-Blaster ──► PC
         GUI vẽ lại y hệt lên canvas 320x240 (realtime)
   c) ──► touch_frame_adapter: tô ô vào frame RAM 14x14
4. Gạt joystick k1 ──► start_stream: adapter stream 196 pixel ──► frame
5. frame ──► ml_inference_scanpipe (MLP 196→32→10 trong M4K) ──► digit 0-9 + confidence
6. mirror (frame 14x14) + result (digit) ──► fx2_pc_link ──► cáp FX2 (H2) ──► PC (bulk)
   (bản FX2_ENABLE=0 thì 2 gói này đi qua JTAG thay thế)
7. PC điều khiển ngược: ghi seq (ack) hoặc 0xFFFF (soft reset) lên source port JTAG
```

## Các kênh PC↔board (không conflict, 2 cáp độc lập)

| Kênh | Cáp | Vai trò | Gói dữ liệu |
|---|---|---|---|
| JTAG | USB-Blaster | điều khiển + realtime latency thấp | point (live), ack, soft-reset; hoặc cả mirror/result nếu không dùng FX2 |
| FX2 | ribbon H2 → CY7C68013A | bulk throughput cao | mirror 108 từ + result 12 từ |

Chi tiết định dạng gói xem `docs/PC_LINK_PROTOCOL.md`.

## Thành phần chính trong FPGA (`rtl/cyclone2_lcd_ml_hw.sv`)

- `xpt2046_reader` / `xpt2046_calibrator` / `touch_frame_adapter` / `touch_capture_top` — chuỗi thu nhận touch
- `ml_inference_scanpipe` — MLP core (weights ở `artifacts/*.mif`, train bằng `tools/train_ml.py`)
- `lcd_live_writer` — hiển thị nét vẽ lên LCD
- `pc_stream_link` + `altsource_probe STRM` — kênh JTAG
- `fx2_pc_link` — kênh FX2 (bật bằng `FX2_ENABLE=1`)
- joystick: k1 submit, k2/k3 clear, k4 shutdown (soft reset từ PC thay thế)
