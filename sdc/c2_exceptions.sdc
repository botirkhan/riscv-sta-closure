# =============================================================================
# C2 - timing exceptions
#
# False paths: the debug/status ports are static observation ports. The FPGA
# board shows them on LEDs/7-segment displays and the testbench reads them
# after the run; nothing samples them on a clock edge, and dbg_reg_addr comes
# from slide switches. Under C1 the dbg_reg_addr -> register file debug read
# -> dbg_reg_data feed-through gets 0.5P + 0.5P = the whole cycle as external
# delay and fails by construction. That violation is not real.
#
# Multicycle: mtime (rtl/soc/clint.sv) is read-only and only loads on a
# prescaler tick, once every PRESCALE_T = 4 cycles (sta_top parameter). Its
# 64-bit incrementer path mtime -> mtime therefore has 4 cycles for setup. The
# hold check moves back with it (-hold 3) so it stays at the launch edge.
# The compare mtime >= mtimecmp feeds the core's interrupt logic every cycle
# and keeps its single-cycle constraint.
# =============================================================================
set_false_path -from [get_ports {dbg_reg_addr[*]}]
set_false_path -to   [get_ports {dbg_reg_data[*] dbg_pc[*] dbg_state[*] halted cnt_*}]

# Synthesis renames the flop instances, but the nets driven by their Q pins
# keep the RTL name (u_clint.mtime[n]), so find the flops through those nets.
set ::mtime_ffs {}
foreach net [get_nets -hierarchical *mtime*] {
    if {[string match {*mtimecmp*} [get_full_name $net]]} { continue }
    foreach pin [get_pins -of_objects $net] {
        if {[string match {*/Q} [get_full_name $pin]]} {
            lappend ::mtime_ffs [get_cells -of_objects $pin]
        }
    }
}
puts "c2_exceptions.sdc: [llength $::mtime_ffs] mtime registers get the 4-cycle multicycle path"
if {[llength $::mtime_ffs] > 0} {
    set_multicycle_path -setup 4 -from $::mtime_ffs -to $::mtime_ffs
    set_multicycle_path -hold  3 -from $::mtime_ffs -to $::mtime_ffs
}
