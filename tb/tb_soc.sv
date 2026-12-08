`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// tb_soc.sv - boots a firmware image on soc_top and decodes the real UART pin
//
// plusargs: +HEX=<image.hex>  +FILL=<seed>  +UART_DIV=<n>  +MAXCYC=<n>
//           +UART_LOG=<file>
// The UART line is decoded by sampling the tx pin (8N1, bit time UART_DIV
// clocks, PRESCALE 1), so the driver, LSR polling and the serializer are all
// in the loop. The run ends at the test-finisher write; a cycle limit and a
// character limit stop runaway firmware. Inputs/outputs are sampled on the
// negedge so the bench behaves the same under Verilator --timing and xsim.
// -----------------------------------------------------------------------------
module tb_soc;

  logic clk = 1'b0;
  logic rst = 1'b1;
  always #5 clk = ~clk;

  logic        uart_tx, finish_valid, uart_tx_start;
  logic [31:0] finish_code, dbg_pc;
  logic [31:0] cnt_cycles, cnt_instret, cnt_stalls, cnt_flushes, cnt_traps, cnt_irqs;

  soc_top #(.RAM_WORDS(2048), .UART_PRESCALE(1), .PRESCALE_T(1)) dut (
    .clk, .rst, .uart_tx,
    .finish_valid, .finish_code, .uart_tx_start, .dbg_pc,
    .cnt_cycles, .cnt_instret, .cnt_stalls, .cnt_flushes, .cnt_traps, .cnt_irqs
  );

  int unsigned uart_div, maxcyc, cyc, nchars, nframe_err;
  string       log_name;
  int          fd;

  // ---------------------------------------------------------- UART receiver
  int unsigned rx_cnt, rx_bit;
  logic [7:0]  rx_byte;
  logic        rx_busy;

  initial begin
    if (!$value$plusargs("UART_DIV=%d", uart_div)) uart_div = 8;
    if (!$value$plusargs("MAXCYC=%d", maxcyc))     maxcyc   = 5_000_000;
    if (!$value$plusargs("UART_LOG=%s", log_name)) log_name = "uart.log";
    fd = $fopen(log_name, "w");
    rx_busy = 1'b0; rx_cnt = 0; rx_bit = 0; rx_byte = '0;
    cyc = 0; nchars = 0; nframe_err = 0;
    repeat (5) @(negedge clk);
    rst = 1'b0;
  end

  always @(negedge clk) begin
    if (!rst) begin
      if (!rx_busy) begin
        if (uart_tx == 1'b0) begin           // start bit edge
          rx_busy = 1'b1;
          rx_cnt  = 0;
          rx_bit  = 0;
        end
      end else begin
        rx_cnt = rx_cnt + 1;
        // sample in the middle of each bit: start bit at div/2, data bits at
        // div/2 + k*div, stop bit at div/2 + 9*div
        if (rx_cnt == (uart_div / 2) + rx_bit * uart_div) begin
          if (rx_bit == 0) begin
            if (uart_tx != 1'b0) begin rx_busy = 1'b0; nframe_err++; end
          end else if (rx_bit <= 8) begin
            rx_byte[rx_bit-1] = uart_tx;
          end else begin
            if (uart_tx != 1'b1) nframe_err++;
            $fwrite(fd, "%c", rx_byte);
            nchars++;
            rx_busy = 1'b0;
          end
          rx_bit = rx_bit + 1;
        end
      end
    end
  end

  // ---------------------------------------------------------- run control
  task automatic finish_run(input string status);
    // let the UART drain the last characters before closing the log
    repeat (12 * uart_div + 4) @(negedge clk);
    $fclose(fd);
    $display("TBSTAT status=%s code=0x%08h cycles=%0d instret=%0d stalls=%0d flushes=%0d traps=%0d irqs=%0d chars=%0d frame_err=%0d",
             status, finish_code, cnt_cycles, cnt_instret, cnt_stalls, cnt_flushes,
             cnt_traps, cnt_irqs, nchars, nframe_err);
    $finish;
  endtask

  always @(negedge clk) begin
    if (!rst) begin
      cyc++;
      if (finish_valid) begin
        if (finish_code == 32'h0000_5555) finish_run("PASS");
        else                              finish_run("FAIL");
      end else if (cyc >= maxcyc) begin
        finish_run("TIMEOUT");
      end else if (nchars > 20000) begin
        finish_run("RUNAWAY");
      end
    end
  end

endmodule
