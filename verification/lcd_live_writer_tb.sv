`timescale 1ns/1ps
// ILI9325 i80 pin model; no DUT state, cursor or SETUP access.
// Datasheet V0.35 sections 8.2.3, 14.4.1. Only configured AM=0,
// ID=11 auto-increment is supported; unsupported modes FAIL, never assumed.
module lcd_live_writer_tb;
    parameter FULL_FRAME=0;
    parameter TARGET_CROSS_TEST=0;
    localparam PIXELS=(FULL_FRAME || TARGET_CROSS_TEST) ? 76800 : 400;
    reg clk=0,reset_n=0,point_valid=0,clear_screen=0,test_complete=0;
    reg expect_complete=0;
    reg [8:0] point_x=0,point_y=0;
    wire [15:0] lcd_data;
    wire lcd_cs_n,lcd_rs,lcd_wr_n,lcd_rd_n,lcd_rst_n,ready;
    reg passed=0;
    integer qx,qy,qi;
    reg mapping_seen[0:76799];
    reg expected_cross[0:76799];
    integer cross_count=0,delta,cx,cy;
    integer errors=0,writes=0,gram_writes=0,frame_start=0,frame_pixels=0;
    integer cursor_x=0,cursor_y=0,index_reg=0,entry_mode=0;
    integer xmin=0,xmax=239,ymin=0,ymax=319;
    integer i,expected_index=-1,observed_black=0,expected_black=0;
    integer expected_addr,actual_addr,latency_cycles,frame_begin_cycle,cycle=0;
    integer accepted_x=0,accepted_y=0;
    integer first_black_addr=-1;
    reg drawing=0,track_frame=0;
    reg [15:0] gram[0:76799];
    reg [15:0] stable_data,previous_data;
    reg stable_rs,stable_cs;
    time data_at=0,rs_at=0,cs_at=0,wr_low_at=0,wr_high_at=0;
    always #100 clk=~clk;
    always @(posedge clk) cycle=cycle+1;
    lcd_live_writer #(.RESET_HOLD_CYCLES(3),.INIT_GAP_CYCLES(2),
        .INIT_DONE_DELAY_CYCLES(2),.WRITE_HOLD_CYCLES(2),
        .CLEAR_PIXEL_COUNT(PIXELS),.STATIC_TEST_POINT(1'b1),.TARGET_CROSS(TARGET_CROSS_TEST)) dut (.*);
    task automatic fail(input string message);
        begin
            errors=errors+1;
            if(errors<=12) $display("FAIL: LCD t=%0t %s",$time,message);
        end
    endtask
    always @(lcd_data) data_at=$time;
    always @(lcd_rs) rs_at=$time;
    always @(lcd_cs_n) cs_at=$time;
    always @(negedge lcd_wr_n) if(reset_n && lcd_rst_n) begin
        wr_low_at=$time;
        if($time-wr_high_at<50) fail("WR high pulse <50ns");
        #1;
        stable_data=lcd_data; stable_rs=lcd_rs; stable_cs=lcd_cs_n;
        if(lcd_cs_n !== 0 || lcd_rd_n !== 1) fail("WR active without CS or with RD active");
        if($time-rs_at<10) fail("RS has no setup before WR falling");
    end
    always @(posedge lcd_wr_n) begin
        wr_high_at=$time;
        if(reset_n && lcd_rst_n && wr_low_at) begin
            if($time-wr_low_at<50 || $time-wr_low_at>500) fail("WR low pulse outside 50..500ns");
            #1;
            if(lcd_cs_n !== stable_cs || lcd_rs !== stable_rs || lcd_data !== stable_data)
                fail("DATA/RS/CS changes at WR rising latch edge");
            if($time-data_at<10 || $time-rs_at<5) fail("DATA/RS setup violated at WR rising");
            if(lcd_cs_n === 0) begin
                writes=writes+1;
                if((^lcd_data)===1'bx || (^lcd_rs)===1'bx) fail("X/Z on latched bus");
                else if(!lcd_rs) index_reg=lcd_data;
                else begin
                    case(index_reg)
                        'h03: entry_mode=lcd_data;
                        'h20: cursor_x=lcd_data;
                        'h21: cursor_y=lcd_data;
                        'h50: xmin=lcd_data;
                        'h51: xmax=lcd_data;
                        'h52: ymin=lcd_data;
                        'h53: ymax=lcd_data;
                        'h22: begin
                            // Before clear, SETUP contains one GRAM data write.
                            gram_writes=gram_writes+1;
                            if(cursor_x<0 || cursor_x>239 || cursor_y<0 || cursor_y>319)
                                fail("GRAM cursor outside physical bounds");
                            else gram[cursor_y*240+cursor_x]=lcd_data;
                            if(track_frame) begin
                                if(entry_mode[5:3] !== 3'b110) fail("Unexpected AM/ID traversal");
                                actual_addr=cursor_y*240+cursor_x;
                                expected_addr=((319+frame_pixels/240)%320)*240+frame_pixels%240;
                                if(actual_addr != expected_addr) fail("Cursor did not restart/traverse per register settings");
                                if(expect_complete) begin
                                    if(lcd_data!==16'h07e0) fail("Completion frame is not uniform green");
                                end else if(drawing && ((TARGET_CROSS_TEST && expected_cross[actual_addr]) ||
                                    (!TARGET_CROSS_TEST && expected_index>=0 && frame_pixels>=expected_index && frame_pixels<expected_index+20))) begin
                                    if(lcd_data !== 16'h0000) fail("Expected injected black pixel missing");
                                    if(observed_black==0) first_black_addr=actual_addr;
                                    observed_black=observed_black+1;
                                end else if(lcd_data !== 16'hffff) fail("Unexpected non-white stream pixel");
                                frame_pixels=frame_pixels+1;
                            end
                            if(cursor_x==xmax) begin
                                cursor_x=xmin;
                                cursor_y=(cursor_y==ymax)?ymin:cursor_y+1;
                            end else cursor_x=cursor_x+1;
                        end
                        default: begin end
                    endcase
                end
            end
            #19;
            if(lcd_cs_n !== stable_cs || lcd_rs !== stable_rs || lcd_data !== stable_data)
                fail("DATA/RS/CS hold <20ns after WR rising");
        end
    end
    // Begin checking the clear stream after the last cursor-Y data write.
    // This recognizes bus transactions, not internal state names.
    always @(negedge clk) if(reset_n && !ready && index_reg=='h21 && cursor_y==319 && !track_frame) begin
        track_frame=1; frame_pixels=0; observed_black=0; first_black_addr=-1;
    end
    task automatic check_frame;
        begin
            if(frame_pixels != PIXELS) fail($sformatf("frame length %0d expected %0d",frame_pixels,PIXELS));
            if(expect_complete) expected_black=0;
            else if(TARGET_CROSS_TEST) expected_black=drawing?cross_count:0;
            else expected_black=(expected_index<0 || expected_index>=PIXELS)?0:(((PIXELS-expected_index)<20)?PIXELS-expected_index:20);
            if(observed_black != expected_black) fail("Black range count mismatch");
            // Independent reference: logical (x,y) -> GRAM (y,319-x).
            // Check actual controller address, not the DUT's stream formula.
            if(!TARGET_CROSS_TEST && drawing && expected_black>0 && first_black_addr !=
               (319-((accepted_x>319)?319:accepted_x))*240+((accepted_y>239)?239:accepted_y))
                fail("First black pixel is not at reference GRAM coordinate");
            if(TARGET_CROSS_TEST && drawing && !expect_complete) begin
                for(i=0;i<76800;i=i+1)
                    if(expected_cross[i] && gram[i]!==16'h0000)
                        fail($sformatf("Cross missing at independent GRAM address %0d",i));
            end
            latency_cycles=cycle-frame_begin_cycle;
            $display("LCD frame: point=(%0d,%0d) pixels=%0d black=%0d cycles=%0d time_ns=%0d",accepted_x,accepted_y,frame_pixels,observed_black,latency_cycles,latency_cycles*200);
        end
    endtask
    task automatic draw(input integer x,input integer y,input integer mark);
        begin
            wait(ready); @(negedge clk);
            track_frame=0; drawing=1; expected_index=mark;
            point_x=x;point_y=y;accepted_x=x;accepted_y=y;point_valid=1;frame_begin_cycle=cycle;
            if(TARGET_CROSS_TEST) begin
                for(i=0;i<76800;i=i+1) expected_cross[i]=0;
                cx=(x>319)?319:x;cy=(y>239)?239:y;
                // Build logical arms, then independently map each required
                // pixel to the controller's physical GRAM coordinate.
                for(delta=-7;delta<=7;delta=delta+1) begin
                    if(cx+delta>=0 && cx+delta<320) expected_cross[(319-cx-delta)*240+cy]=1;
                    if(cy+delta>=0 && cy+delta<240) expected_cross[(319-cx)*240+cy+delta]=1;
                end
                cross_count=0;
                for(i=0;i<76800;i=i+1) if(expected_cross[i]) cross_count=cross_count+1;
                if(x>=7 && x<=312 && y>=7 && y<=232 && cross_count!=29)
                    $fatal(1,"Reference cross must have exactly29 unique pixels");
            end
            @(negedge clk);point_valid=0;
            if(ready) fail("Point was not accepted in idle");
            // Characterize the existing policy: pulses while busy are dropped.
            repeat(20) @(negedge clk);
            point_x=17;point_y=19;point_valid=1;
            @(negedge clk);point_valid=0;
            wait(ready); @(negedge clk); check_frame;
            repeat(30) @(negedge clk);
            if(!ready) fail("Busy-time point was unexpectedly queued");
        end
    endtask
    initial begin
        for(i=0;i<76800;i=i+1) mapping_seen[i]=0;
        // Exercise the synthesized-width RTL function, not a Python surrogate.
        for(qx=0;qx<320;qx=qx+1) for(qy=0;qy<240;qy=qy+1) begin
            qi=dut.logical_to_stream(qx,qy);
            if(qi<0 || qi>=76800) $fatal(1,"Mapping index out of range");
            if(qi%240 != qy || (319+qi/240)%320 != 319-qx)
                $fatal(1,"Mapping differs from reference (y,319-x)");
            if(mapping_seen[qi]) $fatal(1,"Two coordinates map to one pixel");
            mapping_seen[qi]=1;
        end
        $display("PASS: all 76800 RTL coordinate mappings unique and reference-correct");
        for(i=0;i<76800;i=i+1) gram[i]=16'hxxxx;
        repeat(3) @(negedge clk);reset_n=1;frame_begin_cycle=cycle;
        wait(ready); @(negedge clk);check_frame;
        if(TARGET_CROSS_TEST) begin
            draw(32,32,0);draw(287,32,0);draw(287,207,0);
            draw(32,207,0);draw(160,120,0);
            draw(0,0,0);draw(319,239,0); // Natural edge clipping, no row wrap.
            @(negedge clk);track_frame=0;expect_complete=1;drawing=0;test_complete=1;
            wait(!ready);wait(ready);@(negedge clk);check_frame;
            for(i=0;i<76800;i=i+1) if(gram[i]!==16'h07e0) fail("Green completion left stale GRAM pixel");
            repeat(30) @(negedge clk);
            if(!ready) fail("Held completion re-rendered repeatedly");
            test_complete=0;expect_complete=0;
            draw(32,32,0); // Restart restores white background and the first target.
        end else if(FULL_FRAME) begin
            draw(0,0,0); draw(0,239,239); draw(1,0,76560);
            draw(1,79,76639); draw(1,80,76640); draw(160,120,38520);
            draw(319,0,240); draw(319,239,479); draw(319,239,479);
            draw(511,511,479); // Clip both out-of-range coordinates.
        end else begin
            draw(0,239,239);draw(0,239,239);draw(1,0,76560);
        end
        if(errors) $fatal(1,"LCD scoreboard: %0d errors",errors);
        if(TARGET_CROSS_TEST)
            $display("PASS: LCD target crosses at five fixed centers, all29 independent GRAM addresses/white background, clipped corners, bus timing, busy-drop, all76800 mappings");
        else $display("PASS: LCD pin timing, register/GRAM scoreboard, repeated restart, fixed stream indices, busy-drop policy");
        passed=1;$finish;
    end
    initial begin #1500000000; $fatal(1,"LCD watchdog"); end
endmodule
