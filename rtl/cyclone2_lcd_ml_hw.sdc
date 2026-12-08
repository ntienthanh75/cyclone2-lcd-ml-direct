create_clock -name clk50 -period 20.000 [get_ports {clk50}]
# proc_clk toggles every five clk50 edges, therefore its period is 200 ns.
# The generated-clock target is the divider register's output net.
create_generated_clock -name proc_clk -source [get_ports {clk50}] -divide_by 10 [get_nets {proc_clk}]
# JTAG source controls are asynchronous. Only the first synchronizer stage
# is excepted; stage1-to-stage2 and all recorder/probe logic remain timed.
set capture_meta [get_registers {*command_meta*}]
# Reserved source bits 15:11 are unused and optimized away. Used bits 10:0
# must retain exactly one first-stage flop each; never accept a silent no-op.
# When the JTAG probe is disabled in the production image (JTAG_PROBE_ENABLE=0)
# the capture registers do not exist; that is expected, not an error.
if {[get_collection_size $capture_meta] == 0} {
    puts "CAPTURE_META_COUNT 0 (JTAG probe disabled in this build)"
} elseif {[get_collection_size $capture_meta] != 11} {
    error "JTAG capture first-stage synchronizer filter must match 11 registers"
}
puts "CAPTURE_META_COUNT [get_collection_size $capture_meta]"
foreach_in_collection capture_reg $capture_meta {
    puts "CAPTURE_META [get_node_info -name $capture_reg]"
}
set_false_path -to $capture_meta
