`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// forwarding_unit.sv
// Selects the freshest value for each EX-stage source operand.
//   EX/MEM has priority over MEM/WB (it holds the younger producer).
//   x0 is never forwarded.
// A load in EX/MEM is never forwarded from here: its data does not exist yet,
// and the hazard unit guarantees a one-cycle bubble so the value arrives via
// MEM/WB instead.  The WB -> ID case is handled inside the register file.
// -----------------------------------------------------------------------------
import riscv_pkg::*;
module forwarding_unit
(
  input  logic [4:0] ex_rs1,
  input  logic [4:0] ex_rs2,
  input  logic       exmem_reg_write,
  input  logic [4:0] exmem_rd,
  input  logic       memwb_reg_write,
  input  logic [4:0] memwb_rd,
  output fwd_sel_t   fwd_a,
  output fwd_sel_t   fwd_b
);

  logic exmem_ok, memwb_ok;

  assign exmem_ok = exmem_reg_write && (exmem_rd != 5'd0);
  assign memwb_ok = memwb_reg_write && (memwb_rd != 5'd0);

  always_comb begin
    if (exmem_ok && exmem_rd == ex_rs1)      fwd_a = FWD_EXMEM;
    else if (memwb_ok && memwb_rd == ex_rs1) fwd_a = FWD_MEMWB;
    else                                     fwd_a = FWD_NONE;

    if (exmem_ok && exmem_rd == ex_rs2)      fwd_b = FWD_EXMEM;
    else if (memwb_ok && memwb_rd == ex_rs2) fwd_b = FWD_MEMWB;
    else                                     fwd_b = FWD_NONE;
  end

endmodule
