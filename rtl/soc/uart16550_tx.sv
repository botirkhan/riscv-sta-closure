`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// uart16550_tx.sv - transmit-only subset of a 16550 UART (8N1)
//
// Same register offsets as the ns16550a that QEMU's `virt` machine has at
// 0x1000_0000, so one driver runs on both:
//   +0 THR (write, DLAB=0)   transmit holding register
//   +0 DLL / +1 DLM (DLAB=1) divisor latch
//   +3 LCR                   bit 7 = DLAB (other bits accepted, 8N1 fixed)
//   +5 LSR (read)            bit 5 THRE, bit 6 TEMT
// Bit time = PRESCALE * divisor clocks (a real 16550 uses 16 * divisor).
// There is no FIFO: a THR write while busy is dropped, so the driver must
// poll THRE, exactly like a 16450.
//
// Mutant: BUG_UART_THRE - LSR.THRE reads 1 even while a byte is shifting out
// -----------------------------------------------------------------------------
module uart16550_tx #(
  parameter int PRESCALE = 1
) (
  input  logic        clk,
  input  logic        rst,
  input  logic        ce,
  input  logic        sel,        // address decode hit
  input  logic [2:0]  reg_off,    // byte offset 0..7
  input  logic        we,
  input  logic [7:0]  wdata,
  output logic [7:0]  rdata,      // byte at reg_off
  output logic        tx,
  output logic        tx_start    // pulses when a byte is accepted (TB stats)
);

  logic        dlab;
  logic [15:0] div;
  logic        busy;
  logic [9:0]  shreg;            // stop, data[7:0], start
  logic [3:0]  nbits;
  logic [31:0] cnt, bit_clks;

  assign bit_clks = PRESCALE * ((div == 16'd0) ? 32'd1 : {16'd0, div});

  always_ff @(posedge clk) begin
    tx_start <= 1'b0;
    if (rst) begin
      dlab  <= 1'b0;
      div   <= 16'd1;
      busy  <= 1'b0;
      shreg <= '1;
      nbits <= '0;
      cnt   <= '0;
      tx    <= 1'b1;
    end else if (ce) begin
      if (sel && we) begin
        unique case (reg_off)
          3'd0: if (dlab) div[7:0] <= wdata;
                else if (!busy) begin
                  shreg    <= {1'b1, wdata, 1'b0};
                  nbits    <= 4'd10;
                  cnt      <= '0;
                  busy     <= 1'b1;
                  tx_start <= 1'b1;
                end
          3'd1: if (dlab) div[15:8] <= wdata;
          3'd3: dlab <= wdata[7];
          default: ;
        endcase
      end
      if (busy) begin
        tx <= shreg[0];
        if (cnt == bit_clks - 1) begin
          cnt   <= '0;
          shreg <= {1'b1, shreg[9:1]};
          nbits <= nbits - 4'd1;
          if (nbits == 4'd1) busy <= 1'b0;
        end else begin
          cnt <= cnt + 32'd1;
        end
      end else begin
        tx <= 1'b1;
      end
    end
  end

  logic thre;
`ifdef BUG_UART_THRE
  assign thre = 1'b1;
`else
  assign thre = !busy;
`endif

  always_comb begin
    unique case (reg_off)
      3'd0:    rdata = dlab ? div[7:0]  : 8'd0;
      3'd1:    rdata = dlab ? div[15:8] : 8'd0;
      3'd3:    rdata = {dlab, 7'b000_0011};
      3'd5:    rdata = {1'b0, thre, thre, 5'd0};
      default: rdata = 8'd0;
    endcase
  end

endmodule
