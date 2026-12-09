# Read the DBG in-system source probe (debug state of pc_stream_link + joystick).
# DBG probe (32-bit): {joy_sync[3:0], press_sync, shutdown_latched,
#   pipeline_reset_n, dbg[27:0]} where dbg[27:0] =
#   {seq[15:0], count[5:0], st[1:0], start_seen, sdone_seen, mirror_pending,
#    frame_done, res_latch} (dbg[31:28] of stream_link = count[7:6]+st, unused here)
# Usage:
#   quartus_stp -t pc_dbg.tcl read <samples>   -> prints one 32-bit hex per line
#   quartus_stp -t pc_dbg.tcl clear            -> clear sticky start/done flags
package require ::quartus::insystem_source_probe

set action [lindex $argv 0]
set samples [lindex $argv 1]

set hardware [get_hardware_names]
if {[llength $hardware]!=1} {error "Require exactly one JTAG adapter; found $hardware"}
set hw [lindex $hardware 0]
set candidates {}
foreach d [get_device_names -hardware_name $hw] {if {[string match *EP2C5* $d]} {lappend candidates $d}}
if {[llength $candidates]!=1} {error "Require exactly one EP2C5 device; found $candidates"}
set device [lindex $candidates 0]
set found {}
foreach info [get_insystem_source_probe_instance_info -hardware_name $hw -device_name $device] {
    if {[lindex $info 3]=="DBG" && [lindex $info 2]==32} {lappend found [lindex $info 0]}
}
if {[llength $found]!=1} {error "Expected exactly one DBG 16/32 instance; is the new SOF programmed?"}
set instance [lindex $found 0]
puts "DEVICE hardware=$hw device=$device instance=$instance"
start_insystem_source_probe -hardware_name $hw -device_name $device

proc bits_to_hex {bits} {
    set n 0
    foreach bit [split $bits ""] {set n [expr {$n*2+$bit}]}
    return [format 0x%08X $n]
}

if {$action eq "read"} {
    for {set i 0} {$i < $samples} {incr i} {
        set b [string trim [read_probe_data -instance_index $instance]]
        if {![regexp {^[01]{32}$} $b]} {error "Malformed probe bitstring: $b"}
        puts [bits_to_hex $b]
        after 100
    }
} elseif {$action eq "clear"} {
    write_source_data -instance_index $instance -value "0000000000000001"
    after 200
    write_source_data -instance_index $instance -value "0000000000000000"
    puts "cleared"
} else {
    error "unknown action $action"
}
end_insystem_source_probe
