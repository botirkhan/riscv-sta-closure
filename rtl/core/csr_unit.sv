`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// csr_unit.sv - Zicsr + machine-mode trap logic for the 5-stage RV32I core
//
// Everything happens in EX. When an instruction is in EX, every older
// instruction is already in MEM/WB and none of those can fault, so a trap
// taken in EX is precise: the EX instruction is squashed, IF/ID and ID/EX are
// flushed (same path as a taken branch) and the PC jumps to mtvec.
//
//   Exceptions : illegal instruction (2), EBREAK (3), ECALL from M-mode (11)
//                (unknown CSR, or a write to a read-only CSR, is illegal)
//   Interrupt  : machine timer (cause 0x8000_0007), taken when
//                mstatus.MIE && mie.MTIE && mip.MTIP and EX holds a valid
//                instruction; that instruction is squashed and mepc = its PC.
//   MRET       : PC <- mepc, MIE <- MPIE, MPIE <- 1.
//
// Implemented CSRs (direct-mode mtvec only, M-mode only):
//   mstatus misa mie mtvec mscratch mepc mcause mtval mip
//   mcycle(h) minstret(h)  cycle(h) instret(h) (read-only shadows)
//   mvendorid marchid mimpid mhartid (read as 0)
//
// Mutants for the regression (exactly one may be defined):
//   BUG_MEPC_NEXT   - exceptions save PC+4 instead of the faulting PC
//   BUG_MRET_NO_MIE - MRET does not restore MIE from MPIE
//   BUG_CSRRC_SET   - CSRRC/CSRRCI set bits instead of clearing them
// -----------------------------------------------------------------------------
import riscv_pkg::*;
module csr_unit
(
  input  logic        clk,
  input  logic        rst,
  input  logic        ce,

  // instruction in EX
  input  logic        ex_valid,
  input  ctrl_t       ex_ctrl,
  input  logic [31:0] ex_pc,
  input  logic [31:0] ex_instr,
  input  logic [31:0] ex_rs1_val,     // forwarded rs1

  input  logic        irq_timer,      // level, from the CLINT comparator
  input  logic        retire,         // one instruction retires this cycle

  output logic [31:0] csr_rdata,      // old CSR value -> rd
  output logic        trap,           // take a trap now (squash EX)
  output logic        trap_irq,       // ...and it is the timer interrupt
  output logic        mret_take,
  output logic [31:0] redirect_pc,    // mtvec on trap, mepc on MRET

  output logic [31:0] cnt_traps,
  output logic [31:0] cnt_irqs
);

  // ------------------------------------------------------------ CSR storage
  logic        mstatus_mie, mstatus_mpie;
  logic        mie_mtie;
  logic [31:0] mtvec, mscratch, mepc, mcause, mtval;
  logic [63:0] mcycle, minstret;

  // ------------------------------------------------------------ decode
  logic [11:0] addr;
  logic [2:0]  f3;
  logic [4:0]  zimm;
  logic [31:0] src, rdata, wdata;
  logic        known, wr_en, ro_write;

  assign addr = ex_instr[31:20];
  assign f3   = ex_instr[14:12];
  assign zimm = ex_instr[19:15];
  assign src  = f3[2] ? {27'd0, zimm} : ex_rs1_val;

  // CSRRW(I) always writes; CSRRS/CSRRC(I) write only when rs1/zimm != 0
  assign wr_en    = ex_ctrl.csr && (f3[1:0] == 2'b01 || zimm != 5'd0);
  assign ro_write = wr_en && (addr[11:10] == 2'b11);

  always_comb begin
    known = 1'b1;
    rdata = 32'd0;
    unique case (addr)
      12'h300: rdata = {19'd0, 2'b11, 3'd0, mstatus_mpie, 3'd0, mstatus_mie, 3'd0};
      12'h301: rdata = 32'h4000_0100;                    // misa: RV32I
      12'h304: rdata = {24'd0, mie_mtie, 7'd0};
      12'h305: rdata = mtvec;
      12'h340: rdata = mscratch;
      12'h341: rdata = mepc;
      12'h342: rdata = mcause;
      12'h343: rdata = mtval;
      12'h344: rdata = {24'd0, irq_timer, 7'd0};         // mip.MTIP
      12'hB00, 12'hC00: rdata = mcycle[31:0];
      12'hB80, 12'hC80: rdata = mcycle[63:32];
      12'hB02, 12'hC02: rdata = minstret[31:0];
      12'hB82, 12'hC82: rdata = minstret[63:32];
      12'hF11, 12'hF12, 12'hF13, 12'hF14: rdata = 32'd0; // ids, hartid 0
      default: known = 1'b0;
    endcase
  end

  always_comb begin
    unique case (f3[1:0])
      2'b01:   wdata = src;                              // CSRRW
      2'b10:   wdata = rdata | src;                      // CSRRS
`ifdef BUG_CSRRC_SET
      default: wdata = rdata | src;
