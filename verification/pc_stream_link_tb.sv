`timescale 1ns/1ps
// Testbench for pc_stream_link: plays the JTAG host side.
//  - ack: whenever probe seq changes, write seq back on ack_src (models the
//    host write_source_data ack)
// Verifies: result packet (12 words) then mirror packet (108 words), correct
// word sequence, seq increments exactly once per word, no word is skipped or
// repeated (handshake), frame_session used in both packets.
module pc_stream_link_tb;
    reg clk = 1'b0;
    reg reset_n = 1'b0;
    reg stream_start = 1'b0, stream_done = 1'b0;
    reg input_frame_valid = 1'b0;
    reg [7:0] input_pixel_index = 8'd0;
    reg [3:0] input_pixel = 4'd0;
    reg result_valid = 1'b0, result_accepted = 1'b0;
    reg [3:0] result_digit = 4'd0;
    reg [7:0] result_confidence = 8'd0;
    reg [15:0] result_margin = 16'd0;
    reg [31:0] result_cycles = 32'd0;
    wire [31:0] probe_word;
    reg  [15:0] ack_src = 16'd0;

    always #10 clk = ~clk;

    pc_stream_link dut (
        .clk(clk), .reset_n(reset_n),
        .stream_start(stream_start), .stream_done(stream_done),
        .input_frame_valid(input_frame_valid),
        .input_pixel_index(input_pixel_index), .input_pixel(input_pixel),
        .result_valid(result_valid), .result_accepted(result_accepted),
        .result_digit(result_digit), .result_confidence(result_confidence),
        .result_margin(result_margin), .result_cycles(result_cycles),
        .probe_word(probe_word), .ack_src(ack_src),
        .point_valid(1'b0), .point_x(9'd0), .point_y(9'd0), .joy_event(4'd0),
        .dbg()
    );

    wire [15:0] seq  = probe_word[31:16];
    wire [15:0] word = probe_word[15:0];

    // host: capture words when seq changes, then ack
    reg [15:0] cap [0:255];
    integer n_cap = 0;
    reg [15:0] last_seq = 16'd0;
    always @(posedge clk) begin
        if (reset_n && seq != last_seq) begin
            if (n_cap < 256) cap[n_cap] = word;
            n_cap = n_cap + 1;
            last_seq <= seq;
            ack_src <= seq;   // host ack (goes through 2-FF sync in DUT)
        end
    end

    integer i, failures = 0;
    task automatic expect_word(input integer idx, input [15:0] exp, input [127:0] what);
        if (cap[idx] !== exp) begin
            $display("FAIL: %0s word[%0d]=0x%04h expected 0x%04h", what, idx, cap[idx], exp);
            failures = failures + 1;
        end
    endtask

    initial begin
        #50; reset_n = 1'b1; #100;

        // frame capture: 196 pixels, value = index mod 16
        stream_start = 1'b1; @(negedge clk); stream_start = 1'b0;
        for (i = 0; i < 196; i = i + 1) begin
            input_frame_valid = 1'b1; input_pixel_index = i[7:0]; input_pixel = i[3:0];
            @(negedge clk);
        end
        input_frame_valid = 1'b0;

        // result arrives before stream_done so it gets TX priority
        result_valid = 1'b1; result_accepted = 1'b1; result_digit = 4'd7;
        result_confidence = 8'd89; result_margin = 16'h0123; result_cycles = 32'd13412;
        @(negedge clk); result_valid = 1'b0;
        repeat (4) @(negedge clk);
        stream_done = 1'b1; @(negedge clk); stream_done = 1'b0;

        // wait for result (12) + mirror (108) = 120 words
        wait (n_cap >= 120);
        repeat (200) @(negedge clk);

        if (n_cap != 120) begin
            $display("FAIL: n_cap=%0d expected exactly 120", n_cap);
            failures = failures + 1;
        end

        // result packet first (priority): words 0..11
        expect_word(0,  16'hC33C, "result marker");
        expect_word(1,  16'd1,    "result session");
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
        // mirror packet: words 12..119
        expect_word(12, 16'h5AA5, "mirror marker");
        expect_word(13, 16'd1,    "mirror session");
        expect_word(14, 16'h0000, "mirror reserved");
        for (i = 0; i < 98; i = i + 1)
            expect_word(15 + i, (((2*i+1) % 16) * 16 + ((2*i) % 16)), "mirror pixel");
        expect_word(113, 16'hA55A, "mirror trailer");
        for (i = 114; i < 120; i = i + 1)
            expect_word(i, 16'h0000, "mirror pad");

        if (failures == 0)
            $display("PASS: pc_stream_link result(12w)+mirror(108w), %0d words, ack handshake OK", n_cap);
        else
            $display("FAIL: %0d pc_stream_link errors", failures);
        #20; $finish;
    end

    initial begin #5_000_000; $display("FAIL: pc_stream_link timeout (n_cap=%0d)", n_cap); $finish; end
endmodule
