// PC stream link over JTAG (USB-Blaster), no Nios, no FX2.
// Transport: altsource_probe instance "STRM" (probe_width=32, source_width=16).
//   FPGA->PC: probe_word = {seq[15:0], packet_word[15:0]}; seq increments per word.
//   PC->FPGA ack: host writes the consumed seq onto the 16-bit source port;
//   the FPGA only advances to the next word after ack == seq (no overrun).
//
// Packet framing is identical to the FX2 link (rtl/fx2_pc_link.sv), carried as
// 16-bit words on the probe:
//   mirror: 0x5AA5, session, 0x0000, 98 pixel words, 0xA55A, 6x 0x0000 pad
//           -> 108 words
//   result: 0xC33C, session, 0x0000, {accepted,3'b0,digit}, confidence, margin,
//           cycles_lo, cycles_hi, 0x3CC3, 3x 0x0000 pad -> 12 words
//   (host->FPGA commands via the source port are not needed; finish/clear come
//    from the joystick)
module pc_stream_link #(parameter integer PACKETS_ENABLE = 1,
                       parameter integer ACK_WINDOW = 16) (
    input  logic        clk,
    input  logic        reset_n,
    // pipeline taps (same as the FX2 link)
    input  logic        stream_start,
    input  logic        stream_done,
    input  logic        stream_busy,   // adapter stream window (same net the 14x14 frame uses)
    input  logic        input_frame_valid,
    input  logic [7:0]  input_pixel_index,
    input  logic [3:0]  input_pixel,
    input  logic        result_valid,
    input  logic        result_accepted,
    input  logic [3:0]  result_digit,
    input  logic [7:0]  result_confidence,
    input  logic [15:0] result_margin,
    input  logic [31:0] result_cycles,
    // raw touch points for the live 320x240 PC view (point packet 0x5150,x,y)
    input  logic        point_valid,
    input  logic [8:0]  point_x,
    input  logic [8:0]  point_y,
    // one-hot pulse on joystick channel falling edge (joy packet 0x4A4A,ch)
    input  logic [7:0]  joy_event,  // [3:0]=press edges, [7:4]=release edges
    // JTAG probe/source ports
    output logic [31:0] probe_word,   // {seq, word}
    input  logic [15:0] ack_src,        // host-written seq echo
    // debug tap (read via the DBG source probe): {3'b0, seq[15:0], count[4:0],
    //   st[1:0], mirror_pending, frame_done, res_latch, reset_n}
    output logic [31:0] dbg
);
    // 2-FF sync for the host-written ack (JTAG clock domain -> proc_clk)
    logic [15:0] ack_s, ack_ss;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin ack_s <= 16'd0; ack_ss <= 16'd0; end
        else begin ack_s <= ack_src; ack_ss <= ack_s; end
    end

    // frame capture RAM (196 x 4 bits) and session bookkeeping
    logic [3:0] frame_ram [0:195];
    always_ff @(posedge clk) begin
        if (PACKETS_ENABLE && input_frame_valid)
            frame_ram[input_pixel_index] <= input_pixel;
    end

    // 80x60 (4x4 downsampled) 1-bit DISPLAY frame for the PC: 304 x 16-bit
    // words = 2 M4K blocks (explicit altsyncram: plain array with RMW would not
    // infer to M4K). Port A: write (clear FSM or 3-cycle point RMW);
    // port B: async-style registered read for the TX engine.
    // Written from the live point stream, streamed as PKT_BIG chunks
    // (0x5B5B, single 79-word packet) after the 14x14 mirror on submit.
    // ML core still only sees the 14x14 frame_ram.
    logic [8:0]  big_clear_cnt;
    logic        big_clearing;
    // same display orientation as the 14x14 frame (cell = (MAX-mx)*ROWS + my):
    // stored as 80 rows x 60 cols, drawn by the GUI as pixels[r*60+c]
    wire [12:0] big_idx = ({3'b0, (8'd79 - point_x[8:2])} * 8'd60) + {4'b0, point_y[8:2]};
    // single-port RAM pattern (inferred as 2x M4K): registered read output
    // big_q, plain writes only (RMW split over 3 cycles via big_wr_st)
    logic [15:0] big_ram [0:303];  // 80x60 1-bit = 4800 bits = 2 M4K
    logic [15:0] big_q;
    logic [8:0]  big_rd_addr;
    logic        big_wr_we;
    logic [8:0]  big_wr_addr;
    logic [15:0] big_wr_data;
    logic [1:0]  big_wr_st;
    logic        big_pend_v;      // one-deep pending point during the 3-cycle RMW
    logic [12:0] big_pend_idx;
    logic [12:0] big_pend_store;  // index whose bit is written at the RMW commit cycle
    // same enable as the 14x14 adapter frame (point_valid && !stream_busy) so the
    // 80x60 buffer always holds exactly the same points as the ML frame
    wire big_pt_write = PACKETS_ENABLE && point_valid && !stream_busy && point_x < 9'd320 && point_y < 9'd240
                        && {point_y, point_x} != 18'd0;

    logic [15:0] session_q, frame_session;
    logic        frame_active;
    logic        res_done_p, mirror_done_p;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            session_q <= 16'd0; frame_session <= 16'd0; frame_active <= 1'b0;
        end else if (mirror_done_p) begin
            frame_active <= 1'b0;
        end else if (stream_start && !frame_active) begin
            session_q <= session_q + 16'd1;
            frame_session <= session_q + 16'd1;
            frame_active <= 1'b1;
        end
    end

    logic mirror_pending, frame_done;
    logic big_pending, mirror_sent, big_done_p;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            mirror_pending <= 1'b0; frame_done <= 1'b0;
            big_pending <= 1'b0; mirror_sent <= 1'b0;
            big_clearing <= 1'b1; big_clear_cnt <= 9'd0;
        end else begin
            if (big_clearing) begin
                if (big_clear_cnt == 9'd303) begin big_clearing <= 1'b0; big_clear_cnt <= 9'd0; end
                else big_clear_cnt <= big_clear_cnt + 9'd1;
            end else if (PACKETS_ENABLE && (joy_event[1] || joy_event[2])) begin
                // clear exactly like the adapter frame (clear_frame), never on submit
                big_clearing <= 1'b1; big_clear_cnt <= 9'd0;
            end
            if (mirror_done_p) begin
                mirror_pending <= 1'b0; mirror_sent <= 1'b1;
            end else if (stream_start && !frame_active) begin
                mirror_pending <= 1'b1; big_pending <= 1'b1; frame_done <= 1'b0;
            end else if (stream_done) begin
                frame_done <= 1'b1;
            end
            if (big_done_p) begin big_pending <= 1'b0; mirror_sent <= 1'b0; end
        end
    end

    logic        res_latch;
    logic [15:0] res_session;
    logic [3:0]  res_digit;
    logic        res_accepted;
    logic [7:0]  res_confidence;
    logic [15:0] res_margin;
    logic [31:0] res_cycles;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            res_latch <= 1'b0; res_session <= 16'd0; res_digit <= 4'd0;
            res_accepted <= 1'b0; res_confidence <= 8'd0; res_margin <= 16'd0;
            res_cycles <= 32'd0;
        end else if (result_valid) begin
            res_latch <= 1'b1;
            res_session <= frame_session;
            res_digit <= result_digit;
            res_accepted <= result_accepted;
            res_confidence <= result_confidence;
            res_margin <= result_margin;
            res_cycles <= result_cycles;
        end else if (res_done_p)
            res_latch <= 1'b0;
    end

    // Live point FIFO removed: the host-acked JTAG probe sustains only ~15
    // words/s (~5 points/s), so live points could never show a dense stroke
    // anyway. The PC gets the drawing as the 40x30 display frame (PKT_BIG)
    // sent on submit. point_valid is still used to fill big_ram.

    // ---- TX FSM: one packet word at a time, host-acked with a window ----
    // window_ok: FPGA may keep up to ACK_WINDOW words in flight (seq - ack_ss),
    // the host acks in batches -> far fewer JTAG round trips per word.
    localparam ST_IDLE=2'd0, ST_SEND=2'd1;
    localparam [1:0] PKT_MIRROR=2'd0, PKT_RESULT=2'd1, PKT_JOY=2'd3;
    localparam [2:0] PKT_BIG=3'd4;
    logic [1:0]  st;
    logic [7:0]  count;      // word index in current packet
    logic [7:0]  total;
    logic [2:0]  pkt;         // current packet type
    logic [1:0]  big_chunk;   // which 156-word chunk of the 80x60 frame is being sent
    wire big_sending = (st == ST_SEND) && (pkt == 3'd4);
    logic [15:0] seq;
    logic [15:0] word_q;
    logic [7:0]  pix_ptr;


    logic [7:0] joy_latched;
    logic [1:0] joy_ch;
    logic joy_pressed;
    always_comb begin
        if (joy_latched[0]) begin joy_ch = 2'd0; joy_pressed = 1'b1; end
        else if (joy_latched[1]) begin joy_ch = 2'd1; joy_pressed = 1'b1; end
        else if (joy_latched[2]) begin joy_ch = 2'd2; joy_pressed = 1'b1; end
        else if (joy_latched[3]) begin joy_ch = 2'd3; joy_pressed = 1'b1; end
        else if (joy_latched[4]) begin joy_ch = 2'd0; joy_pressed = 1'b0; end
        else if (joy_latched[5]) begin joy_ch = 2'd1; joy_pressed = 1'b0; end
        else if (joy_latched[6]) begin joy_ch = 2'd2; joy_pressed = 1'b0; end
        else begin joy_ch = 2'd3; joy_pressed = 1'b0; end
    end
    logic [15:0] word_next;      // word at count+1
    logic [7:0]  pix_next;
    assign pix_next  = (pkt == PKT_MIRROR && count >= 8'd3) ? pix_ptr + 8'd2 : pix_ptr;
    // windowed ack: allow up to ACK_WINDOW words in flight (seq - ack_ss)
    // NOTE: windowed ack does NOT work with this probe: the host sees only the
    // latest sample (no buffer), so sending ahead of the host read just loses
    // words. Per-word ack (ack_ss == seq) is required.
    wire window_ok = (ack_ss == seq);
    // next word computed inline (avoid function-in-assign evaluation quirks)
    logic [7:0] cnext;
    assign cnext = count + 8'd1;
    // address of the data word currently being emitted (packet positions cnext=3..154
    // carry big_ram[base + cnext - 3]); see the big_sending read-address note below
    wire [8:0] big_word_idx = (big_chunk == 2'd1 ? 9'd152 : 9'd0) + (cnext - 8'd3);
    always_comb begin
        word_next = 16'h0000;
        case (pkt)
            PKT_MIRROR: begin
                case (cnext)
                    8'd0:  word_next = 16'h5AA5;
                    8'd1:  word_next = frame_session;
                    8'd2:  word_next = 16'd0;
                    default: begin
                        if (cnext <= 8'd100) word_next = {frame_ram[pix_next+8'd1], frame_ram[pix_next]};
                        else if (cnext == 8'd101) word_next = 16'hA55A;
                    end
                endcase
            end
            PKT_JOY: begin
                case (cnext)
                    8'd0: word_next = 16'h4A4A;
                    default: word_next = {11'b0, joy_pressed, joy_ch};
                endcase
            end
            3'd4: begin // PKT_BIG: 80x60 display frame, 2 chunks x 156 words
                case (cnext)
                    8'd0:  word_next = 16'h5B5B;
                    8'd1:  word_next = frame_session;
                    8'd2:  word_next = {8'b0, big_chunk, 6'b0};
                    8'd155: word_next = 16'hB5B5;
                    default: word_next = (cnext >= 8'd3 && cnext <= 8'd154) ? big_q : 16'h0000;
                endcase
            end
            default: begin // PKT_RESULT
                case (cnext)
                    8'd0:  word_next = 16'hC33C;
                    8'd1:  word_next = res_session;
                    8'd2:  word_next = 16'd0;
                    8'd3:  word_next = {res_accepted, 3'b0, res_digit};
                    8'd4:  word_next = {8'b0, res_confidence};
                    8'd5:  word_next = res_margin;
                    8'd6:  word_next = res_cycles[15:0];
                    8'd7:  word_next = res_cycles[31:16];
                    8'd8:  word_next = 16'h3CC3;
                    default: word_next = 16'h0000;
                endcase
            end
        endcase
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            st <= ST_IDLE; count <= 8'd0; total <= 8'd0; pkt <= PKT_MIRROR;
            seq <= 16'd0; word_q <= 16'h0000; pix_ptr <= 8'd0; joy_latched <= 8'd0;
            res_done_p <= 1'b0; mirror_done_p <= 1'b0; big_done_p <= 1'b0; big_chunk <= 2'd0;
            big_q <= 16'h0000; big_rd_addr <= 9'd0; big_wr_we <= 1'b0; big_wr_addr <= 9'd0;
            big_pend_v <= 1'b0; big_pend_idx <= 13'd0; big_pend_store <= 13'd0;
        end else begin
            res_done_p <= 1'b0; mirror_done_p <= 1'b0; big_done_p <= 1'b0;
            // single-port RAM: registered read + plain write (RMW over 3 cycles)
            big_q <= big_ram[big_rd_addr];
            if (big_wr_we) big_ram[big_wr_addr] <= big_wr_data;
            if (big_clearing) begin
                big_wr_st <= 2'd0; big_wr_we <= 1'b1; big_wr_addr <= big_clear_cnt; big_wr_data <= 16'h0000;
                big_pend_v <= 1'b0;
            end else begin
                // one-deep pending latch (same idea as lcd_live_writer): a point
                // arriving during the 3-cycle RMW is queued, not dropped, so an
                // isolated tap dot is never lost from the 80x60 frame
                if (big_wr_st != 2'd0 && big_pt_write && !big_sending) begin
                    big_pend_v <= 1'b1; big_pend_idx <= big_idx;
                end
                case (big_wr_st)
                    2'd0: begin
                        // pend branch must also wait for !big_sending: the TX prefetch
                        // owns big_rd_addr during sending, starting an RMW then would
                        // corrupt the commit word
                        if (big_pend_v && !big_sending) begin
                            big_wr_st <= 2'd1; big_wr_we <= 1'b0; big_pend_v <= 1'b0;
                            big_wr_addr <= big_pend_idx[12:4]; big_rd_addr <= big_pend_idx[12:4];
                            big_pend_store <= big_pend_idx;
                        end else if (big_pt_write && !big_sending) begin
                            big_wr_st <= 2'd1; big_wr_we <= 1'b0;
                            big_wr_addr <= big_idx[12:4]; big_rd_addr <= big_idx[12:4];
                            big_pend_store <= big_idx;
                        end
                    end
                    2'd1: begin big_wr_st <= 2'd2; big_wr_we <= 1'b0; end
                    default: begin
                        big_wr_st <= 2'd0; big_wr_we <= 1'b1;
                        big_wr_data <= big_q | (16'h0001 << big_pend_store[3:0]);
                    end
                endcase
            end
            // Read address tracks the word being emitted. count only advances after a
            // host ack (window_ok), which takes thousands of JTAG clocks, so between
            // advances big_rd_addr/big_q (2 register stages) always settle on
            // big_word_idx before word_q latches big_q. (The old "prefetch 1 ahead"
            // off-by-one assumed count advanced every clock and shipped the frame
            // shifted by one 16-bit word.)
            if (big_sending)
                big_rd_addr <= big_word_idx;
            if (joy_event != 8'd0) joy_latched <= joy_latched | joy_event;
            if (st == ST_SEND && pkt == PKT_JOY && count + 8'd1 >= total && window_ok)
                joy_latched <= 8'd0;
            // a new session always restarts the big frame at chunk 0, even if a
            // previous send was interrupted with big_chunk left at 1
            if (st == ST_IDLE && stream_start && !frame_active)
                big_chunk <= 2'd0;
            case (st)
                ST_IDLE: begin
                    if (window_ok && PACKETS_ENABLE && res_latch && !res_done_p) begin
                        pkt <= PKT_RESULT; total <= 8'd12; count <= 8'd0;
                        word_q <= 16'hC33C; seq <= seq + 16'd1;
                        st <= ST_SEND;
                    end else if (window_ok && PACKETS_ENABLE && mirror_pending && frame_done && !mirror_done_p) begin
                        pkt <= PKT_MIRROR; total <= 8'd108; count <= 8'd0;
                        pix_ptr <= 8'd0;
                        word_q <= 16'h5AA5; seq <= seq + 16'd1;
                        st <= ST_SEND;
                    end else if (window_ok && PACKETS_ENABLE && big_pending && mirror_sent) begin
                        // after the 14x14 mirror: send the 80x60 display frame (2 chunks)
                        pkt <= 3'd4; total <= 8'd156; count <= 8'd0;
                        word_q <= 16'h5B5B; seq <= seq + 16'd1;
                        st <= ST_SEND;
                    end else if (window_ok && joy_latched != 8'd0) begin
                        // joystick event packet: 0x4A4A, channel
                        pkt <= PKT_JOY; total <= 8'd2; count <= 8'd0;
                        word_q <= 16'h4A4A; seq <= seq + 16'd1;
                        st <= ST_SEND;
                    end
                end
                ST_SEND: begin
                    if (window_ok) begin
                        if (count + 8'd1 >= total) begin
                            count <= 8'd0; st <= ST_IDLE;
                            if (pkt == PKT_MIRROR) mirror_done_p <= 1'b1;
                            else if (pkt == PKT_RESULT) res_done_p <= 1'b1;
                            else if (pkt == 3'd4) begin
                                if (big_chunk == 2'd1) begin big_done_p <= 1'b1; big_chunk <= 2'd0; end
                                else big_chunk <= big_chunk + 2'd1;
                            end
                        end else begin
                            count <= count + 8'd1;
                            pix_ptr <= pix_next;
                            word_q <= (pkt == 3'd4 && cnext >= 8'd3 && cnext <= 8'd154) ? big_q : word_next;
                            seq <= seq + 16'd1;
                        end
                    end
                end
                default: st <= ST_IDLE;
            endcase
        end
    end

    assign probe_word = {seq, word_q};
    assign dbg = {7'b0, seq, st, mirror_pending, frame_done, res_latch,
                  reset_n, count[2:0]};
endmodule
