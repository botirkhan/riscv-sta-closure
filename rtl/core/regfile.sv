`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// regfile.sv
// 32 x 32-bit register file, x0 hard-wired to zero.
//   * 2 asynchronous read ports for the ID stage
//   * 1 asynchronous debug read port (FPGA display / testbench)
//   * 1 synchronous write port driven by WB
// A write and a read of the same register in the same cycle returns the new
// value (internal WB -> ID bypass), so the pipeline needs no third forwarding
// path.
// -----------------------------------------------------------------------------
module regfile (
  input  logic        clk,
  input  logic        ce,
  input  logic        we,
  input  logic [4:0]  waddr,
  input  logic [31:0] wdata,
  input  logic [4:0]  raddr1,
  input  logic [4:0]  raddr2,
  output logic [31:0] rdata1,
  output logic [31:0] rdata2,
  input  logic [4:0]  dbg_addr,
  output logic [31:0] dbg_data
);

  logic [31:0] regs [0:31];

  initial begin
    for (int i = 0; i < 32; i++) regs[i] = '0;
  end

  always_ff @(posedge clk) begin
    if (ce && we && waddr != 5'd0)
      regs[waddr] <= wdata;
  end

  wire wr_active = we && (waddr != 5'd0);

  assign rdata1   = (raddr1 == 5'd0) ? 32'd0 :
                    (wr_active && waddr == raddr1) ? wdata : regs[raddr1];
  assign rdata2   = (raddr2 == 5'd0) ? 32'd0 :
                    (wr_active && waddr == raddr2) ? wdata : regs[raddr2];
  assign dbg_data = (dbg_addr == 5'd0) ? 32'd0 : regs[dbg_addr];

endmodule
