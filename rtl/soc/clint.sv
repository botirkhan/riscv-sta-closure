`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// clint.sv - machine timer (the CLINT subset the firmware uses)
//
//   0x0200_4000 / 4004  mtimecmp lo / hi   (read / write)
//   0x0200_BFF8 / BFFC  mtime    lo / hi   (read only here)
//
// mtime advances by one every PRESCALE_T clocks. It is read-only in this
// version (the firmware never writes it), so the 64-bit register only ever
// changes on a prescaler tick. With PRESCALE_T >= 2 the mtime -> mtime
// incrementer is therefore an enable-based multicycle path of PRESCALE_T
// cycles, which sdc/c2_exceptions.sdc declares.
//
// The interrupt is the same combinational compare soc_top always had, so the
// firmware sees no timing change.
// -----------------------------------------------------------------------------
module clint #(
  parameter int PRESCALE_T = 1
) (
  input  logic        clk,
  input  logic        rst,
  input  logic        sel,
  input  logic        we,
  input  logic [3:0]  be,
  input  logic [15:0] addr,
  input  logic [31:0] wdata,
  output logic [31:0] rdata,
  output logic        irq
);

  logic [63:0] mtime, mtimecmp;
  logic [31:0] pre_cnt;
  logic        tick;

  assign tick = (pre_cnt == PRESCALE_T - 1);

  always_ff @(posedge clk) begin
    if (rst) begin
      pre_cnt <= '0;
      mtime   <= '0;
    end else begin
      pre_cnt <= tick ? 32'd0 : pre_cnt + 32'd1;
      if (tick)
        mtime <= mtime + 64'd1;
    end
  end

  always_ff @(posedge clk) begin
    if (rst)
      mtimecmp <= '1;
    else if (sel && we && be == 4'b1111) begin
      if (addr == 16'h4000) mtimecmp[31:0]  <= wdata;
      if (addr == 16'h4004) mtimecmp[63:32] <= wdata;
    end
  end

  assign irq = (mtime >= mtimecmp);

  always_comb begin
    unique case (addr)
      16'h4000: rdata = mtimecmp[31:0];
      16'h4004: rdata = mtimecmp[63:32];
      16'hBFF8: rdata = mtime[31:0];
      16'hBFFC: rdata = mtime[63:32];
      default:  rdata = 32'd0;
    endcase
  end

endmodule
