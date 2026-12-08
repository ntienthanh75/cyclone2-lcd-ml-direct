`timescale 1ns/1ps
module xpt2046_calibrator_tb;
    parameter PANEL_CALIBRATION=0;
    real ideal,err;
    reg clk=0, reset_n=0, sample_valid=0;
    reg [11:0] raw_x=0,raw_y=0;
    wire point_valid;
    wire [8:0] point_x,point_y;
    reg passed=0;
    integer i, ex, ey, last_x=0, last_y=0;
    always #100 clk=~clk;
    xpt2046_calibrator #(.PANEL_CALIBRATION(PANEL_CALIBRATION)) dut (.*);
    task automatic check(input integer x,input integer y,input integer xp,input integer yp);
        begin
            @(negedge clk); raw_x=x; raw_y=y; sample_valid=1;
            @(posedge clk); #1;
            if (point_valid !== 1 || point_x !== xp || point_y !== yp)
                $fatal(1,"Calibration raw=(%0d,%0d) got=(%0d,%0d) expected=(%0d,%0d)",x,y,point_x,point_y,xp,yp);
        end
    endtask
    initial begin
        repeat(3) @(negedge clk); reset_n=1;
        if(PANEL_CALIBRATION) begin
            // Independent floating-point OLS oracle, fitted from corners only.
            check(762,3460,33,31);check(808,583,285,34);
            check(3454,548,289,213);check(3267,3474,31,200);
            check(2055,2017,159,118); // Held-out center, NEVER fit input.
            check(0,0,319,0);check(4095,4095,0,239);
            last_y=0;
            for(i=0;i<4096;i=i+1) begin
                @(negedge clk);raw_x=i;raw_y=2017;sample_valid=1;
                @(posedge clk);#1;
                ideal=-20.94655205209193+0.06775855846199104*i;
                if(ideal<0.0) ideal=0.0;if(ideal>239.0) ideal=239.0;
                err=point_y-ideal;if(err<0.0) err=-err;
                if(!point_valid || point_x!=159 || point_y<last_y || err>0.535)
                    $fatal(1,"Panel Y oracle/monotonic/cross-axis failure raw%0d got%0d error%f",i,point_y,err);
                last_y=point_y;
            end
            last_x=319;
            for(i=0;i<4096;i=i+1) begin
                @(negedge clk);raw_x=2055;raw_y=i;sample_valid=1;
                @(posedge clk);#1;
                ideal=336.6843399202634-0.08787815991085601*i;
                if(ideal<0.0) ideal=0.0;if(ideal>319.0) ideal=319.0;
                err=point_x-ideal;if(err<0.0) err=-err;
                if(!point_valid || point_y!=118 || point_x>last_x || err>0.535)
                    $fatal(1,"Panel X oracle/monotonic/cross-axis failure raw%0d got%0d error%f",i,point_x,err);
                last_x=point_x;
            end
            @(negedge clk);sample_valid=0;ex=point_x;ey=point_y;raw_x=0;raw_y=0;
            @(posedge clk);#1;
            if(point_valid || point_x!=ex || point_y!=ey) $fatal(1,"Panel valid/payload hold");
            @(negedge clk);reset_n=0;sample_valid=1;
            @(posedge clk);#1;
            if(point_valid || point_x || point_y) $fatal(1,"Panel synchronous reset");
            $display("PASS: panel swap/inversion, signed Q16, corner vectors and held-out center, all4096 peraxis floatingoracle/clamp/monotonic/axisindependence, valid/hold/reset");
            passed=1;$finish;
        end
        check(0,0,0,0); check(199,199,0,0); check(200,200,0,0);
        check(2050,2050,159,119); check(3900,3900,319,239); check(4095,4095,319,239);
        // All 4096 ADC codes, independent cross-axis sweep and monotonicity.
        for(i=0;i<4096;i=i+1) begin
            ex=(i<=200)?0:((i>=3900)?319:((i-200)*319/3700));
            ey=(4095-i<=200)?0:((4095-i>=3900)?239:((3895-i)*239/3700));
            check(i,4095-i,ex,ey);
            if(point_x<last_x) $fatal(1,"X not monotonic");
            if(i && point_y>last_y) $fatal(1,"Y not monotonic");
            last_x=point_x; last_y=point_y;
        end
        @(negedge clk); sample_valid=0;
        @(posedge clk); #1;
        if(point_valid) $fatal(1,"point_valid not cleared");
        ex=point_x; ey=point_y;
        @(negedge clk); raw_x=200; raw_y=200;
        @(posedge clk); #1;
        if(point_x !== ex || point_y !== ey) $fatal(1,"Payload changed without input valid");
        @(negedge clk); reset_n=0; sample_valid=1;
        @(posedge clk); #1;
        if(point_valid || point_x || point_y) $fatal(1,"Calibration reset");
        $display("PASS: calibration endpoints, midpoint, clipping, all 4096 codes on both axes, valid and reset");
        passed=1; $finish;
    end
    initial begin #4000000; $fatal(1,"Calibration watchdog"); end
endmodule
