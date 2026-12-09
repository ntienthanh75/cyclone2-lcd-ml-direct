// Live ILI9325 writer for the CoreEP2C5 LCD module.
// Reuses the proven initialization sequence from D:\fpga\lcd_photo_hdl.
// Current diagnostic: each accepted point redraws a white frame and, when
// STATIC_TEST_POINT is enabled, injects up to 20 black stream pixels.
// Point pulses while ready is low are dropped; persistent drawing is pending.
module lcd_live_writer #(
    parameter integer RESET_HOLD_CYCLES = 100000,
    parameter integer INIT_GAP_CYCLES = 125000,
    parameter integer CLEAR_PIXEL_COUNT = 76800,
    parameter integer INIT_DONE_DELAY_CYCLES = 600000,
    parameter integer WRITE_HOLD_CYCLES = 2, // 400ns at 5MHz; ILI9325 PWLW=50..500ns
    parameter logic STATIC_TEST_POINT = 1'b0,
    parameter logic TARGET_CROSS = 1'b0
) (
    input  logic        clk,
    input  logic        reset_n,
    input  logic        point_valid,
    input  logic        clear_screen, // live mode: full-frame white clear (joystick k2/k3)
    input  logic        test_complete, // target-test completion, ignored in legacy mode
    input  logic [8:0]  point_x,
    input  logic [8:0]  point_y,
    inout  wire [15:0] lcd_data,
    output logic        lcd_cs_n,
    output logic        lcd_rs,
    output logic        lcd_wr_n,
    output logic        lcd_rd_n,
    output logic        lcd_rst_n,
    output logic        ready
);
    localparam integer SETUP_WORDS = 114;
    localparam logic [15:0] SETUP [0:113] = '{
        16'h00E7,16'h0010,16'h0000,16'h0001,16'h0001,16'h0100,16'h0002,16'h0700,
        16'h0003,16'h1030,16'h0004,16'h0000,16'h0008,16'h0207,16'h0009,16'h0000,
        16'h000A,16'h0000,16'h000C,16'h0001,16'h000D,16'h0000,16'h000F,16'h0000,
        16'h0010,16'h0000,16'h0011,16'h0007,16'h0012,16'h0000,16'h0013,16'h0000,
        16'h0010,16'h1590,16'h0011,16'h0227,16'h0012,16'h009C,16'h0013,16'h1900,
        16'h0029,16'h0023,16'h002B,16'h000E,16'h0020,16'h0000,16'h0021,16'h0000,
        16'h0030,16'h0007,16'h0031,16'h0707,16'h0032,16'h0006,16'h0035,16'h0704,
        16'h0036,16'h1F04,16'h0037,16'h0004,16'h0038,16'h0000,16'h0039,16'h0706,
        16'h003C,16'h0701,16'h003D,16'h000F,16'h0050,16'h0000,16'h0051,16'h00EF,
        16'h0052,16'h0000,16'h0053,16'h013F,16'h0060,16'hA700,16'h0061,16'h0001,
        16'h006A,16'h0000,16'h0080,16'h0000,16'h0081,16'h0000,16'h0082,16'h0000,
        16'h0083,16'h0000,16'h0084,16'h0000,16'h0085,16'h0000,16'h0090,16'h0010,
        16'h0092,16'h0000,16'h0093,16'h0003,16'h0095,16'h0110,16'h0097,16'h0000,
        16'h0098,16'h0000,16'h0007,16'h0133,16'h0020,16'h0000,16'h0021,16'h0000,
        16'h0022,16'h0000
    };
    typedef enum logic [5:0] {
        S_RESET, S_INIT_LOAD, S_INIT_PULSE, S_INIT_NEXT, S_INIT_GAP,
        S_CLEAR_X, S_CLEAR_X_CMD_PULSE, S_CLEAR_X_SETUP, S_CLEAR_XP,
        S_CLEAR_Y, S_CLEAR_Y_CMD_PULSE, S_CLEAR_Y_SETUP, S_CLEAR_YP,
        S_CLEAR_RAM, S_CLEAR_RAM_CMD_PULSE, S_CLEAR_RAM_SETUP,
        S_CLEAR_RAMP, S_CLEAR_NEXT, S_FILL_SETUP, S_FILL_PULSE,
        S_FILL_NEXT, S_BLACK_SETUP, S_BLACK_PULSE, S_BLACK_NEXT,
        S_INIT_DONE_WAIT, S_IDLE,
        S_DRAW_X, S_DRAW_X_CMD_PULSE, S_DRAW_X_SETUP, S_DRAW_XP, S_DRAW_X_GAP,
        S_DRAW_Y, S_DRAW_Y_CMD_PULSE, S_DRAW_Y_SETUP, S_DRAW_YP, S_DRAW_Y_GAP,
        S_DRAW_RAM, S_DRAW_RAM_CMD_PULSE, S_DRAW_RAM_SETUP,
        S_DRAW_RAMP, S_DRAW_NEXT, S_WRITE_HOLD
    } state_t;
    state_t state, resume_state;
    logic [15:0] held_data;
    logic held_rs, held_cs_n, held_oe;

    logic [31:0] delay_count;
    logic [7:0] init_index;
    logic [16:0] clear_index;
    logic [9:0] clear_x;
    logic [8:0] clear_y;
    logic [8:0] draw_x, draw_y;
    logic [2:0] draw_dx, draw_dy;
    logic static_pending;
    logic       touch_mark_valid;
    // one-deep pending latch: points arriving while the writer is busy drawing
    // a mark are queued instead of dropped, so fast drags stay continuous
    logic       point_pending;
    logic [8:0] pend_x, pend_y;
    logic [16:0] touch_mark_index;
    logic [8:0] target_center_x, target_center_y;
    logic completion_frame,completion_shown;
    logic [8:0] stream_logical_x, stream_logical_y;
    wire [8:0] cross_dx = (stream_logical_x>=target_center_x) ?
        stream_logical_x-target_center_x : target_center_x-stream_logical_x;
    wire [8:0] cross_dy = (stream_logical_y>=target_center_y) ?
        stream_logical_y-target_center_y : target_center_y-stream_logical_y;
    wire cross_pixel = (stream_logical_y==target_center_y && cross_dx<=9'd7) ||
                       (stream_logical_x==target_center_x && cross_dy<=9'd7);
    logic [15:0] bus_data;
    logic bus_oe;

    // R03=0x1030: increment GRAM X, then GRAM Y on row wrap.
    // Stream starts at (0,319); reference orientation is (y,319-x).
    // Avoid a modulo/divider: inverse row is 0 for x=0, otherwise 320-x.
    function automatic [16:0] logical_to_stream(input logic [8:0] x, input logic [8:0] y);
        logic [8:0] cx, cy, row;
        begin
            cx = (x > 9'd319) ? 9'd319 : x;
            cy = (y > 9'd239) ? 9'd239 : y;
            row = (cx == 9'd0) ? 9'd0 : (9'd320 - cx);
            logical_to_stream = ({8'd0, row} * 17'd240) + {8'd0, cy};
        end
    endfunction

    // Keep the complete transaction stable for one full processing clock
    // AFTER WR rises. The successor may then change RS/data or release CS.
    // Inlined synthesizable task shared by command and data pulse states.
    task automatic finish_write(input state_t successor);
        begin
            held_data <= bus_data;
            held_rs <= lcd_rs;
            held_cs_n <= lcd_cs_n;
            held_oe <= bus_oe;
            resume_state <= successor;
            state <= S_WRITE_HOLD;
        end
    endtask

    assign lcd_data = bus_oe ? bus_data : 16'hzzzz;
    // Match the proven VHDL driver: keep CS asserted during reset and all
    // initialization/clear traffic, and release it only in the idle state.
    // The reference LCD32 driver releases CS after each register/pixel
    // transaction. Keep the clear stream continuous, but insert a CS-high
    // gap after every point pixel so the controller commits the address and
    // GRAM write exactly like the proven driver.
    assign lcd_cs_n = (state == S_WRITE_HOLD) ? held_cs_n : (state == S_IDLE || state == S_DRAW_X_GAP ||
                       state == S_DRAW_Y_GAP || state == S_DRAW_NEXT) ? 1'b1 : 1'b0;
    assign lcd_rs = (state == S_WRITE_HOLD) ? held_rs :
                    (state == S_INIT_LOAD || state == S_INIT_PULSE ||
                     state == S_INIT_NEXT || state == S_INIT_GAP) ? init_index[0] :
                    (state == S_CLEAR_X_SETUP || state == S_CLEAR_XP ||
                     state == S_CLEAR_Y_SETUP || state == S_CLEAR_YP ||
                     state == S_CLEAR_RAM_SETUP || state == S_CLEAR_RAMP ||
                     state == S_FILL_SETUP || state == S_FILL_PULSE || state == S_FILL_NEXT ||
                     state == S_BLACK_SETUP || state == S_BLACK_PULSE || state == S_BLACK_NEXT ||
                     state == S_DRAW_X_SETUP || state == S_DRAW_XP ||
                     state == S_DRAW_Y_SETUP || state == S_DRAW_YP ||
                     state == S_DRAW_RAM_SETUP || state == S_DRAW_RAMP) ? 1'b1 : 1'b0;
    assign lcd_wr_n = (state == S_INIT_PULSE ||
                       state == S_CLEAR_X_CMD_PULSE || state == S_CLEAR_XP ||
                       state == S_CLEAR_Y_CMD_PULSE || state == S_CLEAR_YP ||
                       state == S_CLEAR_RAM_CMD_PULSE || state == S_CLEAR_RAMP ||
                       state == S_FILL_PULSE || state == S_BLACK_PULSE ||
                       state == S_DRAW_X_CMD_PULSE || state == S_DRAW_XP ||
                       state == S_DRAW_Y_CMD_PULSE || state == S_DRAW_YP ||
                       state == S_DRAW_RAM_CMD_PULSE || state == S_DRAW_RAMP) ? 1'b0 : 1'b1;
    assign lcd_rd_n = 1'b1;
    assign lcd_rst_n = (state == S_RESET) ? 1'b0 : 1'b1;
    assign ready = (state == S_IDLE);

    always_comb begin
        bus_oe = 1'b0;
        bus_data = 16'h0000;
        case (state)
            S_INIT_LOAD, S_INIT_PULSE, S_INIT_NEXT, S_INIT_GAP: begin
                bus_oe = 1'b1; bus_data = SETUP[init_index];
            end
            S_CLEAR_X, S_CLEAR_X_CMD_PULSE: begin bus_oe = 1'b1; bus_data = 16'h0020; end
            S_CLEAR_X_SETUP, S_CLEAR_XP: begin bus_oe = 1'b1; bus_data = 16'h0000; end
            S_CLEAR_Y, S_CLEAR_Y_CMD_PULSE: begin bus_oe = 1'b1; bus_data = 16'h0021; end
            S_CLEAR_Y_SETUP, S_CLEAR_YP: begin bus_oe = 1'b1; bus_data = 16'h0000; end
            S_CLEAR_RAM, S_CLEAR_RAM_CMD_PULSE: begin bus_oe = 1'b1; bus_data = 16'h0022; end
            S_CLEAR_RAM_SETUP, S_CLEAR_RAMP: begin bus_oe = 1'b1; bus_data = 16'h0000; end
            S_CLEAR_NEXT: begin bus_oe = 1'b1; bus_data = 16'hFFFF; end
            S_FILL_SETUP, S_FILL_PULSE, S_FILL_NEXT: begin bus_oe = 1'b1; bus_data = 16'hFFFF; end
            S_BLACK_SETUP, S_BLACK_PULSE, S_BLACK_NEXT: begin bus_oe = 1'b1; bus_data = 16'h0000; end
            S_DRAW_X, S_DRAW_X_CMD_PULSE: begin bus_oe = 1'b1; bus_data = 16'h0020; end
            S_DRAW_X_SETUP, S_DRAW_XP: begin bus_oe = 1'b1; bus_data = 16'h0000; end
            S_DRAW_Y, S_DRAW_Y_CMD_PULSE: begin bus_oe = 1'b1; bus_data = 16'h0021; end
            S_DRAW_Y_SETUP, S_DRAW_YP: begin bus_oe = 1'b1; bus_data = 16'h0000; end
            S_DRAW_RAM, S_DRAW_RAM_CMD_PULSE: begin bus_oe = 1'b1; bus_data = 16'h0022; end
            S_DRAW_RAM_SETUP, S_DRAW_RAMP: begin bus_oe = 1'b1; bus_data = 16'h0000; end
            S_DRAW_NEXT: begin bus_oe = 1'b1; bus_data = 16'h0000; end
            S_WRITE_HOLD: begin bus_oe = held_oe; bus_data = held_data; end
            default: begin end
        endcase
        if (state == S_INIT_PULSE || state == S_INIT_NEXT || state == S_INIT_GAP)
            bus_data = SETUP[init_index];
        if (state == S_CLEAR_X_SETUP || state == S_CLEAR_XP)
            bus_data = {6'd0, clear_x};
        if (state == S_CLEAR_Y_SETUP || state == S_CLEAR_YP)
            bus_data = {7'd0, clear_y};
        if (state == S_CLEAR_RAM_SETUP || state == S_CLEAR_RAMP) bus_data = 16'hFFFF;
        // draw_dx follows logical X (therefore hardware Y); draw_dy follows
        // logical Y (therefore hardware X) after the 90-degree rotation.
        if (state == S_DRAW_X_SETUP || state == S_DRAW_XP)
            bus_data = {7'd0, draw_x + draw_dy};
        if (state == S_DRAW_Y_SETUP || state == S_DRAW_YP)
            bus_data = {7'd0, draw_y + draw_dx};
        if (state == S_DRAW_RAM_SETUP || state == S_DRAW_RAMP)
            bus_data = 16'h0000;

        // Isolated LCD diagnostic: use the proven continuous GRAM stream,
        // but replace a small range of white pixels with black pixels.  This
        // deliberately avoids 0x20/0x21/0x22 cursor writes so we can prove
        // the pixel bus and WR timing independently from cursor addressing.
        // clear_index is the pixel number in the 320x240 frame; the range is
        // near the centre and is large enough to be visible on a photograph.
        if (TARGET_CROSS && completion_frame &&
            (state == S_CLEAR_RAM_SETUP || state == S_CLEAR_RAMP ||
             state == S_FILL_SETUP || state == S_FILL_PULSE || state == S_FILL_NEXT))
            bus_data=16'h07e0; // Uniform green means test completed, no stale cross.
        else if ((STATIC_TEST_POINT || TARGET_CROSS) && touch_mark_valid &&
            (state == S_CLEAR_RAM_SETUP || state == S_CLEAR_RAMP ||
             state == S_FILL_SETUP || state == S_FILL_PULSE || state == S_FILL_NEXT)) begin
            if (TARGET_CROSS) begin
                if(cross_pixel) bus_data=16'h0000;
            end else if ((clear_index >= touch_mark_index) &&
                         (clear_index < touch_mark_index + 17'd20))
                bus_data=16'h0000;
        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            resume_state <= S_RESET; held_data <= 0; held_rs <= 0; held_cs_n <= 0; held_oe <= 0;
            state <= S_RESET; delay_count <= 0; init_index <= 0; clear_index <= 0;
            clear_x <= 0; clear_y <= 0;
            draw_x <= 0; draw_y <= 0; draw_dx <= 0; draw_dy <= 0;
            // Keep the cursor-point path disabled while the direct stream
            // diagnostic is active.  The diagnostic mark is injected above.
            static_pending <= 1'b0;
            touch_mark_valid <= 1'b0;
            point_pending <= 1'b0; pend_x <= 0; pend_y <= 0;
            touch_mark_index <= 17'd38400;
            target_center_x <= 0; target_center_y <= 0;
            completion_frame<=0;completion_shown<=0;
            stream_logical_x <= 0; stream_logical_y <= 0;
        end else begin
            // latch points that arrive while busy (S_IDLE/S_DRAW_NEXT consume
            // point_valid directly in their own branches); diagnostic modes
            // keep the drop-while-busy policy exercised by the testbench
            if (point_valid && !STATIC_TEST_POINT && !TARGET_CROSS &&
                state != S_IDLE && state != S_DRAW_NEXT) begin
                point_pending <= 1'b1; pend_x <= point_x; pend_y <= point_y;
            end
            case (state)
                S_RESET: if (delay_count == RESET_HOLD_CYCLES-1) begin delay_count <= 0; state <= S_INIT_LOAD; end else delay_count <= delay_count + 1'b1;
                S_INIT_LOAD: begin delay_count <= 0; state <= S_INIT_PULSE; end
                // At the 5MHz processing clock, two cycles give 400ns WR low.
                // The separate hold phase preserves data/RS after WR rises.
                S_INIT_PULSE: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_INIT_NEXT);
                end else delay_count <= delay_count + 1'b1;
                S_INIT_NEXT: begin
                    if (init_index == SETUP_WORDS-1) begin delay_count <= 0; clear_index <= 0; state <= S_INIT_DONE_WAIT; end
                    else if (init_index[0]) begin delay_count <= 0; state <= S_INIT_GAP; end
                    else begin init_index <= init_index + 1'b1; state <= S_INIT_LOAD; end
                end
                S_INIT_GAP: if (delay_count == INIT_GAP_CYCLES-1) begin delay_count <= 0; init_index <= init_index + 1'b1; state <= S_INIT_LOAD; end else delay_count <= delay_count + 1'b1;
                S_INIT_DONE_WAIT: if (delay_count == INIT_DONE_DELAY_CYCLES-1) begin
                    delay_count <= 0; clear_index <= 0; clear_x <= 0; clear_y <= 319;
                    stream_logical_x <= 0; stream_logical_y <= 0; state <= S_CLEAR_X;
                end else delay_count <= delay_count + 1'b1;
                S_CLEAR_X: begin delay_count <= 0; state <= S_CLEAR_X_CMD_PULSE; end
                S_CLEAR_X_CMD_PULSE: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_CLEAR_X_SETUP);
                end else delay_count <= delay_count + 1'b1;
                S_CLEAR_X_SETUP: begin delay_count <= 0; state <= S_CLEAR_XP; end
                S_CLEAR_XP: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_CLEAR_Y);
                end else delay_count <= delay_count + 1'b1;
                S_CLEAR_Y: begin delay_count <= 0; state <= S_CLEAR_Y_CMD_PULSE; end
                S_CLEAR_Y_CMD_PULSE: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_CLEAR_Y_SETUP);
                end else delay_count <= delay_count + 1'b1;
                S_CLEAR_Y_SETUP: begin delay_count <= 0; state <= S_CLEAR_YP; end
                S_CLEAR_YP: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_CLEAR_RAM);
                end else delay_count <= delay_count + 1'b1;
                S_CLEAR_RAM: begin delay_count <= 0; state <= S_CLEAR_RAM_CMD_PULSE; end
                S_CLEAR_RAM_CMD_PULSE: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_CLEAR_RAM_SETUP);
                end else delay_count <= delay_count + 1'b1;
                S_CLEAR_RAM_SETUP: begin delay_count <= 0; state <= S_CLEAR_RAMP; end
                S_CLEAR_RAMP: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_CLEAR_NEXT);
                end else delay_count <= delay_count + 1'b1;
                // The proven Nios/VHDL clear sets the cursor once, selects
                // GRAM once, then streams every pixel. Do not rewrite the
                // cursor for every pixel; that breaks the controller's
                // configured auto-increment direction.
                S_CLEAR_NEXT: if (clear_index == CLEAR_PIXEL_COUNT-1) begin
                    state <= S_IDLE;
                end else begin
                    clear_index <= clear_index + 1'b1;
                    if(stream_logical_y==9'd239) begin
                        stream_logical_y<=0;
                        stream_logical_x<=(stream_logical_x==0)?9'd319:stream_logical_x-1'b1;
                    end else stream_logical_y<=stream_logical_y+1'b1;
                    state <= S_FILL_SETUP;
                end
                S_FILL_SETUP: begin delay_count <= 0; state <= S_FILL_PULSE; end
                S_FILL_PULSE: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_FILL_NEXT);
                end else delay_count <= delay_count + 1'b1;
                S_FILL_NEXT: if (clear_index == CLEAR_PIXEL_COUNT-1) begin
                    static_pending <= 1'b0;
                    state <= S_IDLE;
                end else begin
                    clear_index <= clear_index + 1'b1;
                    if(stream_logical_y==9'd239) begin
                        stream_logical_y<=0;
                        stream_logical_x<=(stream_logical_x==0)?9'd319:stream_logical_x-1'b1;
                    end else stream_logical_y<=stream_logical_y+1'b1;
                    state <= S_FILL_SETUP;
                end
                // Temporary diagnostic states retained for waveform comparison.
                S_BLACK_SETUP: begin delay_count <= 0; state <= S_BLACK_PULSE; end
                S_BLACK_PULSE: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_BLACK_NEXT);
                end else delay_count <= delay_count + 1'b1;
                S_BLACK_NEXT: if (clear_index == CLEAR_PIXEL_COUNT-1) state <= S_IDLE; else begin
                    clear_index <= clear_index + 1'b1;
                    state <= S_BLACK_SETUP;
                end
                // DISP_ORIENTATION=90 from the original LCD32 driver:
                // logical (x,y) -> LCD GRAM (x_hw,y_hw) = (y,319-x).
                // Store the upper-left hardware corner of a 5x5 mark.
                S_IDLE: if(TARGET_CROSS && test_complete && !completion_shown) begin
                    completion_frame<=1;
                    completion_shown<=1;
                    touch_mark_valid<=0;
                    clear_index<=0;clear_x<=0;clear_y<=319;
                    stream_logical_x<=0;stream_logical_y<=0;
                    state<=S_CLEAR_X;
                end else if (clear_screen && !STATIC_TEST_POINT && !TARGET_CROSS) begin
                    // Live-mode screen clear: white the whole frame, no mark.
                    touch_mark_valid <= 1'b0;
                    clear_index <= 17'd0;
                    clear_x <= 10'd0;
                    clear_y <= 9'd319;
                    state <= S_CLEAR_X;
                end else if (static_pending) begin
                    // Center of the logical 320x240 display, transformed
                    // to GRAM (x_hw,y_hw)=(120,159).
                    draw_x <= 9'd120;
                    draw_y <= 9'd159;
                    draw_dx <= 0; draw_dy <= 0;
                    static_pending <= 1'b0;
                    state <= S_DRAW_X;
                end else if (point_valid) begin
                    if (STATIC_TEST_POINT || TARGET_CROSS) begin
                        completion_frame<=0;completion_shown<=0;
                        // Translate logical coordinates to the actual GRAM
                        // traversal, including the initial hardware row 319.
                        touch_mark_index <= logical_to_stream(point_x, point_y);
                        target_center_x <= (point_x>9'd319)?9'd319:point_x;
                        target_center_y <= (point_y>9'd239)?9'd239:point_y;
                        stream_logical_x <= 0; stream_logical_y <= 0;
                        touch_mark_valid <= 1'b1;
                        clear_index <= 17'd0;
                        clear_x <= 10'd0;
                        clear_y <= 9'd319;
                        state <= S_CLEAR_X;
                    end else begin
                        // Live stroke mode: draw a 5x5 mark at the point without
                        // clearing the frame, so a drag leaves a visible stroke.
                        completion_frame<=0;completion_shown<=0;
                        touch_mark_valid <= 1'b0;
                        draw_x <= (point_y > 235) ? 235 : point_y;
                        draw_y <= (point_x > 315) ? 0 : (315 - point_x);
                        draw_dx <= 0; draw_dy <= 0;
                        state <= S_DRAW_X;
                    end
                end
                S_DRAW_X: begin delay_count <= 0; state <= S_DRAW_X_CMD_PULSE; end
                S_DRAW_X_CMD_PULSE: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_DRAW_X_SETUP);
                end else delay_count <= delay_count + 1'b1;
                S_DRAW_X_SETUP: begin delay_count <= 0; state <= S_DRAW_XP; end
                S_DRAW_XP: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_DRAW_X_GAP);
                end else delay_count <= delay_count + 1'b1;
                S_DRAW_X_GAP: begin delay_count <= 0; state <= S_DRAW_Y; end
                S_DRAW_Y: begin delay_count <= 0; state <= S_DRAW_Y_CMD_PULSE; end
                S_DRAW_Y_CMD_PULSE: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_DRAW_Y_SETUP);
                end else delay_count <= delay_count + 1'b1;
                S_DRAW_Y_SETUP: begin delay_count <= 0; state <= S_DRAW_YP; end
                S_DRAW_YP: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_DRAW_Y_GAP);
                end else delay_count <= delay_count + 1'b1;
                S_DRAW_Y_GAP: begin delay_count <= 0; state <= S_DRAW_RAM; end
                S_DRAW_RAM: begin delay_count <= 0; state <= S_DRAW_RAM_CMD_PULSE; end
                S_DRAW_RAM_CMD_PULSE: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_DRAW_RAM_SETUP);
                end else delay_count <= delay_count + 1'b1;
                S_DRAW_RAM_SETUP: begin delay_count <= 0; state <= S_DRAW_RAMP; end
                S_DRAW_RAMP: if (delay_count == WRITE_HOLD_CYCLES-1) begin
                    delay_count <= 0; finish_write(S_DRAW_NEXT);
                end else delay_count <= delay_count + 1'b1;
                S_DRAW_NEXT: begin
                    if (draw_dx == 4 && draw_dy == 4) begin
                        if (point_pending) begin
                            draw_x <= (pend_y > 235) ? 235 : pend_y;
                            draw_y <= (pend_x > 315) ? 0 : (315 - pend_x);
                            draw_dx <= 0; draw_dy <= 0; point_pending <= 1'b0; state <= S_DRAW_X;
                        end else if (point_valid) begin
                            draw_x <= (point_y > 235) ? 235 : point_y;
                            draw_y <= (point_x > 315) ? 0 : (315 - point_x);
                            draw_dx <= 0; draw_dy <= 0; state <= S_DRAW_X;
                        end
                        else state <= S_IDLE;
                    end else if (draw_dx == 4) begin draw_dx <= 0; draw_dy <= draw_dy + 1'b1; state <= S_DRAW_X; end
                    else begin draw_dx <= draw_dx + 1'b1; state <= S_DRAW_X; end
                end
                S_WRITE_HOLD: state <= resume_state;
                default: state <= S_RESET;
            endcase
        end
    end
endmodule
