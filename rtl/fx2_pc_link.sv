// FX2 (CY7C68013A) slave-FIFO PC link for the direct LCD/ML design.
// Transport reuses the hardware-validated fx2-loopback handshake (EP2 OUT =
// 00 for PC->FPGA commands, EP6 IN = 10 for FPGA->PC packets, FLAGA = EP2
// data-available, FLAGB = EP6 space-available). All FX2 flags are synchronized
// with two flip-flops before use (SPEC section 8).
//
// Packets (16-bit words, little-endian on the wire):
//   frame mirror (FPGA->PC): 0x5AA5, session, 0x0000,
//                            98 words packing 196 4-bit pixels, 0xA55A,
//                            0x0000 x6 (pad)
//                            -> 108 words = 216 bytes
//   result (FPGA->PC):        0xC33C, session, 0x0000,
//                            {accepted, 3'b0, digit}, confidence, margin,
//                            cycles_lo, cycles_hi, 0x3CC3, 0x0000 x3 (pad)
//                            -> 12 words = 24 bytes
//   command (PC->FPGA):       0xA5A5, cmd (0x0001 finish, 0x0002 clear), session
//
// Firmware requirement (same image as the hardware-validated fx2-loopback,
// build/fx2_ml_slavefifo.bix loaded by fx2_load_ram.py): asynchronous
// slave-FIFO mode with EP6 AUTOINLEN = 0x18 = 24 bytes and no PKTEND.
// Both FPGA->PC packet sizes are exact multiples of 24 bytes (216 = 9x24,
// 24 = 1x24), so every packet auto-commits without a short-packet PKTEND.
//
// Bus discipline: EP2 (RX) and EP6 (TX) share the FIFODATA/FIFOADR pins, so
// the RX and TX engines are mutually exclusive - RX only starts when the TX
// engine is idle and vice versa. Each SLWR pulse is one clean low pulse per
// word (FLAGB is checked before the pulse starts, not during it), and the
// data/address are held one extra cycle after SLWR rises for the FX2 hold
// time.
module fx2_pc_link #(
    parameter integer CLK_HZ = 5_000_000
) (
    input  logic        clk,
    input  logic        reset_n,
    // FX2 slave FIFO pins
    input  logic        flaga,          // EP2 OUT has data from PC (active high)
    input  logic        flagb,          // EP6 IN has space (active high)
    output logic        sloe,
    output logic        slrd,
    output logic        slwr,
    output logic [1:0]  fifoadr,
    inout  wire  [15:0] fifodata,
    // control/data from the LCD/ML pipeline
    input  logic        stream_start,   // pulse: frame frozen, begin capture
    input  logic        stream_done,    // pulse: 196 pixels streamed to ML
    input  logic        input_frame_valid,
    input  logic [7:0]  input_pixel_index,
    input  logic [3:0]  input_pixel,
    input  logic        result_valid,
    input  logic        result_accepted,
    input  logic [3:0]  result_digit,
    input  logic [7:0]  result_confidence,
    input  logic [15:0] result_margin,
    input  logic [31:0] result_cycles,
    output logic [15:0] session_id,
    output logic        cmd_finish,
    output logic        cmd_clear
);
    // 2-FF synchronizers for asynchronous FX2 flags
    logic flaga_s, flaga_ss, flagb_s, flagb_ss;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            flaga_s <= 1'b0; flaga_ss <= 1'b0;
            flagb_s <= 1'b0; flagb_ss <= 1'b0;
        end else begin
            flaga_s <= flaga; flaga_ss <= flaga_s;
            flagb_s <= flagb; flagb_ss <= flagb_s;
        end
    end

    logic res_done_p, mirror_done_p; // one-cycle pulses from the TX engine
    logic [7:0]  pix_ptr;       // next pixel pair index for mirror words
    // captured 14x14 frame for the mirror packet (196 x 4 bits)
    logic [3:0] frame_ram [0:195];
    always_ff @(posedge clk) begin
        if (input_frame_valid)
            frame_ram[input_pixel_index] <= input_pixel;
    end

    // session counter: increments on every ACCEPTED stream start. frame_active
    // is set when a frame capture starts and cleared when its mirror packet
    // completes, so a second stream_start while a frame is in flight cannot
    // overwrite frame_session/frame_ram ownership. The result therefore always
    // carries the session of the frame that produced it.
    logic [15:0] session_q;
    logic [15:0] frame_session;
    logic        frame_active;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            session_q <= 16'd0;
            frame_session <= 16'd0;
            frame_active <= 1'b0;
        end else if (mirror_done_p) begin
            frame_active <= 1'b0;
        end else if (stream_start && !frame_active) begin
            session_q <= session_q + 16'd1;
            frame_session <= session_q + 16'd1;
            frame_active <= 1'b1;
        end
    end
    assign session_id = session_q;

    // frame capture complete latch: set by the stream_done pulse, cleared by
    // the TX engine when the mirror packet completes. This decouples the
    // one-cycle stream_done pulse from TX engine availability.
    logic frame_done;

    // latched result for the result packet
    logic        res_latch;
    logic [15:0] res_session;
    logic [3:0]  res_digit;
    logic        res_accepted;
    logic [7:0]  res_confidence;
    logic [15:0] res_margin;
    logic [31:0] res_cycles;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            res_latch <= 1'b0;
            res_session <= 16'd0;
            res_digit <= 4'd0;
            res_accepted <= 1'b0;
            res_confidence <= 8'd0;
            res_margin <= 16'd0;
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

    // mirror request: set when a frame capture starts; cleared by the TX
    // engine when the mirror packet completes
    logic mirror_pending;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            mirror_pending <= 1'b0;
            frame_done <= 1'b0;
        end else if (mirror_done_p) begin
            mirror_pending <= 1'b0;
            frame_done <= 1'b0;
        end else if (stream_start && !frame_active) begin
            mirror_pending <= 1'b1;
        end else if (stream_done) begin
            frame_done <= 1'b1;
        end
    end

    // ---------------- RX engine state (declared early: the TX engine
    // ---------------- arbitrates against rx_state) ----------------
    localparam RX_IDLE=2'd0, RX_WAIT=2'd1, RX_READ=2'd2;
    logic [1:0] rx_state;
    logic [5:0] rx_wait;
    logic [15:0] rx_word;
    logic rx_header;   // next word is header 0xA5A5
    logic rx_cmd;      // next word is command
    logic rx_sess;     // next word is session (3rd word of command packet)
    logic [15:0] rx_session;

    // ---------------- TX engine (EP6 IN) ----------------
    localparam TX_IDLE=2'd0, TX_SETUP=2'd1, TX_WRITE=2'd2, TX_NEXT=2'd3;
    logic [1:0]  tx_state;
    logic [7:0]  tx_count;      // words sent in current packet
    logic [15:0] tx_word;
    logic [15:0] tx_data;
    logic [7:0]  tx_total;      // packet length in words
    logic        tx_is_mirror;

    // packet word select
    always_comb begin
        tx_data = 16'h0000;
        if (tx_is_mirror) begin
            case (tx_count)
                8'd0:  tx_data = 16'h5AA5;
                8'd1:  tx_data = frame_session;
                8'd2:  tx_data = 16'd0; // reserved
                default: begin
                    if (tx_count <= 8'd100) begin
                        tx_data = {frame_ram[pix_ptr+8'd1], frame_ram[pix_ptr]};
                    end else if (tx_count == 8'd101) begin
                        tx_data = 16'hA55A;
                    end
                end
            endcase
        end else begin
            case (tx_count)
                8'd0:  tx_data = 16'hC33C;
                8'd1:  tx_data = res_session;
                8'd2:  tx_data = 16'd0;
                8'd3:  tx_data = {res_accepted, 3'b0, res_digit};
                8'd4:  tx_data = {8'b0, res_confidence};
                8'd5:  tx_data = res_margin;
                8'd6:  tx_data = res_cycles[15:0];
                8'd7:  tx_data = res_cycles[31:16];
                8'd8:  tx_data = 16'h3CC3;
                default: tx_data = 16'h0000; // pad words 9..11 (24-byte packet)
            endcase
        end
    end

    logic [2:0] tx_wait;
    // EP6 while the TX engine owns the bus; EP2 otherwise. Stays EP6 through
    // TX_NEXT so the address is held after the last SLWR rising edge.
    assign fifoadr = (tx_state != TX_IDLE) ? 2'b10 : 2'b00;
    // data driven while SLWR is low and held one extra cycle (TX_NEXT) after
    // SLWR rises to satisfy the FX2 data/address hold time
    assign fifodata = (!slwr || tx_state == TX_NEXT) ? tx_word : 16'hzzzz;

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            tx_state <= TX_IDLE;
            tx_count <= 8'd0;
            tx_wait <= 3'd0;
            tx_word <= 16'h0000;
            tx_total <= 8'd0;
            tx_is_mirror <= 1'b0;
            pix_ptr <= 8'd0;
            res_done_p <= 1'b0;
            mirror_done_p <= 1'b0;
        end else begin
            res_done_p <= 1'b0; mirror_done_p <= 1'b0;
            case (tx_state)
                TX_IDLE: begin
                    // bus arbitration: never start TX while RX owns the bus.
                    // !res_done_p/!mirror_done_p prevent re-sending the packet
                    // on the cycle the done pulse clears the pending flag.
                    if (res_latch && !res_done_p && rx_state == RX_IDLE) begin
                        tx_is_mirror <= 1'b0;
                        tx_total <= 8'd12;
                        tx_count <= 8'd0;
                        tx_word <= 16'hC33C;
                        tx_state <= TX_SETUP;
                    end else if (mirror_pending && frame_done && !mirror_done_p
                                 && rx_state == RX_IDLE) begin
                        tx_is_mirror <= 1'b1;
                        tx_total <= 8'd108;
                        tx_count <= 8'd0;
                        pix_ptr <= 8'd0;
                        tx_word <= 16'h5AA5;
                        tx_state <= TX_SETUP;
                    end
                end
                TX_SETUP: begin
                    // wait for EP6 space before starting the SLWR pulse, so
                    // FLAGB can never split one word into two writes
                    if (flagb_ss) begin
                        tx_wait <= 3'd0;
                        tx_word <= tx_data;
                        tx_state <= TX_WRITE;
                    end
                end
                TX_WRITE: begin
                    // one clean SLWR-low pulse per word (at least 4 clk
                    // cycles); the FX2 runs on its own IFCLK so a one-cycle
                    // pulse can be missed. The pulse is only released once
                    // FLAGB still reports space at the end, so the word is
                    // never dropped when the EP6 buffer fills mid-packet.
                    tx_word <= tx_data;
                    if (tx_wait == 3'd3 && flagb_ss) begin
                        tx_wait <= 3'd0;
                        tx_state <= TX_NEXT;
                    end else if (tx_wait != 3'd3) begin
                        tx_wait <= tx_wait + 3'd1;
                    end
                end
                TX_NEXT: begin
                    if (tx_count + 8'd1 >= tx_total) begin
                        tx_count <= 8'd0;
                        tx_state <= TX_IDLE;
                        if (tx_is_mirror) mirror_done_p <= 1'b1;
                        else res_done_p <= 1'b1;
                    end else begin
                        tx_count <= tx_count + 8'd1;
                        if (tx_is_mirror && tx_count >= 8'd3) pix_ptr <= pix_ptr + 8'd2;
                        tx_state <= TX_SETUP;
                    end
                end
                default: tx_state <= TX_IDLE;
            endcase
        end
    end

    // ---------------- RX engine (EP2 OUT, commands) ----------------
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            rx_state <= RX_IDLE; rx_wait <= 6'd0; rx_word <= 16'd0;
            rx_header <= 1'b1; rx_cmd <= 1'b0; rx_sess <= 1'b0;
            rx_session <= 16'd0;
            cmd_finish <= 1'b0; cmd_clear <= 1'b0;
        end else begin
            cmd_finish <= 1'b0; cmd_clear <= 1'b0;
            case (rx_state)
                RX_IDLE: if (flaga_ss && tx_state == TX_IDLE) begin
                    // bus arbitration: never start RX while TX owns the bus
                    rx_wait <= 6'd0;
                    rx_state <= RX_WAIT;
                end
                RX_WAIT: begin
                    if (!flaga_ss) rx_state <= RX_IDLE;
                    else if (rx_wait == 6'd15) begin
                        rx_wait <= 6'd0;
                        rx_state <= RX_READ;
                    end else rx_wait <= rx_wait + 6'd1;
                end
                RX_READ: begin
                    if (rx_wait == 6'd3) begin
                        rx_word <= fifodata;
                        if (rx_header) begin
                            rx_header <= (fifodata != 16'hA5A5);
                            rx_cmd <= (fifodata == 16'hA5A5);
                            rx_sess <= 1'b0;
                        end else if (rx_cmd) begin
                            rx_cmd <= 1'b0;
                            rx_sess <= 1'b1; // consume the session word next
                            if (fifodata == 16'h0001) cmd_finish <= 1'b1;
                            else if (fifodata == 16'h0002) cmd_clear <= 1'b1;
                        end else if (rx_sess) begin
                            rx_sess <= 1'b0;
                            rx_session <= fifodata;
                            rx_header <= 1'b1;
                        end else begin
                            rx_header <= 1'b1; // stray word: discard
                        end
                        rx_state <= RX_IDLE;
                    end else rx_wait <= rx_wait + 6'd1;
                end
                default: rx_state <= RX_IDLE;
            endcase
        end
    end
    // single-driver output registers (Quartus rejects multiple always drivers).
    // RX and TX are mutually exclusive, so at most one strobe is active.
    wire sloe_c = (rx_state == RX_READ);
    wire slrd_c = (rx_state == RX_READ);
    wire slwr_c = (tx_state == TX_WRITE);
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            sloe <= 1'b1; slrd <= 1'b1; slwr <= 1'b1;
        end else begin
            sloe <= ~sloe_c; slrd <= ~slrd_c; slwr <= ~slwr_c;
        end
    end
endmodule
