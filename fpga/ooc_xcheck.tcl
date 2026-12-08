# fpga/ooc_xcheck.tcl - Vivado cross-check of the RTL fixes on Artix-7
#   vivado -mode batch -source fpga/ooc_xcheck.tcl -tclargs <variant> <period_ns> <out_dir>
# Out-of-context place + route of sta_top (all ports left unplaced), only the
# core clock constrained: shows whether R1/R2 move the same critical path on
# a different technology. Run by scripts/fpga_xcheck.py.
set variant [lindex $argv 0]
set period  [lindex $argv 1]
set out     [file normalize [lindex $argv 2]]
set root    [file normalize [file dirname [info script]]/..]
file mkdir $out
set defs {}
if {$variant eq "r1"}    { set defs {OPT_FWD_ID} }
if {$variant eq "r1_r2"} { set defs {OPT_FWD_ID OPT_NARROW_FLUSH} }
if {$variant eq "r1_r2_r3"} { set defs {OPT_FWD_ID OPT_NARROW_FLUSH OPT_FAST_LOAD} }
foreach f {rtl/core/riscv_pkg.sv rtl/core/alu.sv rtl/core/branch_unit.sv rtl/core/control_unit.sv
           rtl/core/forwarding_unit.sv rtl/core/hazard_unit.sv rtl/core/imm_gen.sv
           rtl/core/pipe_reg.sv rtl/core/regfile.sv rtl/core/csr_unit.sv rtl/core/riscv_core.sv
           rtl/soc/clint.sv rtl/asic/sta_top.sv} {
  read_verilog -sv $root/$f
}
set_property verilog_define $defs [current_fileset]
synth_design -top sta_top -part xc7a100tcsg324-1 -mode out_of_context -verilog_define $defs
create_clock -name clk -period $period [get_ports clk]
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -max_paths 3 -file $out/timing_summary.rpt
report_timing -max_paths 1 -path_type full -file $out/critical_path.rpt
report_utilization -file $out/utilization.rpt
