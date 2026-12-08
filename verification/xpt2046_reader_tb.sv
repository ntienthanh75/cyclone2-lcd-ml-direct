`timescale 1ns/1ps
// Pin-level mode-0 slave: no hierarchical access to reader state.
module xpt2046_reader_tb;
    parameter CHECK_EARLY_RELEASE = 0;
    parameter CHECK_HOLD_DIAGNOSTIC = 0;
    localparam integer HOLD_INTERVAL = 17;
    parameter CHECK_IRQ_RETRIGGER = 0;
    parameter RELEASE_CYCLES = 1;
    parameter USE_MISO_SYNC = 0;
    parameter DOUT_DELAY_NS = 0;
    parameter SPI_DIV = 3;
    parameter MODEL_PENIRQ = 0;
    parameter POISON_PADDING = 0;
    parameter CHECK_CONVERSION_DATA = 1;
    reg clk=0, reset_n=0, touch_irq_n=1, touch_miso=0;
    wire touch_cs_n, touch_sclk, touch_mosi, busy, sample_valid;
    wire [11:0] raw_x, raw_y;
    wire conversion_valid;
    wire [11:0] conversion_adc;
    wire [2:0] conversion_ordinal;
    reg passed=0, abort_allowed=0;
    integer pattern=0, press_tx=0, total_tx=0, rises=0, samples=0;
    integer before_samples, before_tx, k;
    reg [15:0] response;
    reg [7:0] observed_command;
    reg prev_valid=0, prev_conversion_valid=0;
    integer completed_events=0, conversion_events=0, batch_conversions=0;
    integer expected_adc=0, expected_ordinal=0;
    time publication_at=0;
    integer publications_this_press=0;
    time cs_high_since=0, cs_low_at=0, last_rise_at=0, last_fall_at=0, mosi_changed_at=0;
    always #100 clk=~clk; // Actual 5 MHz processing domain.
    reg miso_meta=0,miso_sync=0;
    wire reader_miso=USE_MISO_SYNC ? miso_sync : touch_miso;
    reg irq_meta=1,irq_sync=1;
    wire reader_irq=MODEL_PENIRQ ? irq_sync : touch_irq_n;
    // X/Y conversion masks PENIRQ low; CS-high intervals restore pen state.
    // Two stages match the board wrapper. This is not an analog RC model.
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin irq_meta<=1;irq_sync<=1;end
        else begin irq_meta<=touch_cs_n ? touch_irq_n : 1'b0;irq_sync<=irq_meta;end
    end
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin miso_meta<=0;miso_sync<=0;end
        else begin miso_meta<=touch_miso;miso_sync<=miso_meta;end
    end
    xpt2046_reader #(.CLOCK_DIV(SPI_DIV), .RELEASE_CONFIRM_CYCLES(RELEASE_CYCLES),
        .DIAGNOSTIC_BATCHES(CHECK_HOLD_DIAGNOSTIC ? 3 : 1),
        .DIAGNOSTIC_INTERVAL_CYCLES(HOLD_INTERVAL)) dut (
        .touch_miso(reader_miso),.clk(clk),.reset_n(reset_n),.touch_irq_n(reader_irq),
        .touch_cs_n(touch_cs_n),.touch_sclk(touch_sclk),.touch_mosi(touch_mosi),
        .busy(busy),.sample_valid(sample_valid),.raw_x(raw_x),.raw_y(raw_y),
        .conversion_valid(conversion_valid),.conversion_adc(conversion_adc),
        .conversion_ordinal(conversion_ordinal));
    function automatic [11:0] adc(input integer p, input integer tx);
        begin
            case (p)
                0: case (tx)
                    0: adc=1; 1: adc=4095; 2: adc=17; 3: adc=3001;
                    4: adc=2048; 5: adc=77; 6: adc=4095; default: adc=0;
                endcase
                1: case (tx)
                    0: adc=4000; 1: adc=3; 2: adc=3300; 3: adc=7;
                    4: adc=2000; 5: adc=11; 6: adc=101; default: adc=4095;
                endcase
                2: adc=4095;
                default: adc=0;
            endcase
        end
    endfunction
    // Absolute pin requirements from XPT2046 Table 9, not CLOCK_DIV echoes.
    always @(touch_mosi) begin
        if (reset_n && !touch_cs_n && rises>0 && $time-last_rise_at < 50)
            $fatal(1,"DIN hold below datasheet 50ns");
        mosi_changed_at=$time;
    end
    always @(negedge reset_n) begin
        completed_events=0;
        conversion_events=0;
        batch_conversions=0;
        prev_conversion_valid=0;
    end
    always @(negedge touch_cs_n) if (reset_n) begin
        if (touch_sclk !== 0) $fatal(1,"SPI CS asserted with non-idle clock");
        // Project CS-high allowance covers slave DOUT disable (Table 9 max200ns).
        if (total_tx && $time-cs_high_since < 200) $fatal(1,"SPI CS-high allowance too short");
        expected_adc=adc(pattern,press_tx%8);
        expected_ordinal=press_tx%8;
        if (expected_ordinal==0) begin
            batch_conversions=0;
            if (CHECK_HOLD_DIAGNOSTIC && press_tx>0 &&
                $time-publication_at != HOLD_INTERVAL*200)
                $fatal(1,"Diagnostic repeat did not start exactly interval clocks after publication");
        end
        response=POISON_PADDING ? {1'b1,adc(pattern,press_tx%8),3'b101}
                                : {1'b0,adc(pattern,press_tx%8),3'b000};
        press_tx=press_tx+1; total_tx=total_tx+1;
        rises=0; observed_command=0; cs_low_at=$time;
    end
    always @(posedge touch_sclk) if (reset_n && !touch_cs_n) begin
        if (rises==0) begin
            if ($time-cs_low_at < 100) $fatal(1,"CS setup below datasheet 100ns");
        end else if ($time-last_fall_at < 200)
            $fatal(1,"DCLK low below datasheet 200ns");
        if ($time-mosi_changed_at < 100) $fatal(1,"DIN setup below datasheet 100ns");
        last_rise_at=$time;
        if (rises<8) observed_command={observed_command[6:0],touch_mosi};
        else if (touch_mosi !== 0) $fatal(1,"MOSI dummy bits must be zero");
        rises=rises+1;
    end
    always @(negedge touch_sclk) if (reset_n) begin
        // Includes the final clock edge, even when CS deasserts simultaneously.
        if (rises>0 && $time-last_rise_at < 200) $fatal(1,"DCLK high below datasheet 200ns");
        last_fall_at=$time;
        if (rises>=8 && rises<24) touch_miso <= #(DOUT_DELAY_NS) response[23-rises];
        else touch_miso <= #(DOUT_DELAY_NS) 0;
    end
    always @(posedge touch_cs_n) begin
        cs_high_since=$time;
        if (reset_n && !abort_allowed && total_tx) begin
            if (rises != 24) $fatal(1,"SPI transaction has %0d clocks, expected 24",rises);
            if (observed_command !== ((press_tx%2) ? 8'hD0 : 8'h90))
                $fatal(1,"Wrong MOSI command %h in transaction %0d",observed_command,press_tx);
            completed_events=completed_events+1;
        end
    end
    always @(posedge clk) begin
        #1;
        if (reset_n) begin
            if (sample_valid && prev_valid) $fatal(1,"sample_valid wider than one cycle");
            if (conversion_valid && prev_conversion_valid) $fatal(1,"conversion_valid wider than one cycle");
            if (conversion_valid !== (conversion_events < completed_events))
                $fatal(1,"Conversion valid missing, extra or delayed relative to completed pin frame");
            if (conversion_valid) begin
                if (conversion_ordinal !== expected_ordinal[2:0])
                    $fatal(1,"Conversion ordinal got %0d expected %0d",conversion_ordinal,expected_ordinal);
                if (CHECK_CONVERSION_DATA && conversion_adc !== expected_adc[11:0])
                    $fatal(1,"Conversion %0d got %0d expected %0d",expected_ordinal,conversion_adc,expected_adc);
                if (!touch_cs_n || touch_sclk) $fatal(1,"Conversion valid before idle bus");
                conversion_events=conversion_events+1;
                batch_conversions=batch_conversions+1;
            end
            if (sample_valid) begin
                samples=samples+1;
                publications_this_press=publications_this_press+1;
                publication_at=$time-1;
                if (CHECK_HOLD_DIAGNOSTIC && publications_this_press>3)
                    $fatal(1,"More than three publications in one diagnostic contact");
                if (batch_conversions!=8) $fatal(1,"Published pair without eight conversion events");
                if (busy || !touch_cs_n || touch_sclk) $fatal(1,"Invalid bus/busy at publication");
            end
        end else if (conversion_valid || conversion_adc || conversion_ordinal)
            $fatal(1,"Reset did not clear conversion debug outputs");
        prev_valid=sample_valid;
        prev_conversion_valid=conversion_valid;
    end
    task automatic idle_check(input integer cycles);
        integer start_tx;
        begin
            start_tx=total_tx;
            repeat(cycles) @(negedge clk);
            if (total_tx != start_tx || busy || sample_valid || !touch_cs_n || touch_sclk)
                $fatal(1,"Reader not idle");
        end
    endtask
    task automatic start_press(input integer p);
        begin
            @(negedge clk); pattern=p; press_tx=0; publications_this_press=0; touch_irq_n=0;
        end
    endtask
    task automatic check_press(input integer p, input integer ex, input integer ey);
        integer n, t;
        begin
            n=samples; start_press(p);
            wait(sample_valid===1); #2;
            if (raw_x !== ex || raw_y !== ey || press_tx != 8 || samples != n+1)
                $fatal(1,"Pattern %0d got (%0d,%0d) tx=%0d expected (%0d,%0d)",p,raw_x,raw_y,press_tx,ex,ey);
            t=total_tx;
            repeat(300) @(negedge clk);
            if (samples != n+1 || total_tx != t) $fatal(1,"Held press retriggered");
            // A pulse entirely between sampling edges is not a new press.
            #20 touch_irq_n=1; #20 touch_irq_n=0;
            repeat(10) @(negedge clk);
            if (total_tx != t) $fatal(1,"Unsampled IRQ bounce retriggered");
            touch_irq_n=1; idle_check(10);
        end
    endtask
    initial begin
        repeat(3) @(negedge clk); reset_n=1;
        idle_check(40);
        if (CHECK_HOLD_DIAGNOSTIC) begin
            before_samples=samples;
            start_press(0);
            wait(samples==before_samples+3); #2;
            if(press_tx!=24 || raw_x!=1540 || raw_y!=1793)
                $fatal(1,"Held contact did not produce exactly three unchanged batches");
            idle_check(HOLD_INTERVAL*4+20);
            if(samples!=before_samples+3 || press_tx!=24)
                $fatal(1,"Unexpected fourth held batch");

            // A one-cycle high on the expiry clock takes priority over retry.
            touch_irq_n=1; idle_check(RELEASE_CYCLES+2);
            start_press(1); wait(sample_valid===1); #2;
            repeat(HOLD_INTERVAL) @(negedge clk);
            before_samples=samples; before_tx=total_tx;
            touch_irq_n=1; @(negedge clk); touch_irq_n=0;
            idle_check(HOLD_INTERVAL*4+20);
            if(samples!=before_samples || total_tx!=before_tx)
                $fatal(1,"Short IRQ-high indication did not inhibit remaining repeats");
            // Only N qualified release clocks permit a fresh contact.
            touch_irq_n=1; idle_check(RELEASE_CYCLES+2);
            start_press(2); wait(sample_valid===1); #2;
            repeat(3) @(negedge clk);
            before_samples=samples; before_tx=total_tx;
            touch_irq_n=1; idle_check(HOLD_INTERVAL*4+20);
            if(samples!=before_samples || total_tx!=before_tx)
                $fatal(1,"Release during interval launched another batch");

            // Only the final trusted publication check sees HIGH; IRQ returns
            // LOW before the first S_WAIT clock. No repeat may resurrect.
            start_press(0);
            before_samples=samples;
            wait(press_tx==8); @(posedge touch_cs_n);
            repeat(49) @(negedge clk); touch_irq_n=1;
            repeat(2) @(negedge clk); touch_irq_n=0;
            before_tx=total_tx;
            idle_check(HOLD_INTERVAL*4+20);
            if(samples!=before_samples || total_tx!=before_tx || batch_conversions!=8)
                $fatal(1,"Cancelled publication resurrected a diagnostic repeat");

            touch_irq_n=1; idle_check(RELEASE_CYCLES+2);
            start_press(0); wait(sample_valid===1); #2;
            repeat(3) @(negedge clk);
            reset_n=0; touch_irq_n=1;
            #1;
            if(!touch_cs_n || touch_sclk || busy || sample_valid || raw_x || raw_y || conversion_valid)
                $fatal(1,"Reset during diagnostic wait did not clear reader");
            repeat(3) @(negedge clk); reset_n=1;
            idle_check(HOLD_INTERVAL*2);
            before_samples=samples;
            start_press(1);
            wait(samples==before_samples+3); #2;
            if(press_tx!=24 || raw_x!=2350 || raw_y!=1029)
                $fatal(1,"Fresh diagnostic after reset did not restart cleanly");
            idle_check(HOLD_INTERVAL*4+20);
            if(samples!=before_samples+3 || press_tx!=24)
                $fatal(1,"Fourth diagnostic batch after reset");
            $display("PASS: hold diagnostic exactly 3 batches/24 transactions, interval17, no fourth, release/one-cycle expiry cancel, trusted-publication cancel, N5 rearm, reset/restart");
        end else if (CHECK_IRQ_RETRIGGER) begin
            // Characterization, not an assumption that the real IRQ has glitches.
            // The synthetic physical pen remains held; inject only an IRQ pulse.
            before_samples=samples; start_press(2);
            wait(sample_valid===1); #2;
            repeat(10) @(negedge clk);
            before_tx=total_tx;
            touch_irq_n=1;
            @(negedge clk); touch_irq_n=0; // Exactly one sampled high cycle.
            if(RELEASE_CYCLES>1) begin
                repeat(2000) @(negedge clk);
                if(samples!=before_samples+1 || total_tx!=before_tx)
                    $fatal(1,"Short IRQ pulse rearmed the qualified reader");
                // N-1 high cycles must not rearm; a low cycle resets the count.
                touch_irq_n=1;
                repeat(RELEASE_CYCLES-1) @(negedge clk);
                touch_irq_n=0;
                repeat(1500) @(negedge clk);
                if(samples!=before_samples+1 || total_tx!=before_tx)
                    $fatal(1,"Incomplete release confirmation rearmed reader");
                touch_irq_n=1;
                repeat(RELEASE_CYCLES) @(negedge clk);
                touch_irq_n=0;
            end
            wait(sample_valid===1); #2;
            if(samples!=before_samples+2 || total_tx!=before_tx+8 || raw_x!=4095 || raw_y!=4095)
                $fatal(1,"Reader retrigger characterization changed");
            if(RELEASE_CYCLES>1) begin
                // Reset partway through release qualification; reset starts a new
                // acquisition epoch, not a continuation of the old held press.
                repeat(10) @(negedge clk);
                touch_irq_n=1;
                repeat(RELEASE_CYCLES-1) @(negedge clk);
                reset_n=0;
                #1;
                if(!touch_cs_n || touch_sclk || busy || sample_valid || raw_x || raw_y ||
                   conversion_valid || conversion_adc || conversion_ordinal)
                    $fatal(1,"Reset during partial release did not clear outputs");
                repeat(3) @(negedge clk); reset_n=1;
                idle_check(RELEASE_CYCLES+10);
                before_samples=samples;
                check_press(1,2350,1029);
                // A new batch after reset still requires the entire N-cycle
                // confirmation; an old partial count must not cause rearming.
                start_press(2);
                wait(sample_valid===1); #2;
                repeat(10) @(negedge clk);
                before_tx=total_tx;
                touch_irq_n=1;
                repeat(RELEASE_CYCLES-1) @(negedge clk);
                touch_irq_n=0;
                repeat(2000) @(negedge clk);
                if(total_tx!=before_tx || samples!=before_samples+2)
                    $fatal(1,"Stale release count after reset rearmed reader");
                touch_irq_n=1;
                repeat(RELEASE_CYCLES) @(negedge clk);
                touch_irq_n=0;
                wait(sample_valid===1); #2;
                if(total_tx!=before_tx+8 || samples!=before_samples+3)
                    $fatal(1,"Full release after reset failed to rearm");
                $display("PASS: qualified IRQ release rejects 1 and N-1 cycles, accepts N, resets partial count; N=%0d",RELEASE_CYCLES);
            end
            else $display("PASS: CHARACTERIZATION REPRODUCED: one 200ns sampled IRQ-high pulse permits a second eight-transaction batch; not physical root-cause proof");
        end else if (CHECK_EARLY_RELEASE) begin
            before_samples=samples;
            start_press(0);
            repeat(12) @(posedge touch_sclk);
            @(negedge clk); touch_irq_n=1;
            repeat(2000) @(negedge clk);
            if (samples != before_samples)
                $fatal(1,"EARLY_RELEASE: reader published after pen release");
            idle_check(20);
            if(press_tx != 8 || batch_conversions!=8) $fatal(1,"Cancelled batch must finish its eight conversion events");
            // A fresh valid press must work after cancellation.
            check_press(1,2350,1029);
            // Release at the final response bit, not just early in the batch.
            before_samples=samples; start_press(0);
            wait(press_tx==8); repeat(24) @(posedge touch_sclk);
            @(negedge clk); touch_irq_n=1;
            repeat(120) @(negedge clk);
            if(samples != before_samples) $fatal(1,"Publication after late release");
            idle_check(20);
            if(batch_conversions!=8) $fatal(1,"Late cancellation lost conversion events");
            $display("PASS: reader early/late release suppression and next-press recovery");
        end else begin
            check_press(0,1540,1793); // Unequal X4 proves fourth X is included.
            check_press(1,2350,1029); // Fresh second press; floor division.
            before_samples=samples;
            start_press(1);
            repeat(10) @(posedge touch_sclk);
            @(negedge clk); abort_allowed=1; reset_n=0; touch_irq_n=1;
            #1;
            if (!touch_cs_n || touch_sclk || busy || sample_valid || raw_x || raw_y ||
                conversion_valid || conversion_adc || conversion_ordinal)
                $fatal(1,"Reset did not immediately clear transfer/output");
            repeat(3) @(negedge clk); reset_n=1; abort_allowed=0;
            idle_check(40);
            if (samples != before_samples) $fatal(1,"Reset leaked a sample");
            check_press(2,4095,4095); // Accumulator width / max sum.
            check_press(3,0,0);       // No stale accumulator content.
            $display("PASS: reader four presses, unequal averages, commands, 24 clocks, CS gaps, held press, reset, idle");
        end
        passed=1; $finish;
    end
    initial begin #(CHECK_HOLD_DIAGNOSTIC ? 10000000 : 5000000); $fatal(1,"Reader watchdog"); end
endmodule