`else
      default: wdata = rdata & ~src;                     // CSRRC
`endif
    endcase
  end

  assign csr_rdata = rdata;

  // ------------------------------------------------------------ trap decision
  logic        exc_illegal, exc, take_irq;
  logic [31:0] cause, tval;

  assign exc_illegal = ex_ctrl.illegal || (ex_ctrl.csr && (!known || ro_write));
  assign exc         = ex_valid && (exc_illegal || ex_ctrl.ecall || ex_ctrl.ebreak);
  assign take_irq    = ex_valid && mstatus_mie && mie_mtie && irq_timer;
  assign trap        = take_irq || exc;
  assign trap_irq    = take_irq;
  assign mret_take   = ex_valid && ex_ctrl.mret && !trap;
  assign redirect_pc = trap ? {mtvec[31:2], 2'b00} : mepc;

  always_comb begin
    if (take_irq)            begin cause = 32'h8000_0007; tval = 32'd0;    end
    else if (exc_illegal)    begin cause = 32'd2;         tval = ex_instr; end
    else if (ex_ctrl.ebreak) begin cause = 32'd3;         tval = ex_pc;    end
    else                     begin cause = 32'd11;        tval = 32'd0;    end
  end

  // ------------------------------------------------------------ state update
  logic csr_write;
  assign csr_write = ex_valid && ex_ctrl.csr && wr_en && !trap;

  always_ff @(posedge clk) begin
    if (rst) begin
      mstatus_mie  <= 1'b0;
      mstatus_mpie <= 1'b0;
      mie_mtie     <= 1'b0;
      mtvec        <= '0;
      mscratch     <= '0;
      mepc         <= '0;
      mcause       <= '0;
      mtval        <= '0;
      mcycle       <= '0;
      minstret     <= '0;
      cnt_traps    <= '0;
      cnt_irqs     <= '0;
    end else if (ce) begin
      mcycle   <= mcycle + 64'd1;
      if (retire) minstret <= minstret + 64'd1;

      if (trap) begin
`ifdef BUG_MEPC_NEXT
        mepc       <= take_irq ? ex_pc : ex_pc + 32'd4;
`else
        mepc       <= ex_pc;
`endif
        mcause       <= cause;
        mtval        <= tval;
        mstatus_mpie <= mstatus_mie;
        mstatus_mie  <= 1'b0;
        cnt_traps    <= cnt_traps + 32'd1;
        if (take_irq) cnt_irqs <= cnt_irqs + 32'd1;
      end else if (mret_take) begin
`ifndef BUG_MRET_NO_MIE
        mstatus_mie  <= mstatus_mpie;
`endif
        mstatus_mpie <= 1'b1;
      end else if (csr_write) begin
        unique case (addr)
          12'h300: begin mstatus_mie <= wdata[3]; mstatus_mpie <= wdata[7]; end
          12'h304: mie_mtie <= wdata[7];
          12'h305: mtvec    <= {wdata[31:2], 2'b00};
          12'h340: mscratch <= wdata;
          12'h341: mepc     <= {wdata[31:2], 2'b00};
          12'h342: mcause   <= wdata;
          12'h343: mtval    <= wdata;
          12'hB00: mcycle[31:0]    <= wdata;
          12'hB80: mcycle[63:32]   <= wdata;
          12'hB02: minstret[31:0]  <= wdata;
          12'hB82: minstret[63:32] <= wdata;
          default: ;
        endcase
      end
    end
  end

endmodule
