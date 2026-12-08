// Nios-free XPT2046 raw touch reader.
//
// The reader follows the protocol used by the previously working Nios
// application: command 0xD0 for X, command 0x90 for Y, SPI mode 0, and
// sixteen response clocks.  The 16-bit response is reduced exactly as the
// Nios code did: response >> 3, producing a 12-bit ADC sample.
//
// This block intentionally does not calibrate coordinates, draw to the LCD,
// or run the ML core. By default it emits one raw X/Y pair per press so those functions
// can be verified independently. Four X/Y conversions are floor-averaged;
// averaging reduces noise but cannot guarantee rejection of a bad conversion.
// PENIRQ is not trusted while the ADC is measuring. A final settled check
// suppresses publication if the pen is released; it is not a debounce filter
// and cannot prove continuous contact throughout the complete batch.
module xpt2046_reader #(
    parameter integer CLOCK_DIV = 25, // 50 MHz / (2*25) = 1 MHz SCLK
    // After final CS deassertion, allow PENIRQ and an external synchronizer
    // to settle before deciding whether this batch still represents a press.
    // 50 cycles = 10us at the board's 5MHz processing clock (1us at 50MHz).
    // This allowance needs validation against the actual panel/pull-up.
    parameter integer PENIRQ_SETTLE_CYCLES = 50,
    // Design release policy, NOT a universal datasheet debounce constant.
    // Board wrapper selects its existing 100ms policy; default preserves clients.
    parameter integer RELEASE_CONFIRM_CYCLES = 1,
    // Explicit hold-comparison diagnostic only. Default stays one batch/press.
    // The interval is observation spacing, NOT an ADC/panel settling constant.
    parameter integer DIAGNOSTIC_BATCHES = 1,
    parameter integer DIAGNOSTIC_INTERVAL_CYCLES = 1
) (
    input  wire        clk,
    input  wire        reset_n,
    input  wire        touch_irq_n,
    input  wire        touch_miso,
    output reg         touch_cs_n,
    output reg         touch_sclk,
    output reg         touch_mosi,
    output reg         busy,
    output reg         sample_valid,
    output reg [11:0]  raw_x,
    output reg [11:0]  raw_y,
    // Passive recorder outputs; valid one cycle at each completed conversion.
    output reg conversion_valid,
    output reg [11:0] conversion_adc,
    output reg [2:0] conversion_ordinal
);

    localparam [1:0] S_IDLE = 2'd0;
    localparam [1:0] S_SPI  = 2'd1;
    localparam [2:0] S_WAIT = 3'd2;
    localparam [2:0] S_GAP  = 3'd3;
    localparam [2:0] S_START_Y = 3'd4;
    localparam [2:0] S_PUBLISH = 3'd5;

    reg [2:0] state;
    reg       axis_y;
    reg [4:0] bit_index;
    reg [15:0] rx_shift;
    reg [7:0] command;
    reg [15:0] divider;
    reg [1:0] sample_count;
    reg [13:0] sum_x;
    reg [13:0] sum_y;
    localparam integer RELEASE_BITS = (RELEASE_CONFIRM_CYCLES>1) ? $clog2(RELEASE_CONFIRM_CYCLES) : 1;
    reg [RELEASE_BITS-1:0] release_count;
    localparam integer DIAG_BATCH_BITS = (DIAGNOSTIC_BATCHES>1) ? $clog2(DIAGNOSTIC_BATCHES) : 1;
    localparam integer DIAG_INTERVAL_BITS = (DIAGNOSTIC_INTERVAL_CYCLES>1) ? $clog2(DIAGNOSTIC_INTERVAL_CYCLES) : 1;
    reg [DIAG_BATCH_BITS-1:0] diagnostic_remaining;
    reg [DIAG_INTERVAL_BITS-1:0] diagnostic_interval;

    wire divider_tick = (divider == CLOCK_DIV-1);

    function [11:0] response_to_adc;
        input [15:0] response;
        begin
            response_to_adc = response[14:3];
        end
    endfunction

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state       <= S_IDLE;
            axis_y      <= 1'b0;
            bit_index   <= 5'd0;
            rx_shift    <= 16'd0;
            command     <= 8'd0;
            divider     <= 16'd0;
            sample_count<= 2'd0;
            sum_x       <= 14'd0;
            sum_y       <= 14'd0;
            release_count <= 0;
            diagnostic_remaining <= 0;
            diagnostic_interval <= 0;
            touch_cs_n  <= 1'b1;
            touch_sclk  <= 1'b0;
            touch_mosi  <= 1'b0;
            busy        <= 1'b0;
            sample_valid<= 1'b0;
            raw_x       <= 12'd0;
            raw_y       <= 12'd0;
            conversion_valid <= 1'b0;
            conversion_adc <= 12'd0;
            conversion_ordinal <= 3'd0;
        end else begin
            sample_valid <= 1'b0;
            conversion_valid <= 1'b0;

            case (state)
                S_IDLE: begin
                    divider <= 16'd0;
                    touch_cs_n <= 1'b1;
                    touch_sclk <= 1'b0;
                    touch_mosi <= 1'b0;
                    busy <= 1'b0;
                    if (!touch_irq_n) begin
                        diagnostic_remaining <= DIAGNOSTIC_BATCHES-1;
                        diagnostic_interval <= 0;
                        axis_y     <= 1'b0;
                        command    <= 8'hD0;
                        bit_index  <= 5'd0;
                        rx_shift   <= 16'd0;
                        sample_count <= 2'd0;
                        sum_x      <= 14'd0;
                        sum_y      <= 14'd0;
                        touch_cs_n <= 1'b0;
                        touch_mosi <= 1'b1; // command bit 7 of 0xD0
                        busy       <= 1'b1;
                        state      <= S_SPI;
                    end
                end

                S_SPI: begin
                    if (divider_tick) begin
                        divider <= 16'd0;
                        if (!touch_sclk) begin
                            // Rising edge: sample MISO in SPI mode 0.
                            touch_sclk <= 1'b1;
                            if (bit_index >= 5'd8)
                                rx_shift <= {rx_shift[14:0], touch_miso};
                        end else begin
                            // Falling edge: prepare the next MOSI bit.
                            touch_sclk <= 1'b0;
                            if (bit_index == 5'd23) begin
                                conversion_valid <= 1'b1;
                                conversion_adc <= response_to_adc(rx_shift);
                                conversion_ordinal <= {sample_count,axis_y};
                                touch_cs_n <= 1'b1;
                                touch_mosi <= 1'b0;
                                if (!axis_y) begin
                                    // The final response bit was already
                                    // sampled on the preceding rising edge;
                                    // do not shift it a second time here.
                                    sum_x  <= sum_x + response_to_adc(rx_shift);
                                    axis_y <= 1'b1;
                                    command <= 8'h90;
                                    bit_index <= 5'd0;
                                    rx_shift <= 16'd0;
                                    // Release CS for at least one system-clock
                                    // cycle before starting the Y conversion.
                                    // XPT2046 uses this edge to latch the X
                                    // conversion and reset its serial frame.
                                    state <= S_GAP;
                                end else begin
                                    if (sample_count == 2'd3) begin
                                        // The fourth X response is already in
                                        // sum_x. Include the fourth Y response
                                        // before publishing the averaged pair.
                                        raw_x <= sum_x >> 2;
                                        raw_y <= (sum_y + response_to_adc(rx_shift)) >> 2;
                                        state <= S_PUBLISH;
                                    end else begin
                                        sum_y <= sum_y + response_to_adc(rx_shift);
                                        sample_count <= sample_count + 1'b1;
                                        // Continue this batch. Pen state is
                                        // checked after the final conversion.
                                        axis_y <= 1'b0;
                                        command <= 8'hD0;
                                        state <= S_GAP;
                                    end
                                end
                            end else begin
                                bit_index <= bit_index + 1'b1;
                                if (bit_index + 1'b1 < 5'd8)
                                    touch_mosi <= command[7-(bit_index + 1'b1)];
                                else
                                    touch_mosi <= 1'b0;
                            end
                        end
                    end else begin
                        divider <= divider + 1'b1;
                    end
                end

                S_PUBLISH: begin
                    // Commands have PD0=0, so PENIRQ is re-enabled after
                    // conversion. Keep CS high and SCLK idle while settling.
                    // Checking only during SPI can mistake ADC-driven IRQ
                    // levels for the physical pen state (datasheet pp24-25).
                    if (divider == PENIRQ_SETTLE_CYCLES-1) begin
                        sample_valid <= !touch_irq_n;
                        // This final IRQ check is trusted. A cancelled batch
                        // must not resume repeats if IRQ returns low in S_WAIT.
                        if (touch_irq_n) diagnostic_remaining <= 0;
                        diagnostic_interval <= 0;
                        busy <= 1'b0;
                        divider <= 16'd0;
                        release_count <= 0;
                        state <= S_WAIT;
                    end else divider <= divider + 1'b1;
                end

                S_WAIT: begin
                    busy <= 1'b0;
                    // IRQ is trusted only after the final settle phase.
                    // Any released indication cancels all diagnostic repeats,
                    // even if too short to qualify as a new physical contact.
                    if (touch_irq_n) begin
                        diagnostic_remaining <= 0;
                        diagnostic_interval <= 0;
                        if (release_count == RELEASE_CONFIRM_CYCLES-1) begin
                            release_count <= 0;
                            state <= S_IDLE;
                        end else release_count <= release_count + 1'b1;
                    end else begin
                        release_count <= 0;
                        if (diagnostic_remaining != 0) begin
                            if (diagnostic_interval == DIAGNOSTIC_INTERVAL_CYCLES-1) begin
                                diagnostic_remaining <= diagnostic_remaining-1'b1;
                                diagnostic_interval <= 0;
                                // Same batch initialization as a fresh press;
                                // commands, framing and SPI timing stay unchanged.
                                axis_y <= 1'b0;
                                command <= 8'hD0;
                                bit_index <= 5'd0;
                                rx_shift <= 16'd0;
                                sample_count <= 2'd0;
                                sum_x <= 14'd0;
                                sum_y <= 14'd0;
                                divider <= 16'd0;
                                touch_cs_n <= 1'b0;
                                touch_sclk <= 1'b0;
                                touch_mosi <= 1'b1;
                                busy <= 1'b1;
                                state <= S_SPI;
                            end else diagnostic_interval <= diagnostic_interval+1'b1;
                        end else diagnostic_interval <= 0;
                    end
                end

                S_GAP: begin
                    // One full clk cycle with CS high separates X and Y.
                    divider <= 16'd0;
                    touch_cs_n <= 1'b1;
                    touch_sclk <= 1'b0;
                    touch_mosi <= 1'b0;
                    state <= S_START_Y;
                end

                S_START_Y: begin
                    // Begin the next command only after the visible CS-high
                    // gap.  A repeated X/Y pair must restart the serial bit
                    // counter and receive shift register; otherwise the
                    // second touch conversion is decoded from stale state.
                    bit_index <= 5'd0;
                    rx_shift <= 16'd0;
                    divider <= 16'd0;
                    touch_cs_n <= 1'b0;
                    touch_mosi <= command[7];
                    state <= S_SPI;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
