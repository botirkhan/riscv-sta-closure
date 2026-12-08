# =============================================================================
# sta.tcl - OpenSTA run for one (netlist, corner, constraint set)
#
#   sta -no_init -exit flow/sta.tcl          (environment below)
#
#   STA_LIB      liberty file of the corner
#   STA_NETLIST  gate-level netlist from flow/synth (sky130_fd_sc_hd cells)
#   STA_TOP      top module (sta_top)
#   STA_SDC      space-separated SDC files, read in order (C0 [C1 [C2]])
#   STA_PERIOD   core clock period in ns (seen by the SDC as ::CORE_PERIOD)
#
# Everything goes to stdout between "### <section>" markers;
# scripts/qor_flow.py splits and parses it.
# =============================================================================
set lib     $::env(STA_LIB)
set netlist $::env(STA_NETLIST)
set top     $::env(STA_TOP)
set ::CORE_PERIOD $::env(STA_PERIOD)

puts "### setup"
read_liberty $lib
read_verilog $netlist
link_design $top
foreach f $::env(STA_SDC) {
    puts "reading $f"
    read_sdc $f
}

# Vectorless power: 10% toggle rate on the inputs, propagated through the logic.
set_power_activity -input -activity 0.1

# Option names changed across OpenSTA versions; try the new spelling first.
proc rc {args} {
    if {[catch {report_checks {*}$args} err]} {
        set a [string map {-group_path_count -group_count -endpoint_path_count -endpoint_count} $args]
        report_checks {*}$a
    }
}

puts "### check_setup"
check_setup -verbose -unconstrained_endpoints -multiple_clock -no_clock -loops -generated_clocks

puts "### clocks"
report_clock_properties

puts "### summary"
report_wns
report_tns
report_worst_slack -max -digits 3
report_worst_slack -min -digits 3
foreach k {max_slew max_capacitance max_fanout} {
    if {[catch {puts "drv $k [sta::${k}_violation_count]"}]} { puts "drv $k n/a" }
}

puts "### setup_paths"
rc -path_delay max -group_path_count 3 -fields {slew cap fanout net} -digits 3

puts "### hold_paths"
rc -path_delay min -group_path_count 2 -digits 3

puts "### setup_ends"
rc -path_delay max -group_path_count 100000 -endpoint_path_count 1 -slack_max 0 -format end -digits 3

puts "### hold_ends"
rc -path_delay min -group_path_count 100000 -endpoint_path_count 1 -slack_max 0 -format end -digits 3

puts "### skew"
catch {report_clock_skew -setup -digits 3}
catch {report_clock_skew -hold -digits 3}

puts "### power"
report_power -digits 6

puts "### end"
