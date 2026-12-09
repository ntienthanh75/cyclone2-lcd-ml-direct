`timescale 1ns/1ps
// Board integration regression with the actual two-stage MISO/IRQ synchronizers.
// Timing delays and ADC responses are synthetic; this is not a physical LCD test.
module cyclone2_lcd_ml_hw_tb;
    parameter CHECK_HOLD_DIAGNOSTIC=0;
    parameter CHECK_TARGET_TEST=0;
    parameter CHECK_PANEL_CALIBRATION=0;
    parameter CHECK_HOLD_CENTER=0;
    integer target_renders=0,target_metadata=0,j;
    reg clk50=0,reset_n=0;
    reg joystick_1_n=1,joystick_2_n=1,joystick_3_n=1,joystick_4_n=1,joystick_press_n=1;
    reg pen_irq_n=1,touch_miso=0;
    wire touch_cs_n,touch_sclk,touch_mosi;
    wire touch_irq_n=touch_cs_n ? pen_irq_n : 1'b0;
    wire [15:0] lcd_data;
    wire lcd_cs_n,lcd_rs,lcd_wr_n,lcd_rd_n,lcd_rst_n;
    wire [3:0] led;
    wire buzzer_n;
    // FX2 slave-FIFO PC link (header H2). This tb plays no PC: EP2 OUT is
    // empty (flaga=0, so no PC->FPGA commands arrive) and EP6 IN always has
    // space (flagb=1, so FPGA->PC packets may be written). Link outputs go
    // to dummy wires; fx2_fifodata stays Z unless the link drives it.
    reg fx2_flaga=0,fx2_flagb=1;
    wire fx2_sloe,fx2_slrd,fx2_slwr;
    wire [1:0] fx2_fifoadr;
    wire [15:0] fx2_fifodata;
    reg passed=0;
    reg [11:0] target_x=0,target_y=0;
    reg [15:0] response=0;
    integer rises=0,press_tx=0,total_tx=0,points=0,offers=0,accepts=0;
    integer source_edges=0,proc_edges=0,last_source_edge=0;
    integer submit_pulses=0,clear_pulses=0,csv;
    reg [7:0] command=0;
    time last_spi_edge=0;
    always #10 clk50=~clk50;
    always @(posedge clk50) source_edges=source_edges+1;
    cyclone2_lcd_ml_hw #(.JTAG_PROBE_ENABLE(1)) dut (.*); // recorder present in sim
    defparam dut.HOLD_COMPARISON_MODE=CHECK_HOLD_CENTER?1:0;
    defparam dut.TARGET_TEST_MODE=(CHECK_TARGET_TEST||CHECK_HOLD_CENTER)?1:0;
    defparam dut.PANEL_CALIBRATION=CHECK_PANEL_CALIBRATION?1:0;
    defparam dut.target_test.RELEASE_CYCLES=(CHECK_TARGET_TEST||CHECK_HOLD_CENTER)?5:500000;
    defparam dut.pipeline.RELEASE_CONFIRM_CYCLES=(CHECK_TARGET_TEST||CHECK_HOLD_CENTER)?5:500000;
    defparam dut.DIAGNOSTIC_BATCHES=(CHECK_HOLD_DIAGNOSTIC||CHECK_HOLD_CENTER)?3:1;
    defparam dut.DIAGNOSTIC_INTERVAL_CYCLES=(CHECK_HOLD_DIAGNOSTIC||CHECK_HOLD_CENTER)?2000:1000000;
    defparam dut.touch_jtag_probe_gen.debug_probe.ENABLE_JTAG=0; // vendor JTAG black-box excluded only in simulation
    // Only LCD startup/frame length are accelerated. The real 100ms rearm gate,
    // clock divider, two-stage synchronizers and reader CLOCK_DIV are unchanged.
    defparam dut.TOUCH_DEBUG_MODE=1; // this tb checks diagnostic LED encoding
    defparam dut.lcd_writer.RESET_HOLD_CYCLES=3;
    defparam dut.lcd_writer.INIT_GAP_CYCLES=2;
    defparam dut.lcd_writer.INIT_DONE_DELAY_CYCLES=12000;
    defparam dut.lcd_writer.CLEAR_PIXEL_COUNT=400;
    // Exercise the vendor ROM model with snapshotted weights. No ML accuracy claim.
    defparam dut.pipeline.ml_path.l1_rom.init_file="D:/fpga/cyclone2-lcd-ml-direct/artifacts/weights_l1.mif";
    defparam dut.pipeline.ml_path.l2_rom.init_file="D:/fpga/cyclone2-lcd-ml-direct/artifacts/weights_l2.mif";
    defparam dut.pipeline.ml_path.b1_rom.init_file="D:/fpga/cyclone2-lcd-ml-direct/artifacts/bias_l1.mif";
    defparam dut.pipeline.ml_path.b2_rom.init_file="D:/fpga/cyclone2-lcd-ml-direct/artifacts/bias_l2.mif";

    always @(posedge dut.proc_clk) begin
        if(reset_n) begin
            proc_edges=proc_edges+1;
            if(last_source_edge && source_edges-last_source_edge!=10)
                $fatal(1,"Wrapper processing-clock division is not 10");
            last_source_edge=source_edges;
            if((CHECK_TARGET_TEST||CHECK_HOLD_CENTER) && dut.target_draw_valid && dut.lcd_ready) target_renders=target_renders+1;
            if((CHECK_TARGET_TEST||CHECK_HOLD_CENTER) && dut.target_event_valid) target_metadata=target_metadata+1;
            if(dut.start_stream) submit_pulses=submit_pulses+1;
            if(dut.clear_frame) clear_pulses=clear_pulses+1;
            // Pre-edge values describe the transaction actually seen by the writer.
            if(dut.point_valid) begin
                points=points+1;
                if(dut.lcd_point_valid) offers=offers+1;
                if(dut.lcd_point_valid && dut.lcd_ready) accepts=accepts+1;
                $fdisplay(csv,"%0t,%0d,%0d,%0d,%0d,%0d,%0d,%0d",$time,
                    dut.pipeline.touch_path.raw_x_debug,dut.pipeline.touch_path.raw_y_debug,
                    dut.point_x,dut.point_y,dut.point_valid,dut.lcd_point_valid,dut.lcd_ready);
                $display("Wrapper point: raw=(%0d,%0d) calibrated=(%0d,%0d) offered=%b accepted=%b",
                    dut.pipeline.touch_path.raw_x_debug,dut.pipeline.touch_path.raw_y_debug,
                    dut.point_x,dut.point_y,dut.lcd_point_valid,dut.lcd_point_valid && dut.lcd_ready);
            end
        end
        #1;
        if(buzzer_n !== 1'b1) $fatal(1,"Buzzer must remain muted");
    end
    always @(negedge touch_cs_n) if(reset_n) begin
        response={1'b1,((press_tx%2)==0 ? target_x : target_y),3'b101};
        press_tx=press_tx+1;total_tx=total_tx+1;rises=0;command=0;
        if(touch_sclk !== 0) $fatal(1,"Wrapper SPI not mode-0 idle");
        last_spi_edge=$time;
    end
    always @(posedge touch_sclk) if(reset_n && !touch_cs_n) begin
        if($time-last_spi_edge!=800) $fatal(1,"Wrapper SPI half-period must be 800ns");
        last_spi_edge=$time;
        if(rises<8) command={command[6:0],touch_mosi};
        rises=rises+1;
    end
    always @(negedge touch_sclk) if(reset_n && !touch_cs_n) begin
        if($time-last_spi_edge!=800) $fatal(1,"Wrapper SPI falling-edge timing");
        last_spi_edge=$time;
        // Worst-case delayed slave data is sampled through the real synchronizer.
        if(rises>=8 && rises<24) touch_miso <= #200 response[23-rises];
        else touch_miso <= #200 0;
    end
    always @(posedge touch_cs_n) if(reset_n && total_tx) begin
        if(rises!=24 || command !== ((press_tx%2) ? 8'hD0 : 8'h90))
            $fatal(1,"Wrapper SPI transaction/command mismatch");
    end
    task automatic tap(input integer rx,input integer ry,input integer x,input integer y,
                       input integer expected_accepts,input integer expected_points);
        begin
            @(negedge dut.proc_clk);target_x=rx;target_y=ry;press_tx=0;pen_irq_n=0;
            wait(points==expected_points);#2;
            if(press_tx!=8 || dut.pipeline.touch_path.raw_x_debug !== rx ||
               dut.pipeline.touch_path.raw_y_debug !== ry || dut.debug_point_x !== x || dut.debug_point_y !== y)
                $fatal(1,"Wrapper full-resolution touch/LED latch mismatch");
            if(offers!=expected_points || accepts!=expected_accepts)
                $fatal(1,"Wrapper offer/actual-acceptance mismatch");
            if(led !== ~{dut.debug_point_y[7:6],dut.debug_point_x[8:7]})
                $fatal(1,"Diagnostic LEDs do not encode latched calibrated coordinates");
        end
    endtask
    task automatic release_and_rearm;
        begin
            @(negedge dut.proc_clk);pen_irq_n=1;
            repeat(500010) @(negedge dut.proc_clk);
            if(dut.lcd_touch_armed !== 1) $fatal(1,"100ms release did not rearm LCD gate");
        end
    endtask
    task automatic button(input integer channel);
        begin
            @(negedge dut.proc_clk);
            case(channel) 1:joystick_1_n=0;2:joystick_2_n=0;3:joystick_3_n=0;4:joystick_4_n=0;endcase
            repeat(6) @(negedge dut.proc_clk);
            {joystick_4_n,joystick_3_n,joystick_2_n,joystick_1_n}=4'b1111;
            repeat(6) @(negedge dut.proc_clk);
        end
    endtask
    initial begin
        csv=$fopen("wrapper-points.csv","w");
        if(!csv) $fatal(1,"Cannot open wrapper point evidence");
        $fdisplay(csv,"time_ps,raw_x,raw_y,calibrated_x,calibrated_y,point_valid,lcd_point_valid,writer_ready");
        repeat(5) @(negedge clk50);
        if(led !== 4'b1111 || buzzer_n !== 1) $fatal(1,"Wrapper reset LEDs/buzzer");
        reset_n=1;
        if(CHECK_HOLD_CENTER) begin
            // Replace only vendor transport source with an asynchronous detail-mode command.
            // Real recorder CDC, event priority and auto-stop are exercised.
            force dut.touch_jtag_probe_gen.debug_probe.command_async=16'h0400;
            wait(dut.target_active);#2;
            if(dut.target_id!=4 || dut.target_x!=160 || dut.target_y!=120) $fatal(1,"Held target must be fixedcenter");
            @(negedge dut.proc_clk);target_x=2050;target_y=2050;press_tx=0;pen_irq_n=0;
            wait(points==1);#2;
            if(!dut.target_active || dut.target_done) $fatal(1,"First batch prematurely ended hold");
            @(negedge dut.proc_clk);target_x=2100;target_y=2000;
            wait(points==2);#2;
            if(!dut.target_active || dut.target_done || press_tx!=16) $fatal(1,"Second batch hold state/count");
            @(negedge dut.proc_clk);target_x=2000;target_y=2100;
            wait(points==3);#2;
            repeat(6000) @(negedge dut.proc_clk);
            if(points!=3 || total_tx!=24 || target_renders!=1 || target_metadata!=3 || dut.target_done || offers || accepts)
                $fatal(1,"Hold must collect exactly3batches without redraw/fourthbatch/earlyDONE");
            if(dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.stored_count!=34 || dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.lost_count!=0 ||
               !dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.epoch_stopped || dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.next_sequence!=34)
                $fatal(1,"Hold detail prefix must stop after thirdpoint withoutloss");
            for(j=0;j<3;j=j+1)
                if(dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[1+11*j][115:112]!=5 || dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[1+11*j][26:24]!=4)
                    $fatal(1,"Hold metadata must bind every batch to fixedcenter");
            pen_irq_n=1;wait(dut.target_done);wait(dut.lcd_ready);repeat(30) @(negedge dut.proc_clk);
            if(!dut.lcd_writer.completion_frame) $fatal(1,"Hold completion must be green afterrelease");
            joystick_press_n=0;repeat(8) @(negedge dut.proc_clk);joystick_press_n=1;
            wait(dut.target_active);#2;
            if(dut.target_id!=4 || target_renders!=2 || dut.target_done || dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.stored_count!=34)
                $fatal(1,"Hold restart must reset samecenter withoutclearing data");
            $fclose(csv);$display("PASS: fixedcenter oneunliftedhold, exactly3freshbatches, norecenter/noextraLCDaccept, release/green/restart,34retaineddetailrecords");
            passed=1;$finish;
        end
        if(CHECK_TARGET_TEST) begin
            // Measured coordinates are deliberately the SAME at all5targets.
            // Only the fixed controller chooses where the LCD draws.
            for(j=0;j<5;j=j+1) begin
                wait(dut.target_active && dut.target_id==j);
                #2;
                case(j)
                    0: if(dut.target_x!=32 || dut.target_y!=32) $fatal(1,"Target0");
                    1: if(dut.target_x!=287 || dut.target_y!=32) $fatal(1,"Target1");
                    2: if(dut.target_x!=287 || dut.target_y!=207) $fatal(1,"Target2");
                    3: if(dut.target_x!=32 || dut.target_y!=207) $fatal(1,"Target3");
                    4: if(dut.target_x!=160 || dut.target_y!=120) $fatal(1,"Target4");
                endcase
                @(negedge dut.proc_clk);target_x=2050;target_y=2050;press_tx=0;pen_irq_n=0;
                wait(points==j+1);#2;
                if(press_tx!=8 || dut.point_x!=(CHECK_PANEL_CALIBRATION?157:159) ||
                   dut.point_y!=(CHECK_PANEL_CALIBRATION?118:119) || dut.target_active)
                    $fatal(1,"Target raw/point/one-shot capture mismatch");
                repeat(2000) @(negedge dut.proc_clk);
                if(dut.target_id!=j || points!=j+1 || dut.target_done || target_renders!=j+1)
                    $fatal(1,"Target advanced while pen held or measured XY redrew display");
                pen_irq_n=1;
            end
            wait(dut.target_done);repeat(20) @(negedge dut.proc_clk);
            if(points!=5 || total_tx!=40 || offers!=0 || accepts!=0 || target_renders!=5 || target_metadata!=5)
                $fatal(1,"Five-target counts, metadata or touch-is-not-render policy failed");
            if(dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.stored_count!=15 || dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.lost_count!=0)
                $fatal(1,"Target recorder capacity/association failed");
            for(j=0;j<5;j=j+1) begin
                if(dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[3*j][115:112]!=5 ||
                   dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[3*j][26:24]!=j ||
                   dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[3*j+1][115:112]!=0 ||
                   dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[3*j+2][115:112]!=1 ||
                   dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[3*j+2][2])
                    $fatal(1,"Target metadata/raw/point ordering or false writer acceptance");
            end
            if(led!==4'b0000) $fatal(1,"All four LEDs must signal target test completed");
            wait(dut.lcd_ready);repeat(20) @(negedge dut.proc_clk);
            if(!dut.lcd_writer.completion_shown || !dut.lcd_writer.completion_frame)
                $fatal(1,"Completion screen was not drawn");
            joystick_press_n=0;repeat(8) @(negedge dut.proc_clk);
            joystick_press_n=1;
            wait(dut.target_active && dut.target_id==0);repeat(20) @(negedge dut.proc_clk);
            if(dut.target_done || dut.lcd_writer.completion_frame || target_renders!=6 ||
               dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.stored_count!=15 || dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.lost_count!=0)
                $fatal(1,"Center-button restart failed or discarded prior records");
            $fclose(csv);
            $display("PASS: five fixed targets independent of measuredXY, draw completion/arm, held press noadvance, release advance, metadata/raw/point, completionLEDs");
            passed=1;$finish;
        end
        if(CHECK_HOLD_DIAGNOSTIC) begin
            // Accelerate only diagnostic spacing here; verify real synchronizers,
            // acquisition and first-point LCD gate with distinct batch data.
            wait(dut.lcd_ready);repeat(20) @(negedge dut.proc_clk);
            tap(2050,2050,159,119,1,1);
            @(negedge dut.proc_clk);target_x=3900;target_y=200;
            wait(points==2);#2;
            if(dut.point_x!==9'd319 || dut.point_y!==0 || press_tx!=16)
                $fatal(1,"Second held diagnostic batch data/count mismatch");
            @(negedge dut.proc_clk);target_x=200;target_y=3900;
            wait(points==3);#2;
            if(dut.point_x!==0 || dut.point_y!==9'd239 || press_tx!=24)
                $fatal(1,"Third held diagnostic batch data/count mismatch");
            repeat(6000) @(negedge dut.proc_clk);
            if(points!=3 || total_tx!=24 || offers!=1 || accepts!=1)
                $fatal(1,"Held diagnostic repeated beyond limit or redrew LCD");
            if(dut.debug_point_x!==9'd159 || dut.debug_point_y!==9'd119)
                $fatal(1,"Later held batch replaced first displayed point");
            if(dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.stored_count!=6 || dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.lost_count!=0 ||
               !dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[1][2] ||
               dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[3][4] || dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[3][2] ||
               dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[5][4] || dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[5][2])
                $fatal(1,"Held diagnostic recorder disagrees with first-point LCD policy");
            release_and_rearm;
            $fclose(csv);
            $display("PASS: held wrapper three distinct batches, actual synchronizers, LCD offers 1/0/0, one acceptance, no fourth batch, real100msrelease");
            passed=1;$finish;
        end
        // A touch during startup updates diagnostic LEDs but is not drawn/queued.
        tap(2050,3150,159,190,0,1);
        wait(dut.lcd_ready);repeat(20) @(negedge dut.proc_clk);
        if(accepts!=0 || points!=1 || total_tx!=8 || !dut.lcd_ready)
            $fatal(1,"Busy/startup touch was queued or held press retriggered");
        release_and_rearm;
        tap(3900,200,319,0,1,2);
        wait(dut.lcd_ready);
        release_and_rearm;
        tap(200,3900,0,239,2,3);
        wait(dut.lcd_ready);repeat(300) @(negedge dut.proc_clk);
        if(points!=3 || total_tx!=24) $fatal(1,"Held wrapper press retriggered");
        // Independent wrapper oracle: recorder must match actual pre-edge
        // writer acceptances, including the startup rejection.
        if(dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.stored_count!=6 || dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.lost_count!=0)
            $fatal(1,"Wrapper recorder missed sample/point events");
        if(dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[1][115:112]!==4'd1 ||
           dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[1][47:36]!==12'd2050 ||
           dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[1][35:24]!==12'd3150 ||
           dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[1][23:15]!==9'd159 ||
           dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[1][14:6]!==9'd190 ||
           dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[1][5:2]!==4'b1100 ||
           dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[3][5:2]!==4'b1111 ||
           dut.touch_jtag_probe_gen.debug_probe.recorder_on.recorder.records[5][5:2]!==4'b1111)
            $fatal(1,"Recorder data disagree with wrapper actual acceptance oracle");
        pen_irq_n=1;
        // Coordinate-debug mode intentionally overrides normal center-button LEDs.
        joystick_press_n=0;repeat(6) @(negedge dut.proc_clk);
        if(led !== ~{dut.debug_point_y[7:6],dut.debug_point_x[8:7]})
            $fatal(1,"Unexpected normal-mode LED behavior during coordinate debug");
        joystick_press_n=1;
        button(1);
        if(submit_pulses!=1 || dut.submit_ack_count==0) $fatal(1,"Submit edge/ack mismatch");
        button(2);button(3);
        if(clear_pulses!=2) $fatal(1,"Clear edge pulse mismatch");
        button(4);
        if(dut.shutdown_latched !== 1 || dut.pipeline_reset_n !== 0)
            $fatal(1,"Channel-4 pipeline shutdown mismatch");
        if(proc_edges<1000000) $fatal(1,"Rearm timing was not exercised");
        $fclose(csv);
        $display("PASS: wrapper real synchronizers, delayed ADC, three full-resolution taps, startup drop, 100ms rearm, diagnostic LEDs, controls, muted buzzer");
        passed=1;$finish;
    end
    initial begin #250000000;$fatal(1,"Wrapper watchdog");end
endmodule
