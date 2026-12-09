vlib work_pcstream
vlog -sv "D:/Program/altera/13.0sp1/modelsim_ase/altera/verilog/src/altera_mf.v"
vlog -sv ../rtl/pc_stream_link.sv pc_stream_link_tb.sv
vsim -t 1ps -L work_pcstream pc_stream_link_tb
run -all
