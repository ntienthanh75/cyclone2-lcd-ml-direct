# Passive HDBG transport. No LCD/touch/ML control writes, only recorder commands.
package require ::quartus::insystem_source_probe
proc uint_bits {bits} {
    set n 0
    foreach bit [split $bits ""] {set n [expr {$n*2+$bit}]}
    return $n
}
proc field {bits hi lo} {
    return [uint_bits [string range $bits [expr {159-$hi}] [expr {159-$lo}]]]
}
proc source_bits {value} {
    set bits ""
    for {set b 15} {$b>=0} {incr b -1} {append bits [expr {($value>>$b)&1}]}
    return $bits
}
proc source_read {} {
    global instance
    set b [string trim [read_source_data -instance_index $instance]]
    if {![regexp {^[01]{16}$} $b]} {error "Malformed source bitstring: $b"}
    return [uint_bits $b]
}
proc source_write {value} {
    global instance
    write_source_data -instance_index $instance -value [source_bits $value]
}
proc probe_read {} {
    global instance
    set b [string trim [read_probe_data -instance_index $instance]]
    if {![regexp {^[01]{160}$} $b]} {error "Malformed probe bitstring"}
    return $b
}
proc request {header clear address} {
    set previous [expr {[source_read]&128}]
    # Data/selection settles independently before the request toggle crosses CDC.
    set value [expr {1|($address<<1)|($header<<9)|($clear<<8)|$previous|([source_read]&1024)}]
    source_write $value
    after 10
    # Finish any request inherited from a previous host session before toggling.
    set synced 0
    for {set n 0} {$n<80} {incr n} {
        set bits [probe_read]
        if {[field $bits 128 128]==($previous>>7)} {set synced 1;break}
        after 5
    }
    if {!$synced} {error "Previous recorder request never acknowledged"}
    set token [expr {1-($previous>>7)}]
    source_write [expr {$value^128}]
    for {set n 0} {$n<80} {incr n} {
        set bits [probe_read]
        if {[field $bits 159 144]==19523 && [field $bits 143 140]==1 && [field $bits 128 128]==$token} {
            if {![field $bits 130 130] || [field $bits 129 129]!=($header || $clear)} {
                error "Recorder response is not frozen or has wrong transaction kind"
            }
            return $bits
        }
        after 5
    }
    error "Recorder response timeout; clock/reset/protocol mismatch"
}
proc valid_header {} {
    set bits [request 1 0 0]
    if {[field $bits 139 139] || [field $bits 127 120]!=214 || [field $bits 119 116]!=1 || [field $bits 115 112]!=2 ||
        [field $bits 137 131]!=[field $bits 15 9] || ![field $bits 1 1]} {error "Invalid recorder header"}
    return $bits
}
proc run_action {action csv_path} {
    if {$action=="smoke" || $action=="arm" || $action=="arm-detail"} {
        # Select mode only while frozen; changing mode cannot drive the design.
        source_write [expr {([source_read]&128)|1}]
        set b [request 1 1 0]
        if {[field $b 139 139] || [field $b 137 131] || [field $b 111 80] || [field $b 47 16]} {
            error "Frozen clear failed"
        }
        if {$action=="smoke"} {
            set b [request 0 0 0]
            if {![field $b 139 139] || [regexp {1} [string range $b 32 159]]} {error "Invalid slot exposed RAM data"}
            set b [valid_header]
            puts "PROTOCOL_SMOKE_PASS empty count=0, invalid slot zero, staged request/ack, frozen header"
        } else {
            # Start capture while retaining the completed request token. Clear is not held.
            if {$action=="arm-detail"} {
                set capability [valid_header]
                if {![field $capability 0 0]} {error "Loaded image lacks per-conversion diagnostic capability"}
            }
            source_write [expr {([source_read]&128)|($action=="arm-detail"?1024:0)}]
            after 10
            if {[source_read]&1} {error "Failed to release recorder freeze"}
            puts "ARMED 64 events; mode=$action; detail adds eight ADC events per batch plus idle IRQ edges; recorder only"
        }
        return
    }
    if {$action!="dump"} {error "Unknown action"}
    set status [valid_header]
    set count [field $status 137 131]
    set lost [field $status 47 16]
    set sequence_count [field $status 111 80]
    if {$count>64} {error "Capture count exceeds capacity"}
    if {[file exists $csv_path]} {error "Refusing to overwrite CSV"}
    set f [open $csv_path {WRONLY CREAT EXCL}]
    puts $f "sequence,tick,kind,raw_x,raw_y,calibrated_x,calibrated_y,point_valid,lcd_point_valid,writer_ready,writer_accepted,irq_n,pipeline_reset_n,conversion_index,conversion_axis,conversion_adc,reader_busy,touch_cs_n,target_id,target_x,target_y"
    set previous_sequence -1
    set code [catch {
        for {set i 0} {$i<$count} {incr i} {
            set b [request 0 0 $i]
            if {[field $b 139 139] || [field $b 137 131]!=$count ||
                [field $b 127 120]!=214 || [field $b 119 116]!=1} {error "Invalid or incoherent record $i"}
            set kind [field $b 115 112]
            set seq [field $b 111 80]
            if {$kind ni {0 1 3 4 5} || $seq<=$previous_sequence} {error "Record kind/sequence mismatch"}
            set previous_sequence $seq
            set tick [field $b 79 48]
            set irq [field $b 1 1];set running [field $b 0 0]
            set target_id "";set target_x "";set target_y ""
            if {$kind<=1} {
                set point [field $b 5 5];set offered [field $b 4 4]
                set ready [field $b 3 3];set accepted [field $b 2 2]
                if {$point!=$kind || $accepted!=($point && $offered && $ready && $running)} {error "Acceptance flags inconsistent"}
                set x "";set y ""
                if {$kind==1} {set x [field $b 23 15];set y [field $b 14 6]}
                set row [list $seq $tick $kind [field $b 47 36] [field $b 35 24] $x $y $point $offered $ready $accepted $irq $running "" "" "" "" ""]
            } elseif {$kind==5} {
                if {[field $b 47 27] || [field $b 5 1]} {error "Target metadata reserved bits nonzero"}
                set target_id [field $b 26 24];set target_x [field $b 23 15];set target_y [field $b 14 6]
                if {$target_id>4 || $target_x>319 || $target_y>239} {error "Target metadata coordinates out of range"}
                set row [list $seq $tick $kind "" "" "" "" "" "" "" "" "" $running "" "" "" "" ""]
            } else {
                if {[field $b 35 27] || [field $b 23 4]} {error "Diagnostic reserved bits nonzero"}
                set ordinal "";set axis "";set adc ""
                if {$kind==3} {
                    set ordinal [field $b 26 24];set axis [expr {$ordinal&1}];set adc [field $b 47 36]
                } elseif {[field $b 47 36] || [field $b 26 24]} {error "IRQ record has conversion payload"}
                set row [list $seq $tick $kind "" "" "" "" "" "" "" "" $irq $running $ordinal $axis $adc [field $b 2 2] [field $b 3 3]]
            }
            lappend row $target_id $target_x $target_y
            puts $f [join $row ,]
        }
    } message]
    close $f
    if {$code} {error $message}
    set end_status [valid_header]
    if {[field $end_status 137 131]!=$count || [field $end_status 47 16]!=$lost || [field $end_status 111 80]!=$sequence_count} {
        error "Recorder state changed during frozen dump"
    }
    puts "CAPTURE_STATUS count=$count lost=$lost next_sequence=$sequence_count full=[field $status 2 2]"
    if {$lost!=0} {error "Capture has lost events; CSV retained as diagnostic evidence"}
}
if {[llength $argv]!=2} {error "Usage: touch_capture.tcl smoke|arm|arm-detail|dump output.csv"}
set action [lindex $argv 0]
set csv_path [lindex $argv 1]
set hardware [get_hardware_names]
if {[llength $hardware]!=1} {error "Require exactly one JTAG adapter; found $hardware"}
set hw [lindex $hardware 0]
set candidates {}
foreach d [get_device_names -hardware_name $hw] {if {[string match *EP2C5* $d]} {lappend candidates $d}}
if {[llength $candidates]!=1} {error "Require exactly one EP2C5 device; found $candidates"}
set device [lindex $candidates 0]
set found {}
foreach info [get_insystem_source_probe_instance_info -hardware_name $hw -device_name $device] {
    if {[lindex $info 3]=="HDBG" && [lindex $info 1]==16 && [lindex $info 2]==160} {lappend found [lindex $info 0]}
}
if {[llength $found]!=1} {error "Expected exactly one HDBG 16/160 instance; instrumented image not identified"}
set instance [lindex $found 0]
puts "DEVICE hardware=$hw device=$device instance=$instance"
start_insystem_source_probe -hardware_name $hw -device_name $device
set code [catch {run_action $action $csv_path} message]
set release_code [catch {end_insystem_source_probe} release_message]
if {$code} {error $message}
if {$release_code} {error $release_message}
