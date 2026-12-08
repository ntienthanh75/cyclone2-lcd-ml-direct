// Altera In-System Sources/Probes transport, no external pins or CPU.
// The Quartus simulation model is a black box; ENABLE_JTAG=0 is test-only.
module touch_jtag_probe #(parameter ENABLE_JTAG=1, parameter RECORDER_ENABLE=1) (
    input logic clk,reset_n,sample_valid,
    input logic capture_end,
    input logic [11:0] raw_x,raw_y,
    input logic conversion_valid,reader_busy,touch_cs_n,
    input logic [11:0] conversion_adc,
    input logic [2:0] conversion_ordinal,
    input logic target_event_valid,
    input logic [2:0] target_id,
    input logic [8:0] target_x,target_y,
    input logic point_valid,
    input logic [8:0] point_x,point_y,
    input logic lcd_point_valid,lcd_ready,irq_sync,pipeline_reset_n
);
    wire [15:0] command_async;
    wire [159:0] response;
    generate if(ENABLE_JTAG) begin: physical_jtag
        altsource_probe #(.probe_width(160),.source_width(16),
            .instance_id("TOUCHDBG"),.source_initial_value("0"),
            .sld_auto_instance_index("YES"),.enable_metastability("NO")) transport (
            .probe(response),.source(command_async),.source_clk(clk),.source_ena(1'b1));
    end else begin: simulation_only
        assign command_async=16'd0;
    end endgenerate
    generate if (RECORDER_ENABLE) begin : recorder_on
        touch_event_capture recorder (.*);
    end endgenerate
endmodule
