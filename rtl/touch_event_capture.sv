// Passive 5MHz event capture. Protocol v1: docs/jtag-touch-capture.md.
// JTAG controls only this recorder; it never drives reader, LCD or ML controls.
module touch_event_capture (
    input logic clk, reset_n,
    input logic sample_valid,
    input logic capture_end, // Passive trial-end observation; detail epochs only.
    input logic [11:0] raw_x,raw_y,
    input logic conversion_valid,reader_busy,touch_cs_n,
    input logic [11:0] conversion_adc,
    input logic [2:0] conversion_ordinal,
    input logic target_event_valid,
    input logic [2:0] target_id,
    input logic [8:0] target_x,target_y,
    input logic point_valid,
    input logic [8:0] point_x,point_y,
    input logic lcd_point_valid,lcd_ready,irq_sync,pipeline_reset_n,
    input logic [15:0] command_async,
    output logic [159:0] response
);
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    logic [15:0] command_meta,command_sync;
    logic freeze_prev;
    wire frozen=command_sync[0] && freeze_prev;
    logic [127:0] records[0:63];
    logic [6:0] stored_count;
    logic [31:0] next_sequence,ticks,lost_count;
    logic ack,pending,pending_token;
    logic [31:0] pending_envelope;
    logic [127:0] pending_header,read_data;
    logic pending_is_header,pending_invalid;
    logic irq_previous;
    logic epoch_stopped;
    // Track the baseline even when busy/frozen so no synthetic edge is created.
    always_ff @(posedge clk or negedge reset_n)
        if(!reset_n) irq_previous<=1'b1;
        else irq_previous<=irq_sync;
    wire conversion_event=command_sync[10] && conversion_valid;
    wire irq_event=command_sync[10] && !reader_busy && touch_cs_n && (irq_sync!=irq_previous);
    wire [2:0] event_count={2'd0,sample_valid}+{2'd0,point_valid}+
        {2'd0,conversion_event}+{2'd0,irq_event}+{2'd0,target_event_valid};
    wire [31:0] record_sequence=next_sequence+{29'd0,event_count}-32'd1;
    wire accepted=point_valid && lcd_point_valid && lcd_ready && pipeline_reset_n;
    wire [127:0] legacy_record={8'hD6,4'd1,(point_valid?4'd1:4'd0),
        record_sequence,ticks,raw_x,raw_y,point_x,point_y,
        point_valid,lcd_point_valid,lcd_ready,accepted,irq_sync,pipeline_reset_n};
    // Diagnostic flags describe the recorder edge, not analog acquisition time.
    wire [127:0] diagnostic_record={8'hD6,4'd1,(conversion_event?4'd3:4'd4),
        record_sequence,ticks,(conversion_event?conversion_adc:12'd0),9'd0,
        (conversion_event?conversion_ordinal:3'd0),20'd0,
        touch_cs_n,reader_busy,irq_sync,pipeline_reset_n};
    wire [127:0] target_record={8'hD6,4'd1,4'd5,record_sequence,ticks,
        21'd0,target_id,target_x,target_y,5'd0,pipeline_reset_n};
    wire [127:0] event_record=(point_valid || sample_valid)?legacy_record:
        (target_event_valid?target_record:diagnostic_record);
    function automatic [31:0] saturating_add(input [31:0] value,input [2:0] amount);
        reg [32:0] wide;
        begin
            wide={1'b0,value}+{{30{1'b0}},amount};
            saturating_add=wide[32]?32'hffffffff:wide[31:0];
        end
    endfunction
    always_ff @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin command_meta<=0;command_sync<=0;freeze_prev<=0;end
        else begin command_meta<=command_async;command_sync<=command_meta;freeze_prev<=command_sync[0];end
    end
    always_ff @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin
            stored_count<=0;next_sequence<=0;ticks<=0;lost_count<=0;epoch_stopped<=0;
            response<=0;ack<=0;pending<=0;pending_token<=0;
            pending_envelope<=0;pending_header<=0;read_data<=0;
            pending_is_header<=0;pending_invalid<=0;
        end else begin
            ticks<=ticks+32'd1;
            // Keep the event on the end-observation edge, then retain this
            // epoch through later IRQ chatter/UI restarts. A commanded frozen
            // clear is the only rearm. Legacy recording ignores capture_end.
            if(!command_sync[0] && command_sync[10] && capture_end)
                epoch_stopped<=1;
            // Freeze takes priority over events on the edge it is observed.
            // Never overwrite. A full buffer or simultaneous raw+point reports loss.
            if(!command_sync[0] && !epoch_stopped && event_count!=0) begin
                next_sequence<=next_sequence+{29'd0,event_count};
                if(stored_count<7'd64) begin
                    records[stored_count[5:0]]<=event_record;
                    stored_count<=stored_count+7'd1;
                    if(event_count>1) lost_count<=saturating_add(lost_count,event_count-3'd1);
                end else lost_count<=saturating_add(lost_count,event_count);
            end
            if(pending) begin
                response<={pending_envelope,(pending_invalid?128'd0:
                    (pending_is_header?pending_header:read_data))};
                ack<=pending_token;
                pending<=0;
            end else if(command_sync[7]!=ack) begin
                pending<=1;pending_token<=command_sync[7];
                pending_is_header<=command_sync[9] || command_sync[8];
                // Envelope: magic16,version4,invalid,lost,count7,frozen,header,ack.
                pending_envelope<={16'h4C43,4'd1,
                    (!frozen || (!command_sync[9] && !command_sync[8] && {1'b0,command_sync[6:1]}>=stored_count)),
                    (lost_count!=0),stored_count,frozen,(command_sync[9] || command_sync[8]),command_sync[7]};
                pending_invalid<=!frozen || (!command_sync[9] && !command_sync[8] && {1'b0,command_sync[6:1]}>=stored_count);
                pending_header<={8'hD6,4'd1,4'd2,next_sequence,ticks,lost_count,
                    stored_count,command_sync[6:1],(stored_count==7'd64),frozen,1'b1};
                // Synchronous read; consumed on the following clock, after data is registered.
                read_data<=records[command_sync[6:1]];
                if(command_sync[8] && frozen) begin
                    stored_count<=0;next_sequence<=0;lost_count<=0;epoch_stopped<=0;
                    pending_invalid<=0;
                    pending_envelope<={16'h4C43,4'd1,1'b0,1'b0,7'd0,1'b1,1'b1,command_sync[7]};
                    pending_header<={8'hD6,4'd1,4'd2,32'd0,ticks,32'd0,7'd0,command_sync[6:1],1'b0,1'b1,1'b1};
                end
            end
        end
    end
endmodule
