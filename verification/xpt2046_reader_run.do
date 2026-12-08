transcript on
if {[file exists work_reader]} { vdel -lib work_reader -all }
vlib work_reader
vmap work work_reader
vlog -sv "D:/fpga/cyclone2-lcd-ml-direct/rtl/xpt2046_reader.sv" "D:/fpga/cyclone2-lcd-ml-direct/verification/xpt2046_reader_tb.sv"
vsim -t 1ps -L work_reader xpt2046_reader_tb
run -all
quit -f
