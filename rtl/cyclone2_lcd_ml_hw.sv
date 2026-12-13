// CoreEP2C5 hardware wrapper for the direct LCD-touch ML path.
//
// The board oscillator is 50 MHz.  The verified serialized ML core is
// intentionally clocked at 5 MHz because the 50 MHz timing experiment did
// not meet timing.  The touch reader, frame adapter, and ML core all run in
// the same derived clock domain so that the one-cycle frame stream is not
// lost at a clock-domain boundary.
module cyclone2_lcd_ml_hw #(
    // Temporary bounded initial/held comparison image, NOT a settling fix.
    // Other reader/pipeline clients retain their one-batch defaults.
    parameter integer HOLD_COMPARISON_MODE = 0,
    parameter integer TARGET_TEST_MODE = 0,
    parameter integer PANEL_CALIBRATION = 1,
    // Production: while the pen is down, keep re-sampling back-to-back so a
    // drag produces a continuous stream of points (65535 batches per press is
    // effectively unbounded). Hold-comparison mode keeps 3 spaced batches.
    parameter integer DIAGNOSTIC_BATCHES = HOLD_COMPARISON_MODE?3:65535,
    parameter integer DIAGNOSTIC_INTERVAL_CYCLES = HOLD_COMPARISON_MODE?1000000:1, // 200ms at5MHz in hold mode
    parameter integer TOUCH_DEBUG_MODE = 0, // production default; tb overrides for debug-LED checks
    parameter integer FX2_ENABLE = 0, // optional FX2 bulk channel on H2 (set 1 to move mirror+result there; JTAG then carries points+control only)
    parameter integer PC_STREAM_ENABLE = 1, // 1: JTAG source-probe stream to PC over USB-Blaster (no Nios, no FX2)
    // JTAG touch recorder (~900 LC): off in the production image so the FX2 link
    // fits the EP2C5 budget; enable only for debug builds without FX2.
    parameter integer JTAG_PROBE_ENABLE = 0
) (
    input  logic       clk50,
    input  logic       reset_n,
    input  logic       joystick_1_n,
    input  logic       joystick_2_n,
    input  logic       joystick_3_n,
    input  logic       joystick_4_n,
    input  logic       joystick_press_n,
    input  logic       touch_irq_n,
    input  logic       touch_miso,
    output logic       touch_cs_n,
    output logic       touch_sclk,
    output logic       touch_mosi,
    inout  wire [15:0] lcd_data,
    output logic       lcd_cs_n,
    output logic       lcd_rs,
    output logic       lcd_wr_n,
    output logic       lcd_rd_n,
    output logic       lcd_rst_n,
    output logic [3:0] led,
    output logic       buzzer_n,
    // CY7C68013A FX2 slave FIFO (header H2; H1 is the shared LCD header)
    input  logic       fx2_flaga,
    input  logic       fx2_flagb,
    output logic       fx2_sloe,
    output logic       fx2_slrd,
    output logic       fx2_slwr,
    output logic [1:0] fx2_fifoadr,
    inout  wire  [15:0] fx2_fifodata
);
    // Temporary hardware diagnostic mode. It keeps the LCD writer active and
    // replaces the normal result LEDs with touch-path observability.
    // Toggle every five 50 MHz edges: 50 MHz / 10 = 5 MHz.
    logic [2:0] div_count;
    logic       proc_clk;
    always_ff @(posedge clk50 or negedge reset_n) begin
        if (!reset_n) begin
            div_count <= 3'd0;
            proc_clk  <= 1'b0;
        end else if (div_count == 3'd4) begin
            div_count <= 3'd0;
            proc_clk  <= ~proc_clk;
        end else begin
            div_count <= div_count + 1'b1;
        end
    end

    // Synchronize external touch signals into the 5 MHz processing domain.
    logic irq_meta, irq_sync, miso_meta, miso_sync;
    always_ff @(posedge proc_clk or negedge reset_n) begin
        if (!reset_n) begin
            irq_meta  <= 1'b1;
            irq_sync  <= 1'b1;
            miso_meta <= 1'b0;
            miso_sync <= 1'b0;
        end else begin
            irq_meta  <= touch_irq_n;
            irq_sync  <= irq_meta;
            miso_meta <= touch_miso;
            miso_sync <= miso_meta;
        end
    end

    logic [3:0] joy_meta, joy_sync, joy_prev;
    logic press_meta, press_sync;
    logic start_stream, clear_frame;
    logic shutdown_latched;
    // soft reset from the PC: host writes 0xFFFF on the STRM source port
    logic [15:0] strm_src_meta, strm_src_sync, strm_src_prev;
    wire soft_rst = (strm_src_sync == 16'hFFFF) && (strm_src_prev != 16'hFFFF);
    logic pipeline_reset_n;
    always_ff @(posedge proc_clk or negedge reset_n) begin
        if (!reset_n) begin
            joy_meta         <= 4'b1111;
            joy_sync         <= 4'b1111;
            joy_prev         <= 4'b1111;
            press_meta       <= 1'b1;
            press_sync       <= 1'b1;
            shutdown_latched <= 1'b0;
        end else begin
            joy_meta   <= {joystick_4_n, joystick_3_n, joystick_2_n, joystick_1_n};
            joy_sync   <= joy_meta;
            joy_prev   <= joy_sync;
            press_meta <= joystick_press_n;
            press_sync <= press_meta;
            if (joy_prev[3] && !joy_sync[3])
                shutdown_latched <= 1'b1;
            else if (soft_rst)
                shutdown_latched <= 1'b0;
        end
    end
    logic fx2_cmd_finish, fx2_cmd_clear;
    logic ml_busy;
    logic stream_busy_w;
    // PC finish is accepted only when the ML pipeline is idle, so a result
    // always belongs to the frame whose session was latched at stream start
    wire [7:0] joy_edge = {~joy_prev & joy_sync, joy_prev & ~joy_sync}; // [7:4]=release [3:0]=press
    assign start_stream  = ((joy_prev[0] && !joy_sync[0]) || (fx2_cmd_finish && !ml_busy)) && !stream_busy_w;
    assign clear_frame   = (joy_prev[1] && !joy_sync[1]) ||
                           (joy_prev[2] && !joy_sync[2]) || fx2_cmd_clear;
    // soft reset (host writes 0xFFFF) pulses pipeline_reset_n low for 256 cycles
    // so ALL state clears: adapter frame, big_ram, ML core, stream link
    logic [7:0] srst_cnt;
    logic       srst_active;
    always_ff @(posedge proc_clk or negedge reset_n) begin
        if (!reset_n) begin srst_active <= 1'b0; srst_cnt <= 8'd0; end
        else if (soft_rst) begin srst_active <= 1'b1; srst_cnt <= 8'd0; end
        else if (srst_active) begin
            if (srst_cnt == 8'd255) srst_active <= 1'b0;
            else srst_cnt <= srst_cnt + 8'd1;
        end
    end
    assign pipeline_reset_n = reset_n && !shutdown_latched && !srst_active;

    logic       result_valid, result_accepted;
    logic       stream_done, input_frame_valid;
    logic [7:0] input_pixel_index;
    logic [3:0] input_pixel;
    logic [3:0] result_digit;
    logic [7:0] result_confidence;
    logic [15:0] result_margin;
    logic [31:0] result_cycles;
    logic sample_valid_debug;
    logic conversion_valid_debug,reader_busy_debug;
    logic [11:0] conversion_adc_debug;
    logic [2:0] conversion_ordinal_debug;
    logic [11:0] raw_x_debug,raw_y_debug;
    logic point_valid;
    logic [8:0] point_x, point_y;
    logic lcd_ready;
    logic [3:0] displayed_digit;
    logic [20:0] submit_ack_count;
    logic [21:0] result_ack_count;
    logic touch_irq_seen;
    logic touch_point_seen;
    logic lcd_touch_armed;
    logic [18:0] touch_release_count;
    logic lcd_point_valid;
    logic [8:0] debug_point_x;
    logic [8:0] debug_point_y;

    // The diagnostic LCD redraw is a full frame. Accept only the first calibrated
    // point of a press; otherwise a noisy IRQ/repeated sample can replace the
    // line with a later coordinate while the same finger is still down.
    assign lcd_point_valid = !TARGET_TEST_MODE && point_valid;
    logic [2:0] target_id;
    logic [8:0] target_x,target_y;
    logic target_draw_valid,target_active,target_done;
    logic reader_busy_previous,press_previous,target_active_previous;
    wire capture_end=HOLD_COMPARISON_MODE && target_active_previous && !target_active;
    wire target_restart=TARGET_TEST_MODE && target_done && press_previous && !press_sync;
    wire target_event_valid=TARGET_TEST_MODE && target_active && reader_busy_debug && !reader_busy_previous;
    // Mask only idle starts until a fixed target is fully drawn/armed.
    // During an actual ADC transaction retain real IRQ semantics.
    wire reader_irq_n=(TARGET_TEST_MODE && !target_active && !reader_busy_debug)?1'b1:irq_sync;
    always_ff @(posedge proc_clk or negedge reset_n)
        if(!reset_n) begin reader_busy_previous<=1'b0;press_previous<=1'b1;target_active_previous<=1'b0;end
        else begin reader_busy_previous<=reader_busy_debug;press_previous<=press_sync;target_active_previous<=target_active;end
    touch_target_test #(.SINGLE_CENTER(HOLD_COMPARISON_MODE),
        .REQUIRED_SAMPLES(HOLD_COMPARISON_MODE?3:1)) target_test (
        .clk(proc_clk),.reset_n(pipeline_reset_n),.lcd_ready(lcd_ready),
        .reader_busy(reader_busy_debug),.restart(target_restart),.sample_valid(sample_valid_debug),.point_valid(point_valid),.irq_n(irq_sync),.target_id(target_id),
        .target_x(target_x),.target_y(target_y),.draw_valid(target_draw_valid),
        .target_active(target_active),.done(target_done)
    );

    always_ff @(posedge proc_clk or negedge reset_n) begin
        if (!reset_n) begin
            lcd_touch_armed <= 1'b1;
            touch_release_count <= 19'd0;
        end else if (clear_frame) begin
            lcd_touch_armed <= 1'b1;
            touch_release_count <= 19'd0;
        end else if (!irq_sync) begin
            touch_release_count <= 13'd0;
            if (point_valid && lcd_touch_armed)
                lcd_touch_armed <= 1'b0;
        end else if (touch_release_count != 19'd500000) begin
            touch_release_count <= touch_release_count + 1'b1;
        end else begin
            lcd_touch_armed <= 1'b1;
        end
    end

    always_ff @(posedge proc_clk or negedge reset_n) begin
        if (!reset_n) begin
            touch_irq_seen <= 1'b0;
            touch_point_seen <= 1'b0;
            debug_point_x <= 9'd0;
            debug_point_y <= 9'd0;
        end else begin
            if (clear_frame) begin
                touch_irq_seen <= 1'b0;
                touch_point_seen <= 1'b0;
            end else begin
                if (!irq_sync)
                    touch_irq_seen <= 1'b1;
                if (point_valid)
                    touch_point_seen <= 1'b1;
                if (lcd_point_valid) begin
                    debug_point_x <= point_x;
                    debug_point_y <= point_y;
                end
            end
        end
    end

    // CLOCK_DIV=4 gives 625kHz SCLK. The 800ns half-cycle allows the
    // XPT2046's 200ns maximum DOUT delay plus the two-stage synchronizer
    // to settle before the reader samples MISO. DIV=3 failed this bound
    // in the pin-level delayed-slave regression.
    touch_ml_scanpipe_top #(
        .TOUCH_CLOCK_DIV(4),
        // Same100ms release policy as the LCD gate, now also enforced by reader.
        .RELEASE_CONFIRM_CYCLES(500000),
        .PANEL_CALIBRATION(PANEL_CALIBRATION),
        .DIAGNOSTIC_BATCHES(DIAGNOSTIC_BATCHES),
        .DIAGNOSTIC_INTERVAL_CYCLES(DIAGNOSTIC_INTERVAL_CYCLES),
        .CONFIDENCE_THRESHOLD(0),
        .MARGIN_THRESHOLD(0)
    ) pipeline (
        .clk(proc_clk),
        .reset_n(pipeline_reset_n),
        .clear_frame(clear_frame),
        .start_stream(start_stream),
        .touch_irq_n(reader_irq_n),
        .touch_miso(miso_sync),
        .touch_cs_n(touch_cs_n),
        .touch_sclk(touch_sclk),
        .touch_mosi(touch_mosi),
        .ml_busy(ml_busy),
        .result_valid(result_valid),
        .result_accepted(result_accepted),
        .result_digit(result_digit),
        .result_confidence(result_confidence),
        .result_margin(result_margin),
        .result_cycles(result_cycles),
        .conversion_valid_debug(conversion_valid_debug), .conversion_adc_debug(conversion_adc_debug),
        .conversion_ordinal_debug(conversion_ordinal_debug), .reader_busy_debug(reader_busy_debug),
        .sample_valid_debug(sample_valid_debug), .raw_x_debug(raw_x_debug), .raw_y_debug(raw_y_debug),
        .point_valid(point_valid), .point_x(point_x), .point_y(point_y),
        .stream_done(stream_done), .stream_busy(stream_busy_w), .input_frame_valid(input_frame_valid),
        .input_pixel_index(input_pixel_index), .input_pixel(input_pixel)
    );

    // Passive, full-resolution event recorder. Capture survives pipeline shutdown
    // so a reset-inhibited point can never be mistaken for writer acceptance.
    generate if (JTAG_PROBE_ENABLE) begin : touch_jtag_probe_gen
        touch_jtag_probe #(.RECORDER_ENABLE(JTAG_PROBE_ENABLE)) debug_probe (
            .clk(proc_clk),.reset_n(reset_n),.sample_valid(sample_valid_debug),
            .capture_end(capture_end),.conversion_valid(conversion_valid_debug),.conversion_adc(conversion_adc_debug),
            .conversion_ordinal(conversion_ordinal_debug),.reader_busy(reader_busy_debug),.touch_cs_n(touch_cs_n),
            .raw_x(raw_x_debug),.raw_y(raw_y_debug),.point_valid(point_valid),
            .target_event_valid(target_event_valid),.target_id(target_id),.target_x(target_x),.target_y(target_y),
            .point_x(point_x),.point_y(point_y),.lcd_point_valid(lcd_point_valid),
            .lcd_ready(lcd_ready),.irq_sync(irq_sync),.pipeline_reset_n(pipeline_reset_n)
        );
    end endgenerate

    lcd_live_writer #(.STATIC_TEST_POINT(1'b0),.TARGET_CROSS(TARGET_TEST_MODE)) lcd_writer (
        .clk(proc_clk), .reset_n(pipeline_reset_n),
        .test_complete(TARGET_TEST_MODE && target_done),
        .point_valid(TARGET_TEST_MODE?target_draw_valid:lcd_point_valid),
        .clear_screen(!TARGET_TEST_MODE && clear_frame),
        .point_x(TARGET_TEST_MODE?target_x:point_x), .point_y(TARGET_TEST_MODE?target_y:point_y),
        .lcd_data(lcd_data), .lcd_cs_n(lcd_cs_n), .lcd_rs(lcd_rs),
        .lcd_wr_n(lcd_wr_n), .lcd_rd_n(lcd_rd_n), .lcd_rst_n(lcd_rst_n),
        .ready(lcd_ready)
    );

    always_ff @(posedge proc_clk or negedge reset_n) begin
        if (!reset_n) begin
            displayed_digit <= 4'd0;
            submit_ack_count <= 21'd0;
            result_ack_count <= 22'd0;
        end else begin
            if (start_stream)
                submit_ack_count <= 21'd1_000_000; // 200 ms at 5 MHz
            else if (submit_ack_count != 0)
                submit_ack_count <= submit_ack_count - 1'b1;

            if (result_valid) begin
                displayed_digit <= result_digit;
                result_ack_count <= 22'd2_500_000; // 500 ms at 5 MHz
            end else if (result_ack_count != 0) begin
                result_ack_count <= result_ack_count - 1'b1;
            end
        end
    end

    // FX2 PC link: frame mirror + result packets to PC, finish/clear commands from PC
    logic [15:0] fx2_session;
    generate if (FX2_ENABLE) begin : fx2_link
        fx2_pc_link link (
            .clk(proc_clk), .reset_n(pipeline_reset_n),
            .flaga(fx2_flaga), .flagb(fx2_flagb),
            .sloe(fx2_sloe), .slrd(fx2_slrd), .slwr(fx2_slwr),
            .fifoadr(fx2_fifoadr), .fifodata(fx2_fifodata),
            .stream_start(start_stream), .stream_done(stream_done),
            .input_frame_valid(input_frame_valid),
            .input_pixel_index(input_pixel_index),
            .input_pixel(input_pixel),
            .result_valid(result_valid), .result_accepted(result_accepted),
            .result_digit(result_digit), .result_confidence(result_confidence),
            .result_margin(result_margin), .result_cycles(result_cycles),
            .session_id(fx2_session),
            .cmd_finish(fx2_cmd_finish), .cmd_clear(fx2_cmd_clear)
        );
    end else begin : fx2_off
        assign fx2_sloe = 1'b1; assign fx2_slrd = 1'b1; assign fx2_slwr = 1'b1;
        assign fx2_fifoadr = 2'b00;
        assign fx2_fifodata = 16'hzzzz;
        assign fx2_session = 16'd0;
        assign fx2_cmd_finish = 1'b0; assign fx2_cmd_clear = 1'b0;
    end
    endgenerate

    // JTAG (USB-Blaster) PC stream: frame mirror + result packets as 16-bit
    // words on a 32-bit in-system source probe, host-acked via the 16-bit
    // source port. No Nios, no FX2, no extra pins (JTAG uses dedicated pins).
    generate if (PC_STREAM_ENABLE) begin : pc_stream
        logic [31:0] strm_probe;
        logic [15:0] strm_ack;
        always_ff @(posedge proc_clk or negedge reset_n) begin
            if (!reset_n) begin
                strm_src_meta <= 16'd0; strm_src_sync <= 16'd0; strm_src_prev <= 16'd0;
            end else begin
                strm_src_meta <= strm_ack; strm_src_sync <= strm_src_meta; strm_src_prev <= strm_src_sync;
            end
        end
        altsource_probe #(.probe_width(32), .source_width(16),
            .instance_id("STRM"), .source_initial_value("0"),
            .sld_auto_instance_index("YES"), .enable_metastability("NO")) strm_transport (
            .probe(strm_probe), .source(strm_ack), .source_clk(proc_clk), .source_ena(1'b1));
        // FX2 on: JTAG carries live points + control only (bulk mirror/result via FX2)
        pc_stream_link #(.PACKETS_ENABLE(FX2_ENABLE ? 0 : 1)) stream_link (
            .clk(proc_clk), .reset_n(pipeline_reset_n),
            .stream_start(start_stream), .stream_done(stream_done), .stream_busy(stream_busy_w),
            .input_frame_valid(input_frame_valid),
            .input_pixel_index(input_pixel_index), .input_pixel(input_pixel),
            .result_valid(result_valid), .result_accepted(result_accepted),
            .result_digit(result_digit), .result_confidence(result_confidence),
            .result_margin(result_margin), .result_cycles(result_cycles),
            .point_valid(point_valid), .point_x(point_x), .point_y(point_y),
            .joy_event(joy_edge),
            .probe_word(strm_probe), .ack_src(strm_ack)
        );
    end endgenerate

    // LED status protocol, all active-low:
    //   pressed channel: matching LED
    //   submit accepted: LED1 + LED4 for 200 ms
    //   ML busy:         LED1 + LED3
    //   result accepted: LED2 + LED4 for 500 ms
    //   otherwise:       recognized digit
    always_comb begin
        if (!reset_n) begin
            led=4'b1111;
        end else if (TARGET_TEST_MODE) begin
            // One-based target number while testing; all four LEDs on when done.
            led = target_done ? 4'b0000 : ~(4'd1+{1'b0,target_id});
        end else if (TOUCH_DEBUG_MODE) begin
            // Raw-coordinate diagnostic, active-low LEDs. LED1..LED2 encode
            // calibrated X coarse bin [8:7]; LED3..LED4 encode Y coarse bin
            // [7:6]. The latched values change only when a touch is accepted.
            // This separates unstable touch coordinates from LCD addressing.
            led[1:0] = ~debug_point_x[8:7];
            led[3:2] = ~debug_point_y[7:6];
        end else if (!press_sync)
            led = 4'b0000;
        else if (joy_sync != 4'b1111)
            led = joy_sync;
        else if (ml_busy)
            led = 4'b1010;
        else if (result_ack_count != 0)
            led = 4'b0101;
        else if (submit_ack_count != 0)
            led = 4'b0110;
        else
            led = ~displayed_digit;
    end
    assign buzzer_n = 1'b1; // active-low buzzer: permanently muted
endmodule
