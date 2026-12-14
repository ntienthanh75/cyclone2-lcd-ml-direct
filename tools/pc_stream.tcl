# JTAG (USB-Blaster) PC stream reader for the STRM in-system source/probe.
# FPGA->PC: 32-bit probe word = {seq[15:0], packet_word[15:0]}.
# Host acks each consumed word by writing seq back on the 16-bit source port.
# Usage: quartus_stp -t pc_stream.tcl read <out_csv> <max_words>
package require ::quartus::insystem_source_probe

proc uint_bits {bits} {
    set n 0
    foreach bit [split $bits ""] {set n [expr {$n*2+$bit}]}
    return $n
}
proc source_bits {value} {
    set bits ""
    for {set b 15} {$b>=0} {incr b -1} {append bits [expr {($value>>$b)&1}]}
    return $bits
}

set action [lindex $argv 0]
set csv_path [lindex $argv 1]
set max_words [lindex $argv 2]

set hardware [get_hardware_names]
if {[llength $hardware]!=1} {error "Require exactly one JTAG adapter; found $hardware"}
set hw [lindex $hardware 0]
set candidates {}
foreach d [get_device_names -hardware_name $hw] {if {[string match *EP2C5* $d]} {lappend candidates $d}}
if {[llength $candidates]!=1} {error "Require exactly one EP2C5 device; found $candidates"}
set device [lindex $candidates 0]
set found {}
foreach info [get_insystem_source_probe_instance_info -hardware_name $hw -device_name $device] {
    if {[lindex $info 3]=="STRM" && [lindex $info 1]==16 && [lindex $info 2]==32} {lappend found [lindex $info 0]}
}
if {[llength $found]!=1} {error "Expected exactly one STRM 16/32 instance; is the new SOF programmed?"}
set instance [lindex $found 0]
puts "DEVICE hardware=$hw device=$device instance=$instance"
start_insystem_source_probe -hardware_name $hw -device_name $device

if {$action eq "read"} {
    set fh [open $csv_path w]
    puts $fh "seq,word"
    set last -1
    set last_ack -1
    set got 0
    set idle 0
    # idle cap: each idle read_probe_data is a JTAG round trip (~20us), so
    # 20000 idles ~0.4s -- the poller re-spawns immediately and keeps the
    # rolling buffer, nothing is lost (the FPGA holds every word until acked)
    while {$got < $max_words && $idle < 20000} {
        set b [string trim [read_probe_data -instance_index $instance]]
        if {![regexp {^[01]{32}$} $b]} {error "Malformed probe bitstring: $b"}
        set seq  [uint_bits [string range $b 0 15]]
        set word [uint_bits [string range $b 16 31]]
        if {$seq != $last} {
            puts $fh "$seq,[format 0x%04X $word]"
            flush $fh
            set last $seq
            incr got
            set idle 0
            # per-word ack: the probe exposes only the latest sample, so the FPGA
            # must wait for ack == seq before advancing (no host-side buffer)
            write_source_data -instance_index $instance -value [source_bits $seq]
            set last_ack $seq
        } else {
            incr idle
        }
    }
    close $fh
    puts "WORDS got=$got"
} elseif {$action eq "write"} {
    # write a 16-bit value to the STRM source port once (e.g. 0xFFFF = soft reset)
    set val [lindex $argv 1]
    set bits ""
    for {set b 15} {$b>=0} {incr b -1} {append bits [expr {($val>>$b)&1}]}
    write_source_data -instance_index $instance -value $bits
    puts "WROTE [format 0x%04X $val]"
} else {
    error "unknown action $action"
}
end_insystem_source_probe
