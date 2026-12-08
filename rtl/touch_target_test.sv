// Fixed LCD-target diagnostic; actual touch coordinates are deliberately absent.
// Release qualification is project policy, not a touch-controller timing rule.
module touch_target_test #(
    parameter integer RELEASE_CYCLES = 500000,
    parameter integer SINGLE_CENTER = 0,
    parameter integer REQUIRED_SAMPLES = 1
) (
    input wire clk,
    input wire reset_n,
    input wire restart, // Accepted only after the completed five-target test.
    input wire lcd_ready,
    input wire point_valid,
    input wire sample_valid, // Qualified raw sample token, before calibrated point.
    input wire irq_n,
    input wire reader_busy, // IRQ is trusted only outside ADC transactions.
    output reg [2:0] target_id,
    output reg [8:0] target_x,
    output reg [8:0] target_y,
    output reg draw_valid,
    output wire target_active,
    output wire done
);
    localparam [2:0] WAIT_READY=0, WAIT_START=1, WAIT_DONE=2,
                     ACTIVE=3, RELEASE=4, COMPLETE=5;
    localparam integer RELEASE_BITS = RELEASE_CYCLES>1 ? $clog2(RELEASE_CYCLES) : 1;
    reg [2:0] state;
    reg [RELEASE_BITS-1:0] release_count;
    reg pending_raw;
    localparam integer SAMPLE_BITS = REQUIRED_SAMPLES>1 ? $clog2(REQUIRED_SAMPLES+1) : 1;
    reg [SAMPLE_BITS-1:0] samples_seen;
    reg release_seen;
    wire cancel_hold = (REQUIRED_SAMPLES>1) && !reader_busy && irq_n &&
                       ((samples_seen!=0) || pending_raw || sample_valid);
    assign target_active=(state==ACTIVE);
    assign done=(state==COMPLETE);
    always @* begin
        case(target_id)
            0: begin target_x=32;  target_y=32;  end
            1: begin target_x=287; target_y=32;  end
            2: begin target_x=287; target_y=207; end
            3: begin target_x=32;  target_y=207; end
            4: begin target_x=160; target_y=120; end
            default: begin target_x=160; target_y=120; end
        endcase
    end
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin
            state<=WAIT_READY;
            target_id<=SINGLE_CENTER?3'd4:3'd0;
            draw_valid<=0;
            release_count<=0;
            pending_raw<=0;
            samples_seen<=0;release_seen<=0;
        end else begin
            draw_valid<=0;
            if(state!=ACTIVE) pending_raw<=0;
            case(state)
                WAIT_READY: begin
                    samples_seen<=0;release_seen<=0;
                    if(lcd_ready) begin
                        draw_valid<=1;
                        state<=WAIT_START;
                    end
                end
                // Both edges are required: idle HIGH alone is not a render ack.
                WAIT_START: if(!lcd_ready) state<=WAIT_DONE;
                WAIT_DONE: begin
                    // A complete stable pen-up interval is required AFTER the
                    // LCD acknowledges rendering. Either low restarts it.
                    if(!lcd_ready || !irq_n) release_count<=0;
                    else if(release_count==RELEASE_CYCLES-1) begin
                        release_count<=0;
                        state<=ACTIVE;
                    end else release_count<=release_count+1'b1;
                end
                ACTIVE: begin
                    if(sample_valid) pending_raw<=1;
                    // Remember a trusted idle release even if a qualified raw
                    // token is still awaiting its calibrated point. ADC IRQ
                    // levels are deliberately excluded from this decision.
                    if(cancel_hold) release_seen<=1;
                    if(point_valid && pending_raw) begin
                        pending_raw<=0;
                        samples_seen<=samples_seen+1'b1;
                        if(samples_seen==REQUIRED_SAMPLES-1 || release_seen || cancel_hold) begin
                            release_count<=0;
                            state<=RELEASE;
                        end
                    end else if((release_seen || cancel_hold) && !pending_raw && !sample_valid) begin
                        // Early release ends an incomplete trial instead of
                        // waiting forever for repeat batches the reader cancelled.
                        release_count<=0;
                        state<=RELEASE;
                    end
                end
                RELEASE: if(!irq_n) release_count<=0;
                         else if(release_count==RELEASE_CYCLES-1) begin
                             release_count<=0;
                             if(SINGLE_CENTER || target_id==4) state<=COMPLETE;
                             else begin target_id<=target_id+1'b1; state<=WAIT_READY; end
                         end else release_count<=release_count+1'b1;
                COMPLETE: if(restart) begin
                    // Restart only the UI test. Reader/recorder state is untouched.
                    target_id<=SINGLE_CENTER?3'd4:3'd0;
                    release_count<=0;
                    pending_raw<=0;
                    samples_seen<=0;release_seen<=0;
                    draw_valid<=0;
                    state<=WAIT_READY;
                end
                default: state<=WAIT_READY;
            endcase
        end
    end
endmodule
