transcript on
cd "D:/fpga/cyclone2-lcd-ml-direct/verification"
if {[file exists work_touch_event_capture_tb]} { vdel -lib work_touch_event_capture_tb -all }
vlib work_touch_event_capture_tb
vmap work work_touch_event_capture_tb
vlog -sv "D:/Program/altera/13.0sp1/modelsim_ase/altera/verilog/src/altera_mf.v"
vlog -sv "D:/fpga/cyclone2-lcd-ml-direct/rtl/cyclone2_joystick_diag.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/cyclone2_lcd_ml_hw.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/fx2_pc_link.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/lcd_live_writer.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/touch_capture_top.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/touch_event_capture.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/touch_frame_adapter.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/touch_jtag_probe.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/touch_ml_top.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/touch_target_test.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/xpt2046_calibrator.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/xpt2046_reader.sv"  "D:/fpga/cyclone2-lcd-ml-direct/rtl/experiments/ml_inference_boundary.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/experiments/ml_inference_scanpipe.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/experiments/touch_ml_boundary_top.sv" "D:/fpga/cyclone2-lcd-ml-direct/rtl/experiments/touch_ml_scanpipe_top.sv"  "D:/fpga/cyclone2-lcd-ml-direct/verification/touch_event_capture_tb.sv"
vsim -t 1ps -L work_touch_event_capture_tb touch_event_capture_tb
run -all
quit -f
