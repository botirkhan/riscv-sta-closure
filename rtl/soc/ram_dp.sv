`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// ram_dp.sv - unified code/data RAM: one fetch port + one load/store port
//
// Both ports read asynchronously (distributed RAM on 7-series); the data port
// writes synchronously with byte enables. Firmware is loaded at 0x8000_0000.
//
// Simulation (not synthesis):
//   +FILL=<seed>  fill every word with a pseudo-random pattern before the
//                 image is loaded, the way SRAM powers up, so firmware that
//                 forgets to clear .bss is caught
//   +HEX=<file>   $readmemh image, one 32-bit word per line
// Synthesis: INIT_FILE is the image baked into the bitstream.
// -----------------------------------------------------------------------------
module ram_dp #(
  parameter int    WORDS     = 2048,
  parameter string INIT_FILE = ""
) (
  input  logic        clk,
  input  logic        ce,
  // fetch port
  input  logic [31:0] i_addr,
  output logic [31:0] i_rdata,
  // data port
  input  logic [31:0] d_addr,
  input  logic        d_we,
  input  logic [3:0]  d_be,
  input  logic [31:0] d_wdata,
  output logic [31:0] d_rdata
);

  localparam int AW = $clog2(WORDS);

  logic [31:0] mem [0:WORDS-1];

`ifdef SYNTHESIS
  initial begin
    if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
  end
`else
  initial begin : load
    string       hex;
    int unsigned seed, x;
    seed = 0;
    if (!$value$plusargs("FILL=%d", seed)) seed = 0;
    x = seed * 32'h9E37_79B9 + 32'h1234_5677;
    for (int i = 0; i < WORDS; i++) begin
      x      = x ^ (x << 13);
      x      = x ^ (x >> 17);
      x      = x ^ (x << 5);
      mem[i] = (seed == 0) ? 32'd0 : x;
    end
    if ($value$plusargs("HEX=%s", hex)) $readmemh(hex, mem);
    else if (INIT_FILE != "")          $readmemh(INIT_FILE, mem);
  end
`endif

  assign i_rdata = mem[i_addr[AW+1:2]];
  assign d_rdata = mem[d_addr[AW+1:2]];

  always_ff @(posedge clk) begin
    if (ce && d_we) begin
      for (int b = 0; b < 4; b++)
        if (d_be[b]) mem[d_addr[AW+1:2]][8*b +: 8] <= d_wdata[8*b +: 8];
    end
  end

endmodule
