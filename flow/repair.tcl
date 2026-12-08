# =============================================================================
# repair.tcl - OpenROAD logic repair on the Yosys netlist (before placement)
#
#   openroad -no_init -exit flow/repair.tcl          (environment below)
#
# Yosys/ABC sizes the logic it maps, but nets that go straight from a port or
# a flop to many flop pins (ce -> every enable pin, the pipeline-control FSM
# -> every stall/flush mux) come out unbuffered, with multi-ns slews. This
# step does what a commercial synthesis tool's high-fanout/DRV fixing does:
# buffer and resize until max fanout / max transition / max cap hold.
# ABC's own buffers are kept: with no placement yet, repair_design cannot
# rebuild a whole tree well (a first version that called remove_buffers left
# one flop driving 1,024 pins). With no placement there is no wire RC either:
# cell delay and pin load only, so max fanout (which needs placement to split
# a net sensibly) is reported but not fully fixed here. Ports get a buffer
# each, and repair runs against the slow (ss) liberty so the limits hold at
# the worst corner.
#
#   RP_TLEF RP_LEF RP_LIB RP_NETLIST RP_OUT RP_SDC RP_PERIOD RP_DONT_USE
# =============================================================================
read_lef     $::env(RP_TLEF)
read_lef     $::env(RP_LEF)
read_liberty $::env(RP_LIB)
read_verilog $::env(RP_NETLIST)
link_design  sta_top
set ::CORE_PERIOD $::env(RP_PERIOD)
foreach f $::env(RP_SDC) { read_sdc $f }
set_dont_use $::env(RP_DONT_USE)

puts "### before"
report_check_types -max_slew -max_capacitance -max_fanout
report_worst_slack -max -digits 3

buffer_ports -inputs -outputs
repair_design -verbose
repair_tie_fanout sky130_fd_sc_hd__conb_1/LO
repair_tie_fanout sky130_fd_sc_hd__conb_1/HI

puts "### after"
report_check_types -max_slew -max_capacitance -max_fanout
report_worst_slack -max -digits 3
report_design_area

write_verilog $::env(RP_OUT)
puts "### done"
