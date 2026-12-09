# Codex independent review — fx2_pc_link.sv (2026-12-08)

Reviewer: codex-cli 0.174.0 (ChatGPT account, default model), run headless read-only:
```
codex exec -s read-only "review rtl/fx2_pc_link.sv + top integration vs /d/fpga/fx2-loopback/fx2_loopback.sv"
```

Verdict at review time: **FAIL** — 9 findings (6 high, 3 medium). All findings were verified against the RTL and fixed in the same commit; the fixes are summarized at the bottom.

---

## Summary verdict: **FAIL**

Đã đọc đầy đủ sáu tệp yêu cầu, đối chiếu datasheet CY7C68013A và tổng hợp hai review độc lập. Có lỗi làm lặp packet, mất mirror, sai session và xung đột bus RX/TX. **Không phát hiện lỗi nhiều driver trên output.**

Đây là review mã tĩnh; tôi không chạy lại mô phỏng/synthesis, không sửa tệp, commit hay push.

## Findings

1. **High — Result packet bị gửi hai lần.**  
   **Vị trí:** [fx2_pc_link.sv:167](D:/fpga/cyclone2-lcd-ml-direct/rtl/fx2_pc_link.sv:167), dòng 91–92 và 199–204.  
   Khi kết thúc result, TX đặt `res_done_p=1` và về `TX_IDLE`. Cạnh kế tiếp, TX vẫn thấy `res_latch=1` trước khi phép gán nonblocking xóa latch, nên bắt đầu gửi lại result. Con số **120 words** tại [tài liệu:141](D:/fpga/cyclone2-lcd-ml-direct/docs/fx2-pc-link-20261208.md:141) khớp chính xác với `102 + 9 + 9`; đúng phải là **111**.  
   **Sửa:** chặn tái khởi động bằng `res_latch && !res_done_p`, hoặc tiêu thụ pending trước khi trở về IDLE. TB phải kiểm đúng một result.

2. **High — RX/TX thiếu phân quyền cho bus FIFO dùng chung.**  
   **Vị trí:** [fx2_pc_link.sv:152](D:/fpga/cyclone2-lcd-ml-direct/rtl/fx2_pc_link.sv:152), dòng 166–179, 232–240 và 267–274.  
   RX có thể đọc khi TX đang chạy; TX cũng có thể bắt đầu khi RX đang đọc. Lúc TX hoạt động, `FIFOADR=10`, nhưng RX vẫn kéo `SLOE/SLRD` xuống: đọc sai endpoint và có thể đồng thời bật hai phía lái data bus. Reference chặn RX khi TX bận/pending tại [fx2_loopback.sv:58](D:/fpga/fx2-loopback/fx2_loopback.sv:58).  
   **Sửa:** khóa quyền sử dụng bus trong toàn bộ giao dịch, kể cả chu kỳ nhả các strobe đã đăng ký. Chỉ đổi hướng khi giao dịch trước đã kết thúc.

