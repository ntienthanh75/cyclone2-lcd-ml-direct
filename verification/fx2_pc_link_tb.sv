`timescale 1ns/1ps
// Standalone FX2 PC-link testbench. The tb plays the CY7C68013A side:
//  - RX (EP2 OUT): drives 3-word command packets when the DUT asserts SLOE/SLRD low
//  - TX (EP6 IN): captures words on each SLWR falling edge (one word per pulse)
// Verifies:
//  1. PC finish/clear commands (0xA5A5, cmd, session) -> cmd_finish/cmd_clear pulses
//  2. result packet (12 words: 0xC33C .. 0x3CC3 + 3 pad words) - sent exactly once
//  3. mirror packet (108 words: 0x5AA5, session, 0, 98 packed pixel words, 0xA55A, 6 pad)
//  4. mirror still sent when stream_done arrives while TX is busy (frame_done latch)
//  5. RX waits while TX owns the bus (command during mirror transmission)
//  6. FLAGB deasserted mid-packet stalls TX_SETUP without splitting an SLWR pulse
`define RX_IDLE 2'd0
module fx2_pc_link_tb;
    reg clk = 1'b0;
    reg reset_n = 1'b0;
    reg flagb = 1'b1;
    // FLAGA models the EP2 not-empty flag: high while the 3-word command
    // packet is still in the "FIFO", dropped after the 3rd word is read
    reg [2:0] rx_remaining = 3'd0;
    wire flaga = (rx_remaining != 3'd0);
    wire sloe, slrd, slwr;
    wire [1:0] fifoadr;
    wire [15:0] fifodata;

    reg stream_start = 1'b0, stream_done = 1'b0;
    reg input_frame_valid = 1'b0;
    reg [7:0] input_pixel_index = 8'd0;
    reg [3:0] input_pixel = 4'd0;
    reg result_valid = 1'b0, result_accepted = 1'b0;
    reg [3:0] result_digit = 4'd0;
    reg [7:0] result_confidence = 8'd0;
    reg [15:0] result_margin = 16'd0;
    reg [31:0] result_cycles = 32'd0;
    wire [15:0] session_id;
    wire cmd_finish, cmd_clear;

    always #10 clk = ~clk;

    fx2_pc_link dut (
        .clk(clk), .reset_n(reset_n),
        .flaga(flaga), .flagb(flagb),
        .sloe(sloe), .slrd(slrd), .slwr(slwr),
        .fifoadr(fifoadr), .fifodata(fifodata),
        .stream_start(stream_start), .stream_done(stream_done),
        .input_frame_valid(input_frame_valid),
        .input_pixel_index(input_pixel_index), .input_pixel(input_pixel),
        .result_valid(result_valid), .result_accepted(result_accepted),
        .result_digit(result_digit), .result_confidence(result_confidence),
        .result_margin(result_margin), .result_cycles(result_cycles),
        .session_id(session_id), .cmd_finish(cmd_finish), .cmd_clear(cmd_clear)
    );

    // tb drives the fifo data bus only while the DUT is reading (SLOE&SLRD low)
    reg [15:0] rx_shift [0:5];
    integer rx_pos;
    assign fifodata = (sloe == 1'b0 && slrd == 1'b0) ? rx_shift[rx_pos] : 16'hzzzz;
    // advance to the next PC word only after the DUT releases SLRD (read done);
    // after the 3rd word FLAGA drops like the real EP2 flag
    reg slrd_prev = 1'b1;
    always @(posedge clk) begin
        if (reset_n && slrd_prev == 1'b0 && slrd == 1'b1) begin
            if (rx_pos < 5) rx_pos = rx_pos + 1;
            if (rx_remaining != 3'd0) rx_remaining = rx_remaining - 3'd1;
        end
        slrd_prev <= slrd;
    end
    integer finish_count = 0, clear_count = 0;
    always @(posedge clk) begin
        if (cmd_finish) finish_count = finish_count + 1;
        if (cmd_clear) clear_count = clear_count + 1;
    end

    // capture TX words on the falling edge of SLWR (one word per pulse)
    reg [15:0] tx_capture [0:255];
    integer tx_count = 0;
    integer slwr_pulses = 0;
    reg slwr_prev = 1'b1;
    always @(negedge clk) begin
        if (reset_n && slwr_prev == 1'b1 && slwr == 1'b0) begin
            if (fifoadr != 2'b10) begin
                $display("FAIL: SLWR pulse while fifoadr=%b (expected EP6=10)", fifoadr);
                slwr_pulses = slwr_pulses + 1000; // flag error loudly
            end
            if (tx_count < 256) tx_capture[tx_count] = fifodata;
            tx_count = tx_count + 1;
            slwr_pulses = slwr_pulses + 1;
        end
        slwr_prev <= slwr;
    end
    // SLWR must never be RELEASED while FLAGB (synced) is low: the FX2 only
    // commits the word on the rising edge, so the pulse must end with space
    // still available (otherwise the word would be lost)
    integer flagb_violations = 0;
    always @(negedge clk) begin
        if (reset_n && slwr_prev == 1'b0 && slwr == 1'b1 && !dut.flagb_ss)
            flagb_violations = flagb_violations + 1;
    end

    integer i, failures = 0;
    task automatic expect_word(input integer idx, input [15:0] exp, input [127:0] what);
        if (tx_capture[idx] !== exp) begin
            $display("FAIL: %0s word[%0d]=0x%04h expected 0x%04h", what, idx, tx_capture[idx], exp);
            failures = failures + 1;
        end
    endtask

    initial begin
        rx_shift[0] = 16'hA5A5; rx_shift[1] = 16'h0001; rx_shift[2] = 16'h0007; // finish, session 7
        rx_shift[3] = 16'hA5A5; rx_shift[4] = 16'h0002; rx_shift[5] = 16'h0007; // clear, session 7
        rx_pos = 0;
        #50; reset_n = 1'b1; #100;

        // --- PC sends 3-word finish command on EP2 ---
        rx_pos = 0; rx_remaining = 3'd3;
        wait (finish_count == 1);
        wait (rx_remaining == 3'd0);
        repeat (20) @(negedge clk);
        if (finish_count != 1) begin $display("FAIL: finish_count=%0d expected 1", finish_count); failures = failures + 1; end

        // --- PC sends 3-word clear command ---
        rx_pos = 3; rx_remaining = 3'd3;
        wait (clear_count == 1);
        wait (rx_remaining == 3'd0);
        repeat (50) @(negedge clk);
        if (clear_count != 1) begin $display("FAIL: clear_count=%0d expected 1", clear_count); failures = failures + 1; end
        if (session_id !== 16'd0) begin $display("FAIL: session_id=%0d after no stream", session_id); failures = failures + 1; end

        // --- frame capture: 196 pixels, pixel value = index mod 16 ---
        stream_start = 1'b1; @(negedge clk); stream_start = 1'b0;
        if (session_id !== 16'd1) begin $display("FAIL: session_id=%0d expected 1 after stream_start", session_id); failures = failures + 1; end
        for (i = 0; i < 196; i = i + 1) begin
            input_frame_valid = 1'b1; input_pixel_index = i[7:0];
            input_pixel = i[3:0];
            @(negedge clk);
        end
        input_frame_valid = 1'b0;

        // --- result arrives BEFORE stream_done: TX becomes busy, then
        // --- stream_done pulses while TX is sending the result packet.
        // --- The mirror must still be sent afterwards (frame_done latch).
        result_valid = 1'b1; result_accepted = 1'b1; result_digit = 4'd7;
        result_confidence = 8'd89; result_margin = 16'h0123; result_cycles = 32'd13412;
        @(negedge clk); result_valid = 1'b0;
        repeat (8) @(negedge clk);          // TX is now mid-result-packet
        stream_done = 1'b1; @(negedge clk); stream_done = 1'b0;

        // --- while the mirror packet is transmitting, stall FLAGB for a
        // --- while: TX must pause in SETUP with no partial SLWR pulse ---
        wait (tx_count >= 20);
        flagb = 1'b0;
        repeat (30) @(negedge clk);
        flagb = 1'b1;

        // --- and send another finish command while TX still owns the bus:
        // --- RX must wait and decode it after TX returns to idle ---
        wait (tx_count >= 40);
        rx_pos = 0; rx_remaining = 3'd3;     // finish again (words 0..2)
        wait (tx_count >= 120);              // both packets fully sent
        wait (finish_count == 2);            // command decoded after TX done
        wait (rx_remaining == 3'd0);

        repeat (200) @(negedge clk);

        // exactly one result (12 words) + one mirror (108 words), nothing more
        if (tx_count != 120) begin
            $display("FAIL: tx_count=%0d expected exactly 120 (12 result + 108 mirror)", tx_count);
            failures = failures + 1;
        end
        if (slwr_pulses != tx_count) begin
            $display("FAIL: slwr_pulses=%0d != tx_count=%0d (split SLWR pulse)", slwr_pulses, tx_count);
            failures = failures + 1;
        end
        if (flagb_violations != 0) begin
            $display("FAIL: %0d SLWR pulses started while FLAGB low", flagb_violations);
            failures = failures + 1;
        end

        // result packet: words 0..11 (result has priority over mirror)
        expect_word(0,  16'hC33C, "result marker");
        expect_word(1,  16'd1,    "result session");   // frame_session = 1
        expect_word(2,  16'h0000, "result reserved");
        expect_word(3,  16'h0087, "result digit/accepted");
        expect_word(4,  16'h0059, "result confidence");
        expect_word(5,  16'h0123, "result margin");
        expect_word(6,  16'd13412,"result cycles lo");
        expect_word(7,  16'd0,    "result cycles hi");
        expect_word(8,  16'h3CC3, "result trailer");
        expect_word(9,  16'h0000, "result pad");
        expect_word(10, 16'h0000, "result pad");
        expect_word(11, 16'h0000, "result pad");
        // mirror packet: words 12..119 (trailer at 113, then 6 pad words)
        expect_word(12, 16'h5AA5, "mirror marker");
        expect_word(13, 16'd1,    "mirror session");
        expect_word(14, 16'h0000, "mirror reserved");
        for (i = 0; i < 98; i = i + 1)
            expect_word(15 + i, (((2*i+1) % 16) * 16 + ((2*i) % 16)), "mirror pixel");
        expect_word(113, 16'hA55A, "mirror trailer");
        for (i = 114; i < 120; i = i + 1)
            expect_word(i, 16'h0000, "mirror pad");

        if (failures == 0)
            $display("PASS: fx2_pc_link commands+result(12w)+mirror(108w), %0d words, arbitration+flagb-stall OK", tx_count);
        else
            $display("FAIL: %0d fx2_pc_link errors", failures);

        #20; $finish;
    end

    initial begin #2_000_000; $display("FAIL: fx2_pc_link timeout (tx_count=%0d)", tx_count); $finish; end
endmodule
