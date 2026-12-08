`timescale 1ns/1ps
// Reader -> full-resolution calibration -> persistent 14x14 frame integration.
module touch_capture_top_tb;
    reg clk=0,reset_n=0,clear_frame=0,start_stream=0,touch_irq_n=1,touch_miso=0;
    wire touch_cs_n,touch_sclk,touch_mosi,stream_busy,input_frame_valid,input_frame_last,stream_done;
    wire sample_valid_debug,point_valid_debug;
    wire conversion_valid_debug,reader_busy_debug;
    wire [11:0] conversion_adc_debug;
    wire [2:0] conversion_ordinal_debug;
    integer conversion_events=0;
    wire [7:0] input_pixel_index;
    wire [3:0] input_pixel;
    wire [11:0] raw_x_debug,raw_y_debug;
    wire [8:0] point_x_debug,point_y_debug;
    reg passed=0;
    reg [11:0] target_x=0,target_y=0;
    reg [15:0] response=0;
    reg [195:0] expected_frame=0;
    integer press_tx=0,rises=0,pixels=0,samples=0,before_samples;
    always #100 clk=~clk;
    touch_capture_top #(.CLOCK_DIV(4)) dut (.*);
    always @(negedge touch_cs_n) if(reset_n) begin
        response={1'b0,((press_tx%2)==0 ? target_x : target_y),3'b000};
        press_tx=press_tx+1;rises=0;
    end
    always @(posedge touch_sclk) if(reset_n && !touch_cs_n) rises=rises+1;
    always @(negedge touch_sclk) if(reset_n) begin
        if(rises>=8 && rises<24) touch_miso=response[23-rises];
        else touch_miso=0;
    end
    always @(posedge clk) begin
        #1;
        if(!reset_n) conversion_events=0;
        if(reset_n && conversion_valid_debug) begin
            if(conversion_ordinal_debug !== (press_tx-1)%8 ||
               conversion_adc_debug !== ((press_tx%2)?target_x:target_y) || !reader_busy_debug)
                $fatal(1,"Capture conversion debug forwarding mismatch");
            conversion_events=conversion_events+1;
        end
        if(sample_valid_debug) samples=samples+1;
        if(input_frame_valid) begin
            if(input_pixel_index !== pixels || input_pixel !== (expected_frame[pixels]?4'hf:4'h0))
                $fatal(1,"Capture frame index=%0d expected=%0d pixel=%h",input_pixel_index,pixels,input_pixel);
            if(input_frame_last !== (pixels==195)) $fatal(1,"Frame last misaligned");
            pixels=pixels+1;
        end
    end
    task automatic press(input integer rx,input integer ry,input integer x,input integer y,input integer frame_cell);
        begin
            @(negedge clk);press_tx=0;target_x=rx;target_y=ry;touch_irq_n=0;
            wait(sample_valid_debug);#2;
            if(raw_x_debug !== rx || raw_y_debug !== ry || press_tx != 8) $fatal(1,"Capture raw average/transaction mismatch");
            wait(point_valid_debug);#2;
            if(point_x_debug !== x || point_y_debug !== y) $fatal(1,"Full-resolution coordinate mismatch");
            expected_frame[frame_cell]=1;
            repeat(4) @(negedge clk);touch_irq_n=1;
            repeat(10) @(negedge clk);
        end
    endtask
    task automatic stream;
        begin
            @(negedge clk);pixels=0;start_stream=1;
            @(negedge clk);start_stream=0;
            wait(stream_done);#2;
            if(pixels!=196 || stream_busy) $fatal(1,"Capture stream length/busy mismatch");
            repeat(3) @(negedge clk);
        end
    endtask
    initial begin
        repeat(3) @(negedge clk);reset_n=1;
        press(200,200,0,0,0);
        press(2050,2050,159,119,90);
        press(3900,3900,319,239,195);
        // Cancelled press must not add a new ML-frame cell.
        before_samples=samples;
        @(negedge clk);press_tx=0;target_x=1100;target_y=2800;touch_irq_n=0;
        repeat(12) @(posedge touch_sclk);
        @(negedge clk);touch_irq_n=1;
        repeat(1800) @(negedge clk);
        if(samples!=before_samples) $fatal(1,"Cancelled press leaked into capture pipeline");
        if(conversion_events!=32) $fatal(1,"Expected eight conversions for three presses plus cancelled batch");
        stream;
        @(negedge clk);clear_frame=1;
        @(negedge clk);clear_frame=0;expected_frame=0;
        stream;
        $display("PASS: capture three presses, full-resolution coordinates, 196 ordered pixels, cancelled press isolation, clear");
        passed=1;$finish;
    end
    initial begin #3000000;$fatal(1,"Capture watchdog");end
endmodule
