# =============================================================================
# C0 - clocks only
#
# The core clock, plus the copy of it that leaves the chip to clock the
# synchronous write port of the external data memory. Declaring mem_clk as a
# generated clock lets the write-side output delays (c1_io.sdc) be referenced
# to the clock the memory actually sees.
#
# With only this file, every reg-to-reg path is timed but no I/O path is:
# check_setup lists the outputs as unconstrained endpoints, and paths that
# start at an input are not timed at all (a register fed by one still counts
# as constrained, so check_setup cannot show that gap; C1 closes it).
#
# ::CORE_PERIOD (ns) is set by flow/sta.tcl (or sdc/pnr.sdc for LibreLane).
# =============================================================================
create_clock -name clk -period $::CORE_PERIOD [get_ports clk]
create_generated_clock -name mem_clk -source [get_ports clk] -divide_by 1 \
    [get_ports mem_clk]
