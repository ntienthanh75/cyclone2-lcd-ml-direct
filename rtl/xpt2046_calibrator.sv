// Convert calibrated XPT2046 ADC samples into LCD coordinates.
//
// This calibration stage uses the fixed raw limits from the proven Nios
// application (200..3900).  The LCD output is full-resolution; the frame
// adapter still quantizes those coordinates into its reusable 14x14 ML frame.
// Keeping these two resolutions separate prevents a visible touch mark from
// being forced to the centre of a 14x14 cell.
// PANEL_CALIBRATION uses the four bound corner contacts captured20261115.
// ADCrawY inverted ->screenX; ADCrawX ->screenY. Center was excluded fromfit.
// Q16 coefficients are nearest-rounded independent-axis OLS, not factorylimits.
module xpt2046_calibrator #(parameter integer PANEL_CALIBRATION=0) (
    input  logic       clk,
    input  logic       reset_n,
    input  logic       sample_valid,
    input  logic [11:0] raw_x,
    input  logic [11:0] raw_y,
    output logic       point_valid,
    output logic [8:0] point_x,
    output logic [8:0] point_y
);
    function automatic [8:0] raw_to_x(input logic [11:0] raw);
        integer scaled;
        begin
            if (raw <= 12'd200) raw_to_x = 9'd0;
            else if (raw >= 12'd3900) raw_to_x = 9'd319;
            else begin
                scaled = (raw - 12'd200) * 319;
                raw_to_x = scaled / 3700;
            end
        end
    endfunction

    function automatic [8:0] raw_to_y(input logic [11:0] raw);
        integer scaled;
        begin
            if (raw <= 12'd200) raw_to_y = 9'd0;
            else if (raw >= 12'd3900) raw_to_y = 9'd239;
            else begin
                scaled = (raw - 12'd200) * 239;
                raw_to_y = scaled / 3700;
            end
        end
    endfunction

    function automatic [8:0] panel_x(input logic [11:0] raw);
        logic signed [31:0] value;
        begin
            value=32'sd22064945-32'sd5759*$signed({1'b0,raw});
            if(value<=32'sd0) panel_x=9'd0;
            else if(value>=(32'sd319<<<16)) panel_x=9'd319;
            else panel_x=(value+32'sd32768)>>>16;
        end
    endfunction
    function automatic [8:0] panel_y(input logic [11:0] raw);
        logic signed [31:0] value;
        begin
            value=32'sd4441*$signed({1'b0,raw})-32'sd1372753;
            if(value<=32'sd0) panel_y=9'd0;
            else if(value>=(32'sd239<<<16)) panel_y=9'd239;
            else panel_y=(value+32'sd32768)>>>16;
        end
    endfunction

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            point_valid <= 1'b0;
            point_x <= 9'd0;
            point_y <= 9'd0;
        end else begin
            point_valid <= sample_valid;
            if (sample_valid) begin
                point_x <= PANEL_CALIBRATION?panel_x(raw_y):raw_to_x(raw_x);
                point_y <= PANEL_CALIBRATION?panel_y(raw_x):raw_to_y(raw_y);
            end
        end
    end
endmodule
