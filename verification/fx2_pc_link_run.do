transcript on
cd "D:/fpga/cyclone2-lcd-ml-direct/verification"
if {[file exists work_fx2]} { vdel -lib work_fx2 -all }
vlib work_fx2
vmap work work_fx2
vlog -sv "D:/Program/altera/13.0sp1/modelsim_ase/altera/verilog/src/altera_mf.v"
vlog -sv "D:/fpga/cyclone2-lcd-ml-direct/rtl/fx2_pc_link.sv" "D:/fpga/cyclone2-lcd-ml-direct/verification/fx2_pc_link_tb.sv"
vsim -t 1ps -L work_fx2 fx2_pc_link_tb
run -all
quit -f
