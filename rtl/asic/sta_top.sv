`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// sta_top.sv - synthesis / STA top for the RV32I core
//
// What gets timed:
//   * riscv_core (5-stage pipeline, CSRs, register file as flops)
//   * the CLINT timer (rtl/soc/clint.sv) and the data-read mux in front of it
//   * mem_clk: the core clock forwarded to the external memories (their write
//     ports are synchronous). The SDC declares it with create_generated_clock
//     on the output port and times the write-side outputs against it, so the
//     clock's own path out of the chip is part of the budget.
//
// What stays outside (modelled with set_input_delay / set_output_delay):
//   * instruction and data memory. Both are asynchronous-read, so the address
//     leaves the core and the read data comes back in the same cycle; the SDC
//     splits that cycle into a budget (see sdc/c1_io.sdc).
//   * UART and the test finisher (they sit behind dmem_* in soc_top).
//
// rst and ce enter through one input flop each: both fan out to ~2,000
// flops, so the external input delay should not have to share a cycle with
// that buffer tree. (soc_top ties ce high; the FPGA board debounces and
// synchronizes its single-step button before it reaches ce.)
//
// Debug / status ports are static observation ports for the FPGA board and
// the testbench, and are declared false paths in sdc/c2_exceptions.sdc.
// -----------------------------------------------------------------------------
import riscv_pkg::*;
module sta_top #(
  parameter int PRESCALE_T = 4
) (
  input  logic        clk,
  output logic        mem_clk,        // forwarded clock for the memories
  input  logic        rst,            // synchronous, active high
  input  logic        ce,

  output logic [31:0] imem_addr,
  input  logic [31:0] imem_rdata,

  output logic [31:0] dmem_addr,
  output logic        dmem_we,
  output logic [3:0]  dmem_be,
  output logic [31:0] dmem_wdata,
  input  logic [31:0] dmem_rdata,     // RAM / UART / finisher read data

  input  logic [4:0]  dbg_reg_addr,
  output logic [31:0] dbg_reg_data,
  output logic [31:0] dbg_pc,
  output logic [2:0]  dbg_state,
  output logic        halted,
  output logic [31:0] cnt_cycles,
  output logic [31:0] cnt_instret,
  output logic [31:0] cnt_stalls,
  output logic [31:0] cnt_flushes,
  output logic [31:0] cnt_traps,
  output logic [31:0] cnt_irqs
);

  // ------------------------------------------------------- forwarded clock
  assign mem_clk = clk;

  // ------------------------------------------------------- input registers
  logic rst_q, ce_q;
  always_ff @(posedge clk) begin
    rst_q <= rst;
    ce_q  <= ce;
  end

  // ------------------------------------------------------- core
  logic [31:0] core_rdata, clint_rdata;
  logic        irq_timer, sel_clint;
  pipe_state_t state;

  riscv_core #(.RESET_PC(32'h8000_0000)) u_core (
    .clk,
    .rst          (rst_q),
    .ce           (ce_q),
    .imem_addr, .imem_rdata,
    .dmem_addr, .dmem_we, .dmem_be, .dmem_wdata,
    .dmem_rdata   (core_rdata),
    .irq_timer,
    .dbg_reg_addr, .dbg_reg_data, .dbg_pc,
    .dbg_state    (state),
    .halted,
    .cnt_cycles, .cnt_instret, .cnt_stalls, .cnt_flushes,
    .cnt_traps, .cnt_irqs
  );

  assign dbg_state = state;

  // ------------------------------------------------------- CLINT
  assign sel_clint = (dmem_addr[31:16] == 16'h0200);

  clint #(.PRESCALE_T(PRESCALE_T)) u_clint (
    .clk,
    .rst   (rst_q),
    .sel   (sel_clint),
    .we    (dmem_we),
    .be    (dmem_be),
    .addr  (dmem_addr[15:0]),
    .wdata (dmem_wdata),
    .rdata (clint_rdata),
    .irq   (irq_timer)
  );

  assign core_rdata = sel_clint ? clint_rdata : dmem_rdata;

endmodule
