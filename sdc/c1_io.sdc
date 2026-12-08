# =============================================================================
# C1 - I/O budgets, clock margins, environment
#
# Memory interface (both memories are asynchronous-read, see sta_top.sv):
# the address leaves on one clock edge and the read data must be back and
# registered by the next one. The cycle is split into a budget:
#
#   0 ............ 0.25P ............... 0.60P ................. P
#   | core: clk->q  |  wires + memory     | core: rdata -> flop  |
#   |  -> addr pin  |  access time        |  (load align, IF/ID) |
#
#   set_output_delay 0.75P on *_addr   (addr must leave by 0.25P)
#   set_input_delay  0.60P on *_rdata  (rdata arrives at 0.60P)
#
# The data-memory write port is synchronous, clocked by mem_clk at the memory:
# its we/be/wdata need a setup of 0.15P there.
#
# Board-level controls and the debug/status ports get a plain half-cycle
# budget each way here; C2 then removes the ones that are not real paths.
# =============================================================================
set P $::CORE_PERIOD

# ---- clock margins (pre-CTS: jitter + expected skew) ----------------------
set_clock_uncertainty -setup 0.25 [get_clocks clk]
set_clock_uncertainty -hold  0.10 [get_clocks clk]
set_clock_transition 0.15 [get_clocks clk]

# ---- design rules ----------------------------------------------------------
# Limits for the logic-repair step (flow/repair.tcl buffers and resizes until
# they hold) and for the DRV counts in the QoR table. 1.5 ns is the max
# transition the sky130_fd_sc_hd liberty itself allows.
set_max_fanout 16 [current_design]
set_max_transition 1.5 [current_design]

# ---- environment -----------------------------------------------------------
set data_inputs [get_ports {rst ce imem_rdata[*] dmem_rdata[*] dbg_reg_addr[*]}]
set_driving_cell -lib_cell sky130_fd_sc_hd__buf_2 -pin X $data_inputs
set_load 0.033442 [all_outputs]

# ---- memory read budget ----------------------------------------------------
set_output_delay [expr {0.75 * $P}] -clock clk [get_ports {imem_addr[*] dmem_addr[*]}]
set_input_delay  [expr {0.60 * $P}] -clock clk [get_ports {imem_rdata[*] dmem_rdata[*]}]

# ---- memory write port (synchronous, clocked by mem_clk) -------------------
set_output_delay [expr {0.15 * $P}] -clock mem_clk \
    [get_ports {dmem_we dmem_be[*] dmem_wdata[*]}]

# ---- board controls and debug/status ports ---------------------------------
set_input_delay  [expr {0.50 * $P}] -clock clk [get_ports {rst ce dbg_reg_addr[*]}]
set_output_delay [expr {0.50 * $P}] -clock clk \
    [get_ports {dbg_reg_data[*] dbg_pc[*] dbg_state[*] halted cnt_*}]