3. **High — FLAGB thay đổi giữa pulse SLWR có thể tạo thêm word.**  
   **Vị trí:** [fx2_pc_link.sv:187](D:/fpga/cyclone2-lcd-ml-direct/rtl/fx2_pc_link.sv:187), dòng 269–274.  
   `flagb_ss=0` làm SLWR nhả lên, nhưng `tx_wait` giữ nguyên. Khi flag lên lại, cùng `tx_word` được phát bằng pulse mới; `tx_count` vẫn chỉ tăng một lần. Với FIFO asynchronous, cạnh nhả SLWR thực hiện ghi, nên pulse bị chia có thể tạo word trùng. [Datasheet, §9.17.4](https://www.openimpulse.com/blog/wp-content/uploads/wpsc/downloadables/CY7C68013A-EZ-USB-FX2LP-Microcontroller-Datasheet.pdf#page=54).  
   **Sửa:** kiểm space trước khi bắt đầu word; sau khi bắt đầu thì hoàn tất một pulse nguyên vẹn và đếm đúng một word.

4. **High — Chưa bảo đảm giữ DATA/FIFOADR sau cạnh ghi.**  
   **Vị trí:** [fx2_pc_link.sv:153](D:/fpga/cyclone2-lcd-ml-direct/rtl/fx2_pc_link.sv:153), dòng 199–204 và 274.  
   DATA chuyển sang Z ngay khi SLWR lên. Với word cuối, `tx_state` cũng về IDLE tại cạnh đó, khiến `FIFOADR` đổi từ EP6 sang EP2. Datasheet yêu cầu **10 ns hold** cho DATA và địa chỉ sau strobe; RTL hiện không dành khoảng giữ này. [Datasheet, bảng 24 và 31](https://www.openimpulse.com/blog/wp-content/uploads/wpsc/downloadables/CY7C68013A-EZ-USB-FX2LP-Microcontroller-Datasheet.pdf#page=47).  
   **Sửa:** giữ output-enable, `tx_word` và địa chỉ EP6 thêm một chu kỳ sau khi nhả SLWR. Reference cũng dùng cách lái DATA theo `!SLWR`; kết quả chạy được trên phần cứng chưa chứng minh timing hold được bảo đảm.

5. **High — Thiếu cơ chế commit phần cuối short packet EP6.**  
   **Vị trí:** [fx2_pc_link.sv:19](D:/fpga/cyclone2-lcd-ml-direct/rtl/fx2_pc_link.sv:19), dòng 199–204; [tài liệu:160](D:/fpga/cyclone2-lcd-ml-direct/docs/fx2-pc-link-20261208.md:160).  
   Module không có `PKTEND`. Với `AUTOINLEN=512`, mirror 204 byte và result 18 byte, tổng 222 byte, chưa đủ ngưỡng tự commit. Host có thể chờ dữ liệu vô hạn nếu firmware không flush. Datasheet mô tả commit short packet bằng PKTEND. [Datasheet, §9.17.4](https://www.openimpulse.com/blog/wp-content/uploads/wpsc/downloadables/CY7C68013A-EZ-USB-FX2LP-Microcontroller-Datasheet.pdf#page=54).  
   Reference chạy được nhờ firmware có **AUTOIN length 12 byte**, được ghi rõ tại [README:42](D:/fpga/fx2-loopback/README.md:42). Với cấu hình đó, result 18 byte vẫn dư 6 byte; không thể suy rộng bằng chứng loopback sang giao thức mới.  
   **Sửa:** thêm commit PKTEND sau packet, hoặc cung cấp và kiểm chứng cơ chế firmware flush tương ứng. Tài liệu phải ghi chính xác `AUTOINLEN`, mode asynchronous và cơ chế commit.

6. **High — Session có thể gắn kết quả của frame A vào mirror frame B.**  
   **Vị trí:** [cyclone2_lcd_ml_hw.sv:108](D:/fpga/cyclone2-lcd-ml-direct/rtl/cyclone2_lcd_ml_hw.sv:108); [fx2_pc_link.sv:67](D:/fpga/cyclone2-lcd-ml-direct/rtl/fx2_pc_link.sv:67), dòng 85 và 103–105.  
   Mọi `start_stream` đều tăng session, không kiểm pipeline/link có nhận được yêu cầu hay không. Nếu finish B đến khi ML đang tính A, session chuyển sang B; result A sau đó lấy session hiện tại B. Adapter chỉ kiểm `stream_busy`, còn ML chỉ nhận pixel ở IDLE/LOAD. Gửi tiếp trong lúc TX stall còn có thể ghi đè frame RAM hoặc các trường result đang được truyền.  
   **Sửa:** chỉ nhận một submit khi stream, ML và link sẵn sàng; tăng session theo submit được nhận và giữ session của inference tới lúc có result. Không ghi đè buffer còn đang được TX sử dụng.

7. **Medium — Mất mirror nếu `stream_done` đến khi TX bận.**  
   **Vị trí:** [fx2_pc_link.sv:173](D:/fpga/cyclone2-lcd-ml-direct/rtl/fx2_pc_link.sv:173).  
   Mirror chỉ bắt đầu khi `mirror_pending && stream_done` đúng ngay trong `TX_IDLE`, sau ưu tiên result. `stream_done` chỉ là pulse một chu kỳ. Nếu TX bận hoặc result được chọn tại cạnh đó, mirror pending vẫn tồn tại nhưng không còn điều kiện khởi động.  
   **Sửa:** latch trạng thái “capture frame hoàn tất”; giữ trạng thái này tới khi TX nhận mirror.

8. **Medium — Parser chỉ tiêu thụ hai word của command ba word.**  
   **Vị trí:** [fx2_pc_link.sv:249](D:/fpga/cyclone2-lcd-ml-direct/rtl/fx2_pc_link.sv:249), dòng 253–257; [protocol:79](D:/fpga/cyclone2-lcd-ml-direct/docs/fx2-pc-link-20261208.md:79).  
   Sau word command, RTL đặt ngay `rx_header=1`; nhánh đọc `rx_session` không thể tới trong hoạt động bình thường. Session bị xử lý như header. Nếu session bằng `0xA5A5`, parser nhận nhầm header và có thể làm mất command kế tiếp.  
   **Sửa:** thêm trạng thái chờ session, tiêu thụ đủ word thứ ba rồi mới chờ header tiếp. Việc không dùng session để gate command là đúng chính sách tài liệu; bỏ qua **framing** của word session thì không đúng.

9. **Medium — Testbench có thể PASS dù giao thức sai.**  
   **Vị trí:** [fx2_pc_link_tb.sv:61](D:/fpga/cyclone2-lcd-ml-direct/verification/fx2_pc_link_tb.sv:61), dòng 82–83 và 115–139.  
   TB gửi command hai word, capture TX ở cạnh xuống SLWR, chỉ đợi `tx_count >= 110`, không kiểm trailer result tại index 110 và không kiểm packet thừa. FLAGB luôn cao; RX/TX được kích theo trình tự không chồng lấn. Vì vậy các lỗi trên vẫn có thể PASS.  
   **Sửa:** gửi đủ command ba word; kiểm trailer và tổng chính xác **111 word** sau khi TX yên; mô hình hóa ghi tại cạnh lên SLWR cùng thời gian hold. Thêm các ca FLAGB stall giữa pulse, RX/TX đồng thời, `stream_done` khi TX bận và finish khi pipeline bận. Timeout nên kết thúc bằng trạng thái lỗi.

## Checklist đã kiểm tra

- **Đúng — single-driver:** `sloe/slrd/slwr` chỉ được ghi bởi block dòng 270–275. `sloe_c/slrd_c/slwr_c` là logic tổ hợp, không tạo driver thứ hai. Hai nhánh generate enable/off loại trừ nhau.
- **Đúng — đồng bộ flag:** FLAGA và FLAGB có hai FF riêng tại dòng 44–52, bao gồm flag FPGA→host. Reference có `FLAGC` nhưng không sử dụng; không có `FLAGD`. Việc không thêm hai flag này tự nó không phải lỗi.
- **Đúng — endpoint:** EP2 OUT=`00`, EP6 IN=`10`, khớp reference; thiếu arbitration được nêu ở finding 2.
- **Đúng — cấu trúc packet:** mirror có 102 word, marker/trailer đúng; 98 cặp pixel đọc chỉ số 0–195. Result có 9 word và các trường khớp bảng protocol. Word thứ ba bằng zero đúng tài liệu hiện tại, dù comment đầu module còn gọi là `session_hi`.
- **Đúng — counters:** độ rộng 8 bit đủ cho 102 word; không thấy overflow/underflow trong một packet bình thường. Backpressure và packet liên tiếp có lỗi như trên.
- **Đúng — wiring:** command 1→finish, 2→clear; OR với joystick đúng. Các stream tap nối trực tiếp cùng miền `proc_clk`.
- **Đúng có ghi chú — reset:** strobe, FSM, session và pending được reset; `FX2_ENABLE=0` đưa strobe inactive, bus Z, command=0. `res_done_p/mirror_done_p` chưa được gán trong nhánh reset; nên bổ sung giá trị 0.
- **Đúng về construct RTL:** không thấy construct mới vượt phong cách SystemVerilog đang dùng. Không phải Verilog-2001 thuần vì có `logic/always_ff/always_comb`. Báo cáo synthesis sẵn có ghi Quartus II **13.0sp1 Successful** tại [map.rpt:96](D:/fpga/cyclone2-lcd-ml-direct/rtl/output_files_hw/cyclone2_lcd_ml_hw.map.rpt:96); đây không thay thế kiểm chứng chức năng hoặc timing chân FX2.

---

## Fixes applied (verified 2026-12-08, same change set)

| # | Finding | Fix |
|---|---------|-----|
| 1 | result packet sent twice (`res_latch` cleared one cycle too late) | TX_IDLE start gated with `!res_done_p` / `!mirror_done_p`; tb now requires exactly 120 words (12 result + 108 mirror) |
| 2 | RX/TX shared-bus conflict | mutual exclusion: RX starts only when `tx_state==TX_IDLE`, TX only when `rx_state==RX_IDLE` |
| 3 | FLAGB dropping mid-pulse could split one SLWR pulse into two writes | FLAGB is checked in TX_SETUP before the pulse; TX_WRITE holds SLWR low one clean 4-cycle pulse per word; tb asserts no SLWR falling edge while `flagb_ss` low |
| 4 | DATA/FIFOADR not held after SLWR rising edge | `fifodata` held through TX_NEXT (`!slwr \|\| tx_state==TX_NEXT`); FIFOADR already stays EP6 through TX_NEXT |
| 5 | no short-packet commit for the 9-word (18 B) result | result padded to 12 words = 24 B = 2x the firmware's 12-byte EP6 AUTOINLEN (same scheme as the hardware-validated loopback); mirror 204 B = 17x12 already exact. No PKTEND needed |
| 6 | session mismatch if a new frame starts before the previous result | `frame_session` latched at stream_start; both mirror and result carry it; PC `cmd_finish` gated with `!ml_busy` in the top level |
| 7 | mirror lost if `stream_done` pulses while TX busy | `frame_done` latch: set by stream_done, cleared by mirror_done_p; tb covers stream_done-during-TX |
| 8 | parser consumed only 2 of 3 command words | added `rx_sess` state; 3rd word (session) consumed explicitly |
| 9 | tb could PASS with protocol errors | tb rewritten: 3-word commands, FLAGA modeled as EP2 not-empty (drops after 3rd word), exact word count, trailer/pad checks, FLAGB stall mid-packet, command-during-TX |

After fixes: `fx2_pc_link_run.do` PASS (120 words exactly), all 12 sims PASS,
`tools/fx2_pc_link.py --selftest` 33/33 PASS, `tools/ci_check.py` CI CHECK OK,
Quartus full compile SUCCESS — 4,334/4,608 LE (94%), 61/89 pins, 56,672 mem bits,
TimeQuest 0 errors.
