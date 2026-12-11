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
module pc_stream_link #(parameter integer PACKETS_ENABLE = 1) (
    input  logic        clk,
    input  logic        reset_n,
    // pipeline taps (same as the FX2 link)
    input  logic        stream_start,
    input  logic        stream_done,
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
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            mirror_pending <= 1'b0; frame_done <= 1'b0;
        end else if (mirror_done_p) begin
            mirror_pending <= 1'b0; frame_done <= 1'b0;
        end else if (stream_start && !frame_active) begin
            mirror_pending <= 1'b1;
        end else if (stream_done) begin
            frame_done <= 1'b1;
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

    // ---- point FIFO (register file, depth 4): raw touch points live ----
    logic        p_wr, p_rd, p_empty, p_full;
    logic [17:0] p_q;
    logic [17:0] p_buf [0:3];
    logic [1:0]  wr_ptr, rd_ptr;
    logic [2:0]  p_cnt;
    logic [17:0] last_pt;   // last RECEIVED point (dedupe)
    logic [17:0] last_tx;   // last SENT point (spatial decimation)
    logic [15:0] since_tx;   // samples since last sent point (rate throttle)
    wire [8:0] dx = (point_x > last_tx[8:0]) ? (point_x - last_tx[8:0]) : (last_tx[8:0] - point_x);
    wire [8:0] dy = (point_y > last_tx[17:9]) ? (point_y - last_tx[17:9]) : (last_tx[17:9] - point_y);
    assign p_empty = (p_cnt == 3'd0);
    assign p_full  = (p_cnt >= 3'd2);
    // dedupe + spatial + RATE decimation: resting-pen ADC jitter swings ~8-11 px
    // Manhattan, so a pure >4 px spatial filter still floods the 4-deep FIFO and
    // starves real stroke points (GUI showed only a dot). Sample rate is ~20 kHz;
    // cap the stream at ~10 points/s (2048 samples) unless the pen jumped > 24 px
    // (fast flick -> send immediately). ~30 words/s leaves JTAG headroom for the
    // 108-word mirror + 12-word result packets.
    assign p_wr    = point_valid && !p_full && ({point_y, point_x} != last_pt)
                    && (dx + dy > 9'd24 || since_tx >= 16'd2048);
    assign p_q     = p_buf[rd_ptr];
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            wr_ptr <= 2'd0; rd_ptr <= 2'd0; p_cnt <= 3'd0; last_pt <= 18'h3FFFF; last_tx <= 18'h3FFFF;
            since_tx <= 16'd0;
        end else begin
            if (p_wr) begin p_buf[wr_ptr] <= {point_y, point_x}; wr_ptr <= wr_ptr + 2'd1; last_pt <= {point_y, point_x}; end
            if (point_valid && since_tx < 16'd2048) since_tx <= since_tx + 16'd1;
            if (p_rd) begin last_tx <= p_q; since_tx <= 16'd0; rd_ptr <= rd_ptr + 2'd1; end
            case ({p_wr, p_rd})
                2'b10: p_cnt <= p_cnt + 3'd1;
                2'b01: p_cnt <= p_cnt - 3'd1;
                default: ;
            endcase
        end
    end

    // ---- TX FSM: one packet word at a time, host-acked ----
    localparam ST_IDLE=2'd0, ST_SEND=2'd1;
    localparam [1:0] PKT_MIRROR=2'd0, PKT_RESULT=2'd1, PKT_POINT=2'd2, PKT_JOY=2'd3;
    logic [1:0]  st;
    logic [7:0]  count;      // word index in current packet
    logic [7:0]  total;
    logic [1:0]  pkt;         // current packet type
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
    // next word computed inline (avoid function-in-assign evaluation quirks)
    logic [7:0] cnext;
    assign cnext = count + 8'd1;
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
            PKT_POINT: begin
                case (cnext)
                    8'd0: word_next = 16'h5150;
                    8'd1: word_next = {7'b0, p_q[8:0]};   // x
                    default: word_next = {7'b0, p_q[17:9]}; // y
                endcase
            end
            PKT_JOY: begin
                case (cnext)
                    8'd0: word_next = 16'h4A4A;
                    default: word_next = {11'b0, joy_pressed, joy_ch};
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
            seq <= 16'd0; word_q <= 16'h0000; pix_ptr <= 8'd0; p_rd <= 1'b0; joy_latched <= 8'd0;
            res_done_p <= 1'b0; mirror_done_p <= 1'b0;
        end else begin
            res_done_p <= 1'b0; mirror_done_p <= 1'b0; p_rd <= 1'b0;
            if (joy_event != 8'd0) joy_latched <= joy_latched | joy_event;
            if (st == ST_SEND && pkt == PKT_JOY && count + 8'd1 >= total && ack_ss == seq)
                joy_latched <= 8'd0;
            case (st)
                ST_IDLE: begin
                    if (PACKETS_ENABLE && res_latch && !res_done_p) begin
                        pkt <= PKT_RESULT; total <= 8'd12; count <= 8'd0;
                        word_q <= 16'hC33C; seq <= seq + 16'd1;
                        st <= ST_SEND;
                    end else if (PACKETS_ENABLE && mirror_pending && frame_done && !mirror_done_p) begin
                        pkt <= PKT_MIRROR; total <= 8'd108; count <= 8'd0;
                        pix_ptr <= 8'd0;
                        word_q <= 16'h5AA5; seq <= seq + 16'd1;
                        st <= ST_SEND;
                    end else if (joy_latched != 8'd0) begin
                        // joystick event packet: 0x4A4A, channel
                        pkt <= PKT_JOY; total <= 8'd2; count <= 8'd0;
                        word_q <= 16'h4A4A; seq <= seq + 16'd1;
                        st <= ST_SEND;
                    end else if (!p_empty) begin
                        // live point packet: 0x5150, x, y
                        pkt <= PKT_POINT; total <= 8'd3; count <= 8'd0;
                        word_q <= 16'h5150; seq <= seq + 16'd1;
                        st <= ST_SEND;
                    end
                end
                ST_SEND: begin
                    if (ack_ss == seq) begin
                        if (count + 8'd1 >= total) begin
                            count <= 8'd0; st <= ST_IDLE;
                            if (pkt == PKT_MIRROR) mirror_done_p <= 1'b1;
                            else if (pkt == PKT_RESULT) res_done_p <= 1'b1;
                            else p_rd <= 1'b1; // pop the point after its last word
                        end else begin
                            count <= count + 8'd1;
                            pix_ptr <= pix_next;
                            word_q <= word_next;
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
