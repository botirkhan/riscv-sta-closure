`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// hazard_unit.sv - pipeline-control FSM / hazard-detection sequencer
//
// Detects the hazards that forwarding cannot hide and drives the stall/flush
// controls of the PC and the four pipeline barriers.
//
//   Load-use : a load in EX whose rd is a real source of the instruction in
//              ID.  -> hold PC and IF/ID, inject a bubble into ID/EX (1 cycle).
//   Control  : a taken branch / JAL / JALR resolved in EX (predict-not-taken).
//              -> redirect PC, squash IF/ID and ID/EX (2-cycle penalty).
//   Halt     : ECALL / EBREAK in ID.  -> stop fetching, let older work drain,
//              then freeze the whole core once it retires.
//
// Outputs are Mealy (a hazard is acted on in the cycle it is detected); the
// registered state records what the last edge did (shown on the FPGA LEDs) and
// carries the DRAIN / HALT sequencing.
//
//              branch_taken                 load_use
//   +------------------------- S_RUN ---------------------------+
//   |                         ^  |  ^                            v
//   v                         |  |  |                     S_LOAD_STALL
// S_BRANCH_FLUSH -------------+  |  +----------------------------+
//                                | halt in ID
//                                v
//                             S_DRAIN --(halt in WB)--> S_HALT (until reset)
//
// (S_LOAD_STALL / S_BRANCH_FLUSH take the same transitions as S_RUN.)
// -----------------------------------------------------------------------------
import riscv_pkg::*;
module hazard_unit
(
  input  logic        clk,
  input  logic        rst,
  input  logic        ce,

  // ID stage
  input  logic        id_valid,
  input  logic [4:0]  id_rs1,
  input  logic [4:0]  id_rs2,
  input  logic        id_uses_rs1,
  input  logic        id_uses_rs2,
  input  logic        id_halt,

  // EX stage
  input  logic        ex_mem_read,
  input  logic [4:0]  ex_rd,
  input  logic        ex_redirect,     // taken branch / jump resolved in EX

  // WB stage
  input  logic        wb_halt,         // ECALL/EBREAK is retiring

  // controls
  output logic        pc_stall,
  output logic        ifid_stall,
  output logic        ifid_flush,
  output logic        idex_flush,
  output logic        freeze,          // hold every register (S_HALT)

  // status
  output logic        load_use,
  output pipe_state_t state
);

  pipe_state_t next_state;

  assign load_use = id_valid && ex_mem_read && (ex_rd != 5'd0) &&
                    ((id_uses_rs1 && id_rs1 == ex_rd) ||
                     (id_uses_rs2 && id_rs2 == ex_rd));

  always_comb begin
    pc_stall   = 1'b0;
    ifid_stall = 1'b0;
    ifid_flush = 1'b0;
    idex_flush = 1'b0;
    freeze     = 1'b0;
    next_state = state;

    case (state)
      S_RUN, S_LOAD_STALL, S_BRANCH_FLUSH: begin
        if (ex_redirect) begin
          // wrong-path instructions in IF/ID and ID/EX are discarded
          ifid_flush = 1'b1;
          idex_flush = 1'b1;
          next_state = S_BRANCH_FLUSH;
        end else if (load_use) begin
          // keep the consumer in ID for one more cycle, bubble into EX
          pc_stall   = 1'b1;
          ifid_stall = 1'b1;
          idex_flush = 1'b1;
          next_state = S_LOAD_STALL;
        end else if (id_valid && id_halt) begin
          // ECALL moves on to EX; stop fetching behind it
          pc_stall   = 1'b1;
          ifid_flush = 1'b1;
          next_state = S_DRAIN;
        end else begin
          next_state = S_RUN;
        end
      end

      S_DRAIN: begin
        pc_stall   = 1'b1;
        ifid_flush = 1'b1;
        if (wb_halt) next_state = S_HALT;
      end

      S_HALT: begin
        pc_stall   = 1'b1;
        freeze     = 1'b1;
      end

      default: next_state = S_RUN;
    endcase
  end

  always_ff @(posedge clk) begin
    if (rst)
      state <= S_RUN;
    else if (ce)
      state <= next_state;
  end

endmodule
