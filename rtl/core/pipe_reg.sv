`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// pipe_reg.sv
// Generic synchronous pipeline barrier used between every pair of stages.
//   rst   : synchronous reset to all-zeros (an all-zero payload is a bubble)
//   ce    : global clock enable (single-step / slow-run on the FPGA)
//   flush : load a bubble (takes priority over stall)
//   stall : hold the current contents
//
// FLUSH_MASK (STA study, fix R2): only the bits set in the mask are cleared by
// flush. The default (all ones) is the original behaviour. Clearing just the
// valid + control bits is enough to make a bubble, and it takes the flush net
// off the ~200 data flops of ID/EX, which sat at the end of the critical path.
// -----------------------------------------------------------------------------
module pipe_reg #(
  parameter int           W          = 32,
  parameter logic [W-1:0] FLUSH_MASK = '1
) (
  input  logic         clk,
  input  logic         rst,
  input  logic         ce,
  input  logic         stall,
  input  logic         flush,
  input  logic [W-1:0] d,
  output logic [W-1:0] q
);

  logic [W-1:0] nxt;

  always_comb begin
    nxt = stall ? q : d;
    if (flush)
      nxt = nxt & ~FLUSH_MASK;
  end

  always_ff @(posedge clk) begin
    if (rst)
      q <= '0;
    else if (ce)
      q <= nxt;
  end

endmodule
