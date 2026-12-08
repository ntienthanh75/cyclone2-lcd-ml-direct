`timescale 1ns/1ps
module touch_target_test_tb;
    parameter HOLD_CENTER_TEST=0;
    reg clk=0,reset_n=0,lcd_ready=0,point_valid=0,sample_valid=0,irq_n=1,restart=0,reader_busy=0;
    wire [2:0] target_id;
    wire [8:0] target_x,target_y;
    wire draw_valid,target_active,done;
    reg passed=0,prev_draw=0;
    integer draws=0,accepts=0,i,expected_x,expected_y;
    touch_target_test #(.RELEASE_CYCLES(5),.SINGLE_CENTER(HOLD_CENTER_TEST),
        .REQUIRED_SAMPLES(HOLD_CENTER_TEST?3:1)) dut(.*);
    always #100 clk=~clk;
    always @(posedge clk) begin
        #1;
        if(reset_n) begin
            if(draw_valid && prev_draw) $fatal(1,"Draw pulse wider than one cycle");
            if(draw_valid) draws=draws+1;
            if(target_active && done) $fatal(1,"Done target still active");
        end
        prev_draw=draw_valid;
    end
    task automatic pulse_point;
        begin
            @(negedge clk);point_valid=1;
            @(negedge clk);point_valid=0;
        end
    endtask
    task automatic pulse_sample;
        begin
            @(negedge clk);sample_valid=1;
            @(negedge clk);sample_valid=0;
        end
    endtask
    task automatic assert_wait(input integer n);
        begin
            repeat(n) @(negedge clk);
            if(target_active || done) $fatal(1,"Target became active/done before render ack");
        end
    endtask
    task automatic arm_center;
        begin
            point_valid=0;sample_valid=0;reader_busy=0;irq_n=1;lcd_ready=1;
            wait(draw_valid===1);@(negedge clk);
            if(target_id!=4 || target_x!=160 || target_y!=120) $fatal(1,"Hold target is not fixed center");
            lcd_ready=0;repeat(2) @(negedge clk);lcd_ready=1;
            repeat(4) @(negedge clk);
            if(target_active || done) $fatal(1,"Hold armed before full release qualification");
            @(negedge clk);
            if(!target_active || done) $fatal(1,"Hold center did not arm");
        end
    endtask
    task automatic restart_center;
        begin
            lcd_ready=0;restart=1;
            repeat(3) @(negedge clk);
            if(done || target_id!=4 || target_active || draw_valid) $fatal(1,"Hold restart did not reset center trial");
            restart=0;arm_center;
            pulse_point;
            if(!target_active || dut.samples_seen!=0) $fatal(1,"Hold restart retained a stale sample token/count");
        end
    endtask
    task automatic finish_release;
        begin
            irq_n=1;repeat(5) @(negedge clk);
            if(!done || target_active || target_id!=4) $fatal(1,"Hold trial failed to complete after release");
        end
    endtask
    initial begin
        repeat(3) @(negedge clk);reset_n=1;
        if(HOLD_CENTER_TEST) begin
            arm_center;irq_n=0;pulse_point;
            if(!target_active || dut.samples_seen!=0) $fatal(1,"Spurious hold point accepted");
            pulse_sample;pulse_point;
            if(!target_active || dut.samples_seen!=1 || done) $fatal(1,"First hold pair prematurely ended trial");
            // A high IRQ inside conversion is not a trusted release indication.
            reader_busy=1;irq_n=1;repeat(8) @(negedge clk);
            if(!target_active || done || dut.samples_seen!=1) $fatal(1,"ADC IRQ level cancelled hold");
            irq_n=0;reader_busy=0;pulse_sample;pulse_point;
            if(!target_active || dut.samples_seen!=2 || done) $fatal(1,"Second hold pair prematurely ended trial");
            pulse_point;
            if(!target_active || dut.samples_seen!=2) $fatal(1,"Spurious point counted toward hold quota");
            pulse_sample;pulse_point;
            if(target_active || done || dut.samples_seen!=3 || target_id!=4) $fatal(1,"Third pair failed to await physical release");
            repeat(8) @(negedge clk);
            if(done || target_active) $fatal(1,"Hold completed while still pressed");
            finish_release;
            // Early release after one pair cancels repeats permanently.
            restart_center;irq_n=0;pulse_sample;pulse_point;
            irq_n=1;@(negedge clk);irq_n=0;repeat(8) @(negedge clk);
            if(target_active || done || dut.samples_seen!=1) $fatal(1,"Early release after first pair did not end hold waiting");
            finish_release;
            // Release between raw and calibrated publication must retain pair2.
            restart_center;irq_n=0;pulse_sample;pulse_point;
            pulse_sample;irq_n=1;pulse_point;
            if(target_active || done || dut.samples_seen!=2) $fatal(1,"Early release dropped pending second pair or hung trial");
            irq_n=0;repeat(3) @(negedge clk);finish_release;
            // A raw token presented in DONE cannot leak into a restarted trial.
            sample_valid=1;repeat(3) @(negedge clk);sample_valid=0;
            restart_center;
            if(dut.samples_seen!=0 || !target_active) $fatal(1,"Hold restart count/token reset failed");
            $display("PASS: fixed center three-pair hold, qualified raw/point counting, busy IRQ ignored, early-release first/second cancellation with pending pair preserved, release-only DONE and restart count/token reset");
            passed=1;$finish;
        end
        restart=1; pulse_sample; pulse_point; assert_wait(5); restart=0;
        if(draws!=0 || target_id!=0) $fatal(1,"Drew before LCD ready");
        for(i=0;i<5;i=i+1) begin
            lcd_ready=1;
            wait(draw_valid===1); @(negedge clk);
            case(i)
                0: begin expected_x=32;expected_y=32;end
                1: begin expected_x=287;expected_y=32;end
                2: begin expected_x=287;expected_y=207;end
                3: begin expected_x=32;expected_y=207;end
                4: begin expected_x=160;expected_y=120;end
            endcase
            if(target_id!=i || target_x!=expected_x || target_y!=expected_y)
                $fatal(1,"Fixed target coordinates/order wrong");
            // Keeping ready HIGH cannot acknowledge drawing. Early points drop.
            pulse_sample; pulse_point; assert_wait(6);
            if(draws!=i+1) $fatal(1,"Repeated draw request without LCD acceptance");
            lcd_ready=0; irq_n=0; pulse_point; assert_wait(4);
            lcd_ready=1;
            pulse_sample; pulse_point; assert_wait(6);
            if(target_id!=i) $fatal(1,"Pen held during rendering skipped target");
            // One and N-1 HIGH bounces must not arm a held pen.
            irq_n=1; @(negedge clk); irq_n=0; assert_wait(3);
            irq_n=1; repeat(4) @(negedge clk); irq_n=0; assert_wait(3);
            // LCD ready dropping also discards a partial pen-up count.
            irq_n=1; repeat(3) @(negedge clk);
            lcd_ready=0; repeat(2) @(negedge clk); lcd_ready=1;
            assert_wait(4);
            wait(target_active===1); @(negedge clk);
            if(target_id!=i) $fatal(1,"Early point skipped target");
            restart=1;repeat(4) @(negedge clk);restart=0;
            if(!target_active || target_id!=i || draws!=i+1 || done)
                $fatal(1,"Restart during active target was accepted");
            // Neither IRQ level permits a point without a qualified raw token.
            pulse_point;
            if(!target_active || target_id!=i) $fatal(1,"Spurious released-point pulse accepted");
            irq_n=0; pulse_point;
            if(!target_active || target_id!=i) $fatal(1,"Spurious pressed-point pulse accepted");
            pulse_sample;
            if((i%2)==0) irq_n=1; // Valid short tap ends before calibration emits.
            pulse_point;
            if(target_active || target_id!=i || done) $fatal(1,"Point did not deactivate current target");
            accepts=accepts+1;
            irq_n=0; // Keep release test below independent of short-tap case.
            // Held points cannot skip targets; partial releases must restart.
            point_valid=1;restart=1;
            repeat(8) @(negedge clk);
            restart=0;
            irq_n=1; repeat(4) @(negedge clk); irq_n=0;
            repeat(3) @(negedge clk);
            if(target_id!=i || draws!=i+1 || done || target_active)
                $fatal(1,"Held point or short release advanced target");
            point_valid=0;
            irq_n=1; repeat(4) @(negedge clk);
            if(target_id!=i || done) $fatal(1,"Release completed before N high clocks");
            lcd_ready=0; // Delay next draw independently of release completion.
            @(negedge clk);
            if(i<4) begin
                if(target_id!=i+1 || draw_valid || target_active || done)
                    $fatal(1,"Qualified release failed to select next pending target");
            end else if(!done || target_id!=4 || target_active || draw_valid)
                $fatal(1,"Final release did not finish test");
        end
        lcd_ready=1;point_valid=1;irq_n=0;
        repeat(30) @(negedge clk);
        if(!done || draws!=5 || accepts!=5 || target_id!=4 || draw_valid || target_active)
            $fatal(1,"Test repeated or accepted after done");
        // Completed-test restart must not reset the transport or loop redraws.
        point_valid=0;sample_valid=1;lcd_ready=0;restart=1;
        repeat(4) @(negedge clk);sample_valid=0;
        if(done || target_id!=0 || target_active || draw_valid || draws!=5)
            $fatal(1,"DONE restart failed to wait for LCD readiness");
        lcd_ready=1;wait(draw_valid===1);@(negedge clk);
        assert_wait(6); // ready HIGH alone must not acknowledge the new frame.
        if(draws!=6) $fatal(1,"Restart did not request exactly one first target");
        lcd_ready=0;repeat(2) @(negedge clk);lcd_ready=1;irq_n=0;
        pulse_point;assert_wait(6);
        irq_n=1;repeat(4) @(negedge clk);
        if(target_active) $fatal(1,"Restart armed before complete pen-up interval");
        @(negedge clk);
        if(!target_active || target_id!=0 || done) $fatal(1,"Restart did not arm first target after N highs");
        irq_n=0;pulse_point;repeat(20) @(negedge clk);
        if(!target_active || target_id!=0 || done || draws!=6 || draw_valid)
            $fatal(1,"Held restart looped or stale token accepted a point");
        restart=0;
        reset_n=0; #1;
        if(done || target_active || draw_valid || target_id!=0) $fatal(1,"Controller reset failed");
        point_valid=0;irq_n=1;lcd_ready=0;
        repeat(3) @(negedge clk);reset_n=1;
        assert_wait(5);
        // Reset while a raw token is pending; it must not authorize a point
        // in a new acquisition/render epoch.
        lcd_ready=1;wait(draw_valid===1);@(negedge clk);
        lcd_ready=0;repeat(2) @(negedge clk);lcd_ready=1;
        wait(target_active===1);@(negedge clk);irq_n=0;pulse_sample;
        reset_n=0;irq_n=1;lcd_ready=0;
        repeat(3) @(negedge clk);reset_n=1;assert_wait(3);
        lcd_ready=1;wait(draw_valid===1);@(negedge clk);
        lcd_ready=0;repeat(2) @(negedge clk);lcd_ready=1;
        wait(target_active===1);@(negedge clk);irq_n=0;pulse_point;
        if(!target_active || target_id!=0) $fatal(1,"Pending raw token survived reset");
        $display("PASS: fixed five-target order/coordinates, LOW/HIGH render ack, N5 pen-up arming with bounce/ready interruption, raw-token-only point acceptance, short-tap latency, held/early rejection, release/reset/done, DONE-only restart/held restart/no stale token");
        passed=1;$finish;
    end
    initial begin #1000000; $fatal(1,"Target controller watchdog");end
endmodule
