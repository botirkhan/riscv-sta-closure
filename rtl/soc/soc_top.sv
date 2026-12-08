`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// soc_top.sv - RV32I core + unified RAM + UART + CLINT timer + test finisher
//
// The memory map copies the parts of QEMU's `virt` machine the firmware
// uses, so the same ELF boots on QEMU and on this SoC:
//
//   0x0010_0000  test finisher  write 0x5555 = pass, 0x3333 | code<<16 = fail
//                               (sifive_test on QEMU)
//   0x0200_4000  mtimecmp lo/hi  (CLINT)
//   0x0200_BFF8  mtime    lo/hi  (counts every PRESCALE_T clocks, read-only)
//   0x1000_0000  16550 UART      (transmit subset)
//   0x8000_0000  RAM             reset PC, code + data + stack
// -----------------------------------------------------------------------------
import riscv_pkg::*;
module soc_top
#(
  parameter int    RAM_WORDS  = 2048,         // 8 KB
  parameter string RAM_INIT   = "",
  parameter int    UART_PRESCALE = 1,
  parameter int    PRESCALE_T = 1
) (
  input  logic        clk,
  input  logic        rst,
  output logic        uart_tx,

  // simulation / board status
  output logic        finish_valid,
  output logic [31:0] finish_code,
  output logic        uart_tx_start,
  output logic [31:0] dbg_pc,
  output logic [31:0] cnt_cycles,
  output logic [31:0] cnt_instret,
  output logic [31:0] cnt_stalls,
  output logic [31:0] cnt_flushes,
  output logic [31:0] cnt_traps,
  output logic [31:0] cnt_irqs
);

  localparam logic ce = 1'b1;

  logic [31:0] imem_addr, imem_rdata;
  logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;
  logic [3:0]  dmem_be;
  logic        dmem_we;
  logic        irq_timer;

  logic [31:0] dbg_reg_data_unused;
  pipe_state_t dbg_state_unused;
  logic        halted_unused;

  riscv_core #(.RESET_PC(32'h8000_0000)) u_core (
    .clk, .rst, .ce,
    .imem_addr, .imem_rdata,
    .dmem_addr, .dmem_we, .dmem_be, .dmem_wdata, .dmem_rdata,
    .irq_timer,
    .dbg_reg_addr (5'd0),
    .dbg_reg_data (dbg_reg_data_unused),
    .dbg_pc,
    .dbg_state    (dbg_state_unused),
    .halted       (halted_unused),
    .cnt_cycles, .cnt_instret, .cnt_stalls, .cnt_flushes,
    .cnt_traps, .cnt_irqs
  );

  // ----------------------------------------------------------- address decode
  logic sel_ram, sel_uart, sel_clint, sel_fin;
  assign sel_ram   = (dmem_addr[31:28] == 4'h8);
  assign sel_uart  = (dmem_addr[31:12] == 20'h1000_0);
  assign sel_clint = (dmem_addr[31:16] == 16'h0200);
  assign sel_fin   = (dmem_addr[31:12] == 20'h0010_0);

  // ----------------------------------------------------------- RAM
  logic [31:0] ram_rdata;
  ram_dp #(.WORDS(RAM_WORDS), .INIT_FILE(RAM_INIT)) u_ram (
    .clk, .ce,
    .i_addr  (imem_addr),
    .i_rdata (imem_rdata),
    .d_addr  (dmem_addr),
    .d_we    (dmem_we && sel_ram),
    .d_be    (dmem_be),
    .d_wdata (dmem_wdata),
    .d_rdata (ram_rdata)
  );

  // ----------------------------------------------------------- UART
  // Byte registers: the core puts byte N of a word on lanes N, so pick the
  // enabled lane for writes and return the read byte on its own lane.
  logic [2:0] uart_off;
  logic [7:0] uart_wbyte, uart_rbyte;
  always_comb begin
    uart_off   = {dmem_addr[2], 2'b00};
    uart_wbyte = dmem_wdata[7:0];
    for (int b = 3; b >= 0; b--)
      if (dmem_be[b]) begin
        uart_off   = {dmem_addr[2], b[1:0]};
        uart_wbyte = dmem_wdata[8*b +: 8];
      end
  end

  logic [2:0] uart_roff;
  assign uart_roff = {dmem_addr[2], dmem_addr[1:0]};

  uart16550_tx #(.PRESCALE(UART_PRESCALE)) u_uart (
    .clk, .rst, .ce,
    .sel      (sel_uart),
    .reg_off  (dmem_we ? uart_off : uart_roff),
    .we       (dmem_we),
    .wdata    (uart_wbyte),
    .rdata    (uart_rbyte),
    .tx       (uart_tx),
    .tx_start (uart_tx_start)
  );

  // ----------------------------------------------------------- CLINT
  // Shared with the ASIC wrapper (rtl/asic/sta_top.sv); mtime is read-only.
  logic [31:0] clint_rdata;
  clint #(.PRESCALE_T(PRESCALE_T)) u_clint (
    .clk, .rst,
    .sel   (sel_clint),
    .we    (dmem_we),
    .be    (dmem_be),
    .addr  (dmem_addr[15:0]),
    .wdata (dmem_wdata),
    .rdata (clint_rdata),
    .irq   (irq_timer)
  );

  // ----------------------------------------------------------- finisher
  always_ff @(posedge clk) begin
    if (rst) begin
      finish_valid <= 1'b0;
      finish_code  <= '0;
    end else if (dmem_we && sel_fin && !finish_valid) begin
      finish_valid <= 1'b1;
      finish_code  <= dmem_wdata;
    end
  end

  // ----------------------------------------------------------- read mux
  always_comb begin
    if (sel_ram)        dmem_rdata = ram_rdata;
    else if (sel_uart)  dmem_rdata = {4{uart_rbyte}};   // byte on every lane
    else if (sel_clint) dmem_rdata = clint_rdata;
    else                dmem_rdata = 32'd0;
  end

endmodule
