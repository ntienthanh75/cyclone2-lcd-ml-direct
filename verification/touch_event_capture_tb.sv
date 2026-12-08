`timescale 1ns/1ps
// Pin-level recorder protocol tests; stimulus crosses clock edges asynchronously.
module touch_event_capture_tb;
    reg clk=0,reset_n=0,sample_valid=0,point_valid=0,capture_end=0;
    reg [11:0] raw_x=0,raw_y=0;
    reg conversion_valid=0,reader_busy=0,touch_cs_n=1;
    reg [11:0] conversion_adc=0;
    reg [2:0] conversion_ordinal=0;
    reg target_event_valid=0;
    reg [2:0] target_id=0;
    reg [8:0] target_x=0,target_y=0;
    reg [8:0] point_x=0,point_y=0;
    reg lcd_point_valid=0,lcd_ready=0,irq_sync=1,pipeline_reset_n=1;
    reg [15:0] command_async=0;
    wire [159:0] response;
    reg passed=0;
    integer i;
    reg [159:0] held;
    reg [31:0] first_tick,last_tick;
    always #100 clk=~clk;
    touch_event_capture dut (.*);
    task automatic request(input integer freeze,input integer header,input integer clear,input integer addr);
        reg token;
        integer n;
        begin
            token=command_async[7];
            #37;command_async=(freeze?16'h001:0)|(header?16'h200:0)|(clear?16'h100:0)|(addr<<1)|(token?16'h080:0)|(command_async & 16'h0400);
            repeat(8) @(negedge clk); // bundled address/control settle before request
            #29;command_async[7]=!token;
            n=0;
            while((response[159:144]!==16'h4c43 || response[128]!==!token) && n<100) begin
                @(negedge clk);n=n+1;
            end
            if(n==100 || response[143:140]!==4'd1) $fatal(1,"Recorder command ack/version timeout");
            if(response[129] !== (header || clear)) $fatal(1,"Wrong response kind");
        end
    endtask
    task automatic event_pair(input integer x,input integer y,input integer ready,input integer running);
        begin
            @(negedge clk);raw_x=x;raw_y=y;sample_valid=1;irq_sync=0;
            @(negedge clk);sample_valid=0;point_valid=1;point_x=159;point_y=119;
            lcd_point_valid=1;lcd_ready=ready;pipeline_reset_n=running;
            @(negedge clk);point_valid=0;lcd_point_valid=0;
        end
    endtask
    task automatic header_check(input integer count,input integer lost,input integer sequence_count);
        begin
            request(1,1,0,0);
            if(response[139] || !response[130] || response[137:131]!==count ||
               response[127:120]!==8'hd6 || response[119:116]!==4'd1 || response[115:112]!==4'd2 ||
               response[111:80]!==sequence_count || response[47:16]!==lost || response[15:9]!==count)
                $fatal(1,"Header mismatch count=%0d lost=%0d seq=%0d",response[137:131],response[47:16],response[111:80]);
        end
    endtask
    initial begin
        repeat(3) @(negedge clk);reset_n=1;
        request(0,1,0,0);
        if(!response[139] || response[127:0]!==128'd0) $fatal(1,"Running read must be invalid and zero");
        event_pair(2050,3150,0,1);
        header_check(2,0,2);
        request(1,0,0,0);
        if(response[139] || response[115:112]!==4'd0 || response[111:80]!==32'd0 ||
           response[47:36]!==12'd2050 || response[35:24]!==12'd3150 || response[5])
            $fatal(1,"Raw record corrupted or misclassified");
        first_tick=response[79:48];
        request(1,0,0,1);
        if(response[139] || response[115:112]!==4'd1 || response[111:80]!==32'd1 ||
           response[23:15]!==9'd159 || response[14:6]!==9'd119 || response[5:0]!==6'b110001)
            $fatal(1,"Calibrated busy-drop record mismatch");
        if(response[79:48]!==first_tick+32'd1) $fatal(1,"Raw/point timestamp association");
        held=response;
        event_pair(1,2,1,1); // Frozen: events ignored, retained response unchanged.
        if(response!==held) $fatal(1,"Read payload/ack not held");
        header_check(2,0,2);
        request(1,0,0,63);
        if(!response[139] || response[127:0]!==128'd0) $fatal(1,"Out-of-range read leaked stale RAM");
        request(1,1,1,0); // Clear recording, never functional pipeline state.
        header_check(0,0,0);
        request(1,0,0,0);
        if(!response[139] || response[127:0]!==0) $fatal(1,"Clear exposed stale records");
        @(negedge clk);command_async[0]=0;
        repeat(6) @(negedge clk);
        event_pair(4000,3900,1,0);
        header_check(2,0,2);request(1,0,0,1);
        if(response[2] || response[0]) $fatal(1,"Reset-inhibited writer falsely accepted");
        request(1,1,1,0);
        @(negedge clk);command_async[0]=0;
        repeat(6) @(negedge clk);
        // Simultaneous events explicitly lose raw and retain the point at seq1.
        raw_x=17;raw_y=31;point_x=2;point_y=3;
        sample_valid=1;point_valid=1;lcd_point_valid=1;lcd_ready=1;pipeline_reset_n=1;
        @(negedge clk);sample_valid=0;point_valid=0;lcd_point_valid=0;
        header_check(1,1,2);request(1,0,0,0);
        if(response[115:112]!==4'd1 || response[111:80]!==32'd1 || !response[138] || !response[2])
            $fatal(1,"Simultaneous-event priority/loss not reported");
        request(1,1,1,0);
        @(negedge clk);command_async[0]=0;
        repeat(6) @(negedge clk);
        for(i=0;i<64;i=i+1) begin
            raw_x=i;raw_y=4095-i;sample_valid=1;
            @(negedge clk);sample_valid=0;
            @(negedge clk);
        end
        header_check(64,0,64);
        request(1,0,0,0);if(response[47:36]!==0) $fatal(1,"First slot overwritten");
        request(1,0,0,63);if(response[47:36]!==12'd63 || response[111:80]!==32'd63) $fatal(1,"Last slot missing");
        held=response;
        @(negedge clk);command_async[0]=0;
        repeat(6) @(negedge clk);
        event_pair(500,600,1,1);
        sample_valid=1;point_valid=1;
        @(negedge clk);sample_valid=0;point_valid=0;
        if(response!==held) $fatal(1,"Response mutated while recording resumed");
        request(0,1,1,0); // Running clear forbidden, must not erase counters.
        if(!response[139] || response[127:0]!==0) $fatal(1,"Running clear was accepted");
        header_check(64,4,68);
        request(1,0,0,0);if(response[47:36]!==0) $fatal(1,"Full-buffer loss overwrote slot0");
        request(1,0,0,63);if(response[47:36]!==12'd63) $fatal(1,"Full-buffer loss overwrote slot63");
        last_tick=response[79:48];
        if(last_tick<=first_tick) $fatal(1,"Timestamp unexpectedly reset on clear");
        // Reset during a requested response clears the published payload immediately.
        #41;command_async[7]=!command_async[7];#211;reset_n=0;
        #1;if(response!==0) $fatal(1,"Reset leaked a response");
        command_async=0;repeat(4) @(negedge clk);reset_n=1;
        header_check(0,0,0);
        // Legacy mode ignores both optional diagnostic event kinds.
        @(negedge clk);irq_sync=1;
        repeat(3) @(negedge clk);
        @(negedge clk);command_async[0]=0;
        repeat(6) @(negedge clk);
        conversion_valid=1;conversion_adc=12'habc;conversion_ordinal=7;irq_sync=0;
        @(negedge clk);conversion_valid=0;
        repeat(3) @(negedge clk);
        header_check(0,0,0);
        // Enable detail while frozen; baseline tracks even frozen IRQ changes.
        @(negedge clk);command_async[10]=1;irq_sync=1;
        repeat(6) @(negedge clk);
        request(1,1,1,0);
        @(negedge clk);command_async[0]=0;
        repeat(6) @(negedge clk);
        reader_busy=1;touch_cs_n=0;
        for(i=0;i<8;i=i+1) begin
            conversion_adc=12'ha10+i;conversion_ordinal=i;conversion_valid=1;
            @(negedge clk);conversion_valid=0;
            @(negedge clk);
        end
        // Busy edges are excluded; busy ending cannot manufacture an IRQ edge.
        irq_sync=0;repeat(3) @(negedge clk);
        reader_busy=0;touch_cs_n=1;repeat(3) @(negedge clk);
        // CS-low independently excludes edges, also without a stale baseline.
        touch_cs_n=0;irq_sync=1;repeat(3) @(negedge clk);
        touch_cs_n=1;repeat(3) @(negedge clk);
        irq_sync=0;@(negedge clk);
        irq_sync=1;@(negedge clk);
        header_check(10,0,10);
        for(i=0;i<8;i=i+1) begin
            request(1,0,0,i);
            if(response[115:112]!==4'd3 || response[111:80]!==i ||
               response[47:36]!==(12'ha10+i) || response[26:24]!==i ||
               response[35:27]!==0 || response[23:4]!==0 || response[3:0]!==4'b0111)
                $fatal(1,"Conversion record field/ordinal mismatch %0d",i);
        end
        request(1,0,0,8);
        if(response[115:112]!==4'd4 || response[111:80]!==32'd8 || response[3:0]!==4'b1001)
            $fatal(1,"Idle IRQ falling/busy baseline mismatch");
        request(1,0,0,9);
        if(response[115:112]!==4'd4 || response[111:80]!==32'd9 || response[3:0]!==4'b1011)
            $fatal(1,"Idle IRQ rising/CS baseline mismatch");
        held=response;
        @(negedge clk);conversion_valid=1;irq_sync=0;
        @(negedge clk);conversion_valid=0;
        repeat(4) @(negedge clk);
        if(response!==held) $fatal(1,"Frozen diagnostic events mutated held response");
        header_check(10,0,10);
        // Restore high baseline while frozen before the four-event collision.
        @(negedge clk);irq_sync=1;
        repeat(3) @(negedge clk);
        request(1,1,1,0);
        @(negedge clk);command_async[0]=0;
        repeat(6) @(negedge clk);
        // Four logical events, one physical write: point wins, three losses.
        sample_valid=1;point_valid=1;conversion_valid=1;irq_sync=0;
        lcd_point_valid=1;lcd_ready=1;pipeline_reset_n=1;
        @(negedge clk);sample_valid=0;point_valid=0;conversion_valid=0;lcd_point_valid=0;
        header_check(1,3,4);request(1,0,0,0);
        if(response[115:112]!==4'd1 || response[111:80]!==32'd3 || !response[2])
            $fatal(1,"Four-event collision priority/loss mismatch");
        request(1,1,1,0);
        @(negedge clk);command_async[10]=0;irq_sync=1;
        repeat(6) @(negedge clk);
        command_async[0]=0;repeat(6) @(negedge clk);
        target_event_valid=1;target_id=3;target_x=32;target_y=207;
        @(negedge clk);target_event_valid=0;
        header_check(1,0,1);request(1,0,0,0);
        if(response[115:112]!==4'd5 || response[26:24]!==3'd3 ||
           response[23:15]!==9'd32 || response[14:6]!==9'd207 ||
           response[47:27]!==0 || response[5:1]!==0 || !response[0])
            $fatal(1,"Target metadata layout/default-mode capture mismatch");

        // Bounded detail epoch: final-point edge remains recordable, later
        // chatter/new-trial activity is deliberately outside this epoch.
        request(1,1,1,0);
        @(negedge clk);command_async[10]=1;reader_busy=1;irq_sync=0;
        repeat(6) @(negedge clk);command_async[0]=0;
        repeat(6) @(negedge clk);
        for(i=0;i<8;i=i+1) begin
            conversion_ordinal=i;conversion_adc=(i%2)?2000:1000;conversion_valid=1;
            @(negedge clk);conversion_valid=0;@(negedge clk);
        end
        raw_x=1000;raw_y=2000;sample_valid=1;
        @(negedge clk);sample_valid=0;point_valid=1;capture_end=1;
        point_x=159;point_y=119;lcd_point_valid=0;lcd_ready=1;
        @(negedge clk);point_valid=0;capture_end=0;reader_busy=0;
        // Hold end HIGH and inject all logical event types for 200 clocks.
        capture_end=1;
        for(i=0;i<200;i=i+1) begin
            irq_sync=!irq_sync;sample_valid=1;point_valid=1;
            conversion_valid=1;target_event_valid=1;
            @(negedge clk);
        end
        sample_valid=0;point_valid=0;conversion_valid=0;target_event_valid=0;
        header_check(10,0,10);
        request(1,0,0,7);
        if(response[115:112]!==4'd3 || response[26:24]!==3'd7 || response[47:36]!==12'd2000)
            $fatal(1,"Stopped epoch lost its last ADC conversion");
        request(1,0,0,8);
        if(response[115:112]!==4'd0 || response[47:36]!==12'd1000 || response[35:24]!==12'd2000)
            $fatal(1,"Stopped epoch lost its raw publication");
        request(1,0,0,9);
        if(response[115:112]!==4'd1 || response[111:80]!==32'd9 || response[23:15]!==9'd159)
            $fatal(1,"Trial-end edge discarded final point");
        // Frozen clear rearms; even a held end cannot stop legacy capture.
        request(1,1,1,0);
        @(negedge clk);command_async[10]=0;
        repeat(6) @(negedge clk);command_async[0]=0;
        repeat(6) @(negedge clk);event_pair(11,22,0,1);
        header_check(2,0,2);
        // End while frozen is ignored and cannot poison the next detail arm.
        request(1,1,1,0);
        @(negedge clk);command_async[10]=1;reader_busy=1;
        repeat(6) @(negedge clk);capture_end=0;command_async[0]=0;
        repeat(6) @(negedge clk);event_pair(33,44,0,1);
        header_check(2,0,2);
        // Existing loss survives stopping: never turn a failed epoch into PASS.
        request(1,1,1,0);
        @(negedge clk);command_async[0]=0;repeat(6) @(negedge clk);
        sample_valid=1;point_valid=1;capture_end=1;
        @(negedge clk);sample_valid=0;point_valid=0;capture_end=0;
        repeat(20) @(negedge clk);
        header_check(1,1,2);
        $display("PASS: detail trial-end latch keeps last ADC/raw/point, excludes later chatter/restarts without loss/sequence growth, legacy/frozen end ignored, frozen-clear rearm, prior loss retained");
        $display("PASS: optional diagnostic gating, eight conversion fields/ordinals, idle IRQ edges, busy/CS suppression and baseline, frozen retention, four-event collision loss");
        $display("PASS: passive recorder asynchronous commands, atomic held response, raw/point alignment, reset-qualified acceptance, freeze/clear, invalid reads, 64 slots, simultaneous/full loss, reset");
        passed=1;$finish;
    end
    initial begin #1000000;$fatal(1,"Recorder watchdog");end
endmodule
