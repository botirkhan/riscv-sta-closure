`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// riscv_core.sv - 5-stage pipelined RV32I core
//
//   IF  -> [IF/ID] -> ID -> [ID/EX] -> EX -> [EX/MEM] -> MEM -> [MEM/WB] -> WB
//
//   * Full forwarding EX/MEM -> EX and MEM/WB -> EX, plus WB -> ID through the
//     register file's write-through read.
//   * Load-use hazards cost one bubble (hazard_unit).
//   * Branches/jumps resolve in EX, static predict-not-taken, 2-cycle penalty.
//   * Zicsr + machine-mode traps (csr_unit.sv): ECALL, EBREAK, illegal
//     instruction and the machine timer interrupt trap to mtvec from EX;
//     MRET returns to mepc. (The original core halted on ECALL/EBREAK.)
//   * Memories live outside the core (soc_top.sv). Both ports are
//     asynchronous-read, so fetch and load/store see one unified RAM.
//
// Timing options (STA study, see docs/qor.md). Both are cycle-exact:
//   OPT_FWD_ID       - R1: the forwarding selects are computed in ID against
//                      the instructions that will sit in EX/MEM and MEM/WB
//                      next cycle, and registered in ID/EX. The 5-bit compares
//                      leave the EX path (forward mux -> branch compare ->
//                      redirect).
//   OPT_NARROW_FLUSH - R2: a redirect clears only valid + ctrl of ID/EX and
//                      valid of IF/ID instead of every payload bit.
//   OPT_FAST_LOAD    - R3: load alignment picks the byte / halfword lane with
//                      a 4:1 / 2:1 mux and takes the sign bit straight from
//                      that lane, instead of a 32-bit shift followed by sign
//                      extension; the MEM/WB writeback mux is folded in. This
//                      is the read-data return path from the data memory.
//
// Mutants (regression only):
//   BUG_FWDID_OLD_STAGE  - R1 compares against the wrong pipeline stages
//   BUG_FLUSH_VALID_ONLY - R2 leaves ID/EX ctrl live in a flushed bubble
//   BUG_FASTLOAD_LANE    - R3 picks byte lane 3-offset instead of offset
//   BUG_IRQ_NO_SQUASH - the instruction interrupted in EX still commits, so
//                       it runs twice once MRET returns to mepc
//   BUG_SB_LANE       - SB always writes byte lane 0
// -----------------------------------------------------------------------------
import riscv_pkg::*;
module riscv_core
#(
  parameter logic [31:0] RESET_PC = 32'h0000_0000
) (
  input  logic        clk,
  input  logic        rst,
  input  logic        ce,            // clock enable: 1 = run, pulse = single step

  // instruction memory (asynchronous read)
  output logic [31:0] imem_addr,
  input  logic [31:0] imem_rdata,

  // data memory (asynchronous read, synchronous write)
  output logic [31:0] dmem_addr,
  output logic        dmem_we,
  output logic [3:0]  dmem_be,
  output logic [31:0] dmem_wdata,
  input  logic [31:0] dmem_rdata,

  // machine timer interrupt (level)
  input  logic        irq_timer,

  // debug / status
  input  logic [4:0]  dbg_reg_addr,
  output logic [31:0] dbg_reg_data,
  output logic [31:0] dbg_pc,
  output pipe_state_t dbg_state,
  output logic        halted,
  output logic [31:0] cnt_cycles,
  output logic [31:0] cnt_instret,
  output logic [31:0] cnt_stalls,
  output logic [31:0] cnt_flushes,
  output logic [31:0] cnt_traps,
  output logic [31:0] cnt_irqs
);

  // ===========================================================================
  // Pipeline registers
  // ===========================================================================
  if_id_t  if_id_d,  if_id_q;
  id_ex_t  id_ex_d,  id_ex_q;
  ex_mem_t ex_mem_d, ex_mem_q;
  mem_wb_t mem_wb_d, mem_wb_q;

  // hazard / control
  logic        pc_stall, ifid_stall, ifid_flush, idex_flush, freeze, load_use;
  pipe_state_t state;

  // EX-stage redirect
  logic        ex_redirect;
  logic [31:0] ex_target;

  // ===========================================================================
  // IF - instruction fetch
  // ===========================================================================
  logic [31:0] pc_q, pc_next;

  assign pc_next = ex_redirect ? ex_target : (pc_q + 32'd4);

  always_ff @(posedge clk) begin
    if (rst)
      pc_q <= RESET_PC;
    else if (ce && !pc_stall)
      pc_q <= pc_next;
  end

  assign imem_addr = pc_q;

  always_comb begin
    if_id_d       = '0;
    if_id_d.valid = 1'b1;
    if_id_d.pc    = pc_q;
    if_id_d.instr = imem_rdata;
  end

`ifdef OPT_NARROW_FLUSH
  localparam logic [$bits(if_id_t)-1:0] IFID_FLUSH_MASK =
    {1'b1, {($bits(if_id_t)-1){1'b0}}};
`ifdef BUG_FLUSH_VALID_ONLY
  localparam logic [$bits(id_ex_t)-1:0] IDEX_FLUSH_MASK =     // mutant
    {1'b1, {($bits(id_ex_t)-1){1'b0}}};
`else
  localparam logic [$bits(id_ex_t)-1:0] IDEX_FLUSH_MASK =
    {1'b1, {$bits(ctrl_t){1'b1}}, {($bits(id_ex_t)-1-$bits(ctrl_t)){1'b0}}};
`endif
`else
  localparam logic [$bits(if_id_t)-1:0] IFID_FLUSH_MASK = '1;
  localparam logic [$bits(id_ex_t)-1:0] IDEX_FLUSH_MASK = '1;
`endif

  pipe_reg #(.W($bits(if_id_t)), .FLUSH_MASK(IFID_FLUSH_MASK)) u_if_id (
    .clk, .rst, .ce,
    .stall (ifid_stall | freeze),
    .flush (ifid_flush),
    .d     (if_id_d),
    .q     (if_id_q)
  );

  // ===========================================================================
  // ID - decode, register read, immediate generation
  // ===========================================================================
  logic [31:0] id_instr;
  logic [4:0]  id_rs1, id_rs2, id_rd;
  ctrl_t       id_ctrl_raw, id_ctrl;
  imm_type_t   id_imm_type;
  logic        id_uses_rs1, id_uses_rs2;
  logic [31:0] id_imm, id_rs1_data, id_rs2_data;

  // WB-stage signals used by the register file
  logic        wb_we;
  logic [31:0] wb_data;

  assign id_instr = if_id_q.instr;
  assign id_rs1   = id_instr[19:15];
  assign id_rs2   = id_instr[24:20];
  assign id_rd    = id_instr[11:7];

  control_unit u_control (
    .instr    (id_instr),
    .ctrl     (id_ctrl_raw),
    .imm_type (id_imm_type),
    .uses_rs1 (id_uses_rs1),
    .uses_rs2 (id_uses_rs2)
  );

  assign id_ctrl = if_id_q.valid ? id_ctrl_raw : '0;

  imm_gen u_imm_gen (
    .instr    (id_instr),
    .imm_type (id_imm_type),
    .imm      (id_imm)
  );

  regfile u_regfile (
    .clk,
    .ce,
    .we       (wb_we),
    .waddr    (mem_wb_q.rd),
    .wdata    (wb_data),
    .raddr1   (id_rs1),
    .raddr2   (id_rs2),
    .rdata1   (id_rs1_data),
    .rdata2   (id_rs2_data),
    .dbg_addr (dbg_reg_addr),
    .dbg_data (dbg_reg_data)
  );

`ifdef OPT_FWD_ID
  // Next cycle this instruction is in EX, today's EX instruction is in EX/MEM
  // and today's EX/MEM instruction is in MEM/WB. If ID/EX does not load this
  // cycle (load-use bubble, freeze) the selects are recomputed next cycle.
  // A trapped EX instruction never writes, but a trap also flushes ID, so its
  // select is never used.
  fwd_sel_t id_fwd_a, id_fwd_b;

  forwarding_unit u_forward_id (
    .ex_rs1          (id_uses_rs1 ? id_rs1 : 5'd0),
    .ex_rs2          (id_uses_rs2 ? id_rs2 : 5'd0),
`ifdef BUG_FWDID_OLD_STAGE
    .exmem_reg_write (ex_mem_q.ctrl.reg_write),    // mutant: today's stages
    .exmem_rd        (ex_mem_q.rd),
    .memwb_reg_write (mem_wb_q.ctrl.reg_write),
    .memwb_rd        (mem_wb_q.rd),
`else
    .exmem_reg_write (id_ex_q.ctrl.reg_write),
    .exmem_rd        (id_ex_q.rd),
    .memwb_reg_write (ex_mem_q.ctrl.reg_write),
    .memwb_rd        (ex_mem_q.rd),
`endif
    .fwd_a           (id_fwd_a),
    .fwd_b           (id_fwd_b)
  );
`endif

  always_comb begin
    id_ex_d          = '0;
    id_ex_d.valid    = if_id_q.valid;
    id_ex_d.ctrl     = id_ctrl;
    id_ex_d.pc       = if_id_q.pc;
    id_ex_d.rs1_data = id_rs1_data;
    id_ex_d.rs2_data = id_rs2_data;
    id_ex_d.imm      = id_imm;
    id_ex_d.rs1      = id_uses_rs1 ? id_rs1 : 5'd0;   // x0 => never forwarded
    id_ex_d.rs2      = id_uses_rs2 ? id_rs2 : 5'd0;
    id_ex_d.rd       = id_ctrl.reg_write ? id_rd : 5'd0;
    id_ex_d.funct3   = id_instr[14:12];
    id_ex_d.instr    = id_instr;
`ifdef OPT_FWD_ID
    id_ex_d.fwd_a    = id_fwd_a;
    id_ex_d.fwd_b    = id_fwd_b;
`endif
  end

  pipe_reg #(.W($bits(id_ex_t)), .FLUSH_MASK(IDEX_FLUSH_MASK)) u_id_ex (
    .clk, .rst, .ce,
    .stall (freeze),
    .flush (idex_flush),
    .d     (id_ex_d),
    .q     (id_ex_q)
  );

  // ===========================================================================
  // EX - forwarding, ALU, branch resolution
  // ===========================================================================
  fwd_sel_t    fwd_a, fwd_b;
  logic [31:0] ex_rs1_val, ex_rs2_val, alu_a, alu_b, alu_y, ex_result;
  logic        br_cond;

`ifdef OPT_FWD_ID
  assign fwd_a = id_ex_q.fwd_a;
  assign fwd_b = id_ex_q.fwd_b;
`else
  forwarding_unit u_forward (
    .ex_rs1          (id_ex_q.rs1),
    .ex_rs2          (id_ex_q.rs2),
    .exmem_reg_write (ex_mem_q.ctrl.reg_write),
    .exmem_rd        (ex_mem_q.rd),
    .memwb_reg_write (mem_wb_q.ctrl.reg_write),
    .memwb_rd        (mem_wb_q.rd),
    .fwd_a           (fwd_a),
    .fwd_b           (fwd_b)
  );
`endif

  always_comb begin
    unique case (fwd_a)
      FWD_EXMEM: ex_rs1_val = ex_mem_q.result;
      FWD_MEMWB: ex_rs1_val = wb_data;
      default:   ex_rs1_val = id_ex_q.rs1_data;
    endcase
    unique case (fwd_b)
      FWD_EXMEM: ex_rs2_val = ex_mem_q.result;
      FWD_MEMWB: ex_rs2_val = wb_data;
      default:   ex_rs2_val = id_ex_q.rs2_data;
    endcase
  end

  always_comb begin
    unique case (id_ex_q.ctrl.alu_src_a)
      SRCA_PC:   alu_a = id_ex_q.pc;
      SRCA_ZERO: alu_a = 32'd0;
      default:   alu_a = ex_rs1_val;
    endcase
  end

  assign alu_b = id_ex_q.ctrl.alu_src_b ? id_ex_q.imm : ex_rs2_val;

  alu u_alu (
    .op (id_ex_q.ctrl.alu_op),
    .a  (alu_a),
    .b  (alu_b),
    .y  (alu_y)
  );

  branch_unit u_branch (
    .funct3 (id_ex_q.funct3),
    .a      (ex_rs1_val),
    .b      (ex_rs2_val),
    .taken  (br_cond)
  );

  // ---------------------------------------------------------- CSRs / traps
  logic        trap, trap_irq, mret_take, ex_squash, br_redirect;
  logic [31:0] csr_rdata, csr_redirect_pc;

  csr_unit u_csr (
    .clk, .rst, .ce,
    .ex_valid    (id_ex_q.valid),
    .ex_ctrl     (id_ex_q.ctrl),
    .ex_pc       (id_ex_q.pc),
    .ex_instr    (id_ex_q.instr),
    .ex_rs1_val  (ex_rs1_val),
    .irq_timer   (irq_timer),
    .retire      (mem_wb_q.valid),
    .csr_rdata   (csr_rdata),
    .trap        (trap),
    .trap_irq    (trap_irq),
    .mret_take   (mret_take),
    .redirect_pc (csr_redirect_pc),
    .cnt_traps   (cnt_traps),
    .cnt_irqs    (cnt_irqs)
  );

`ifdef BUG_IRQ_NO_SQUASH
  assign ex_squash   = trap && !trap_irq;
`else
  assign ex_squash   = trap;                 // trapped instruction never commits
`endif

  assign br_redirect = id_ex_q.valid &&
                       ((id_ex_q.ctrl.branch && br_cond) ||
                        id_ex_q.ctrl.jal || id_ex_q.ctrl.jalr);

  assign ex_redirect = br_redirect || trap || mret_take;

  assign ex_target   = (trap || mret_take) ? csr_redirect_pc :
                       id_ex_q.ctrl.jalr   ? {alu_y[31:1], 1'b0} :
                                             (id_ex_q.pc + id_ex_q.imm);

  assign ex_result   = id_ex_q.ctrl.link ? (id_ex_q.pc + 32'd4) :
                       id_ex_q.ctrl.csr  ? csr_rdata : alu_y;

  always_comb begin
    ex_mem_d            = '0;
    ex_mem_d.valid      = id_ex_q.valid && !ex_squash;
    ex_mem_d.ctrl       = ex_squash ? '0 : id_ex_q.ctrl;
    ex_mem_d.result     = ex_result;
    ex_mem_d.store_data = ex_rs2_val;
    ex_mem_d.rd         = id_ex_q.rd;
    ex_mem_d.funct3     = id_ex_q.funct3;
    ex_mem_d.pc         = id_ex_q.pc;
    ex_mem_d.instr      = id_ex_q.instr;
  end

  pipe_reg #(.W($bits(ex_mem_t))) u_ex_mem (
    .clk, .rst, .ce,
    .stall (freeze),
    .flush (1'b0),
    .d     (ex_mem_d),
    .q     (ex_mem_q)
  );

  // ===========================================================================
  // MEM - data memory access (byte / half / word, sign or zero extended)
  // ===========================================================================
  logic [1:0]  mem_off;
  logic [31:0] load_shifted, load_data;

  assign mem_off   = ex_mem_q.result[1:0];
  assign dmem_addr = ex_mem_q.result;
  assign dmem_we   = ex_mem_q.valid && ex_mem_q.ctrl.mem_write && !freeze;

  always_comb begin
    unique case (ex_mem_q.funct3[1:0])
      2'b00: begin                                         // SB
`ifdef BUG_SB_LANE
        dmem_be    = 4'b0001;                              // mutant: lane 0 only
`else
        dmem_be    = 4'b0001 << mem_off;
`endif
        dmem_wdata = {4{ex_mem_q.store_data[7:0]}};
      end
      2'b01: begin                                         // SH
        dmem_be    = mem_off[1] ? 4'b1100 : 4'b0011;
        dmem_wdata = {2{ex_mem_q.store_data[15:0]}};
      end
      default: begin                                       // SW
        dmem_be    = 4'b1111;
        dmem_wdata = ex_mem_q.store_data;
      end
    endcase
  end

`ifdef OPT_FAST_LOAD
  // R3: lane select first, sign from the selected lane, one AND-OR level for
  // the final value (load or ALU result).
  logic [7:0]  ld_byte;
  logic [15:0] ld_half;
  logic        ld_bsign, ld_hsign, is_lb, is_lh, is_lbu, is_lhu, is_lw, is_alu;
  logic [1:0]  lane;

`ifdef BUG_FASTLOAD_LANE
  assign lane = 2'd3 - mem_off;                            // mutant
`else
  assign lane = mem_off;
`endif

  always_comb begin
    unique case (lane)
      2'd0: ld_byte = dmem_rdata[7:0];
      2'd1: ld_byte = dmem_rdata[15:8];
      2'd2: ld_byte = dmem_rdata[23:16];
      default: ld_byte = dmem_rdata[31:24];
    endcase
    ld_half  = mem_off[1] ? dmem_rdata[31:16] : dmem_rdata[15:0];
    ld_bsign = ld_byte[7];
    ld_hsign = ld_half[15];
  end

  // decoded from registered EX/MEM fields: these settle early in the cycle
  assign is_alu = !ex_mem_q.ctrl.mem_to_reg;
  assign is_lb  = ex_mem_q.ctrl.mem_to_reg && ex_mem_q.funct3 == 3'b000;
  assign is_lh  = ex_mem_q.ctrl.mem_to_reg && ex_mem_q.funct3 == 3'b001;
  assign is_lbu = ex_mem_q.ctrl.mem_to_reg && ex_mem_q.funct3 == 3'b100;
  assign is_lhu = ex_mem_q.ctrl.mem_to_reg && ex_mem_q.funct3 == 3'b101;
  assign is_lw  = ex_mem_q.ctrl.mem_to_reg && !(is_lb || is_lh || is_lbu || is_lhu);

  logic [31:0] wb_value;
  always_comb begin
    wb_value = ({32{is_alu}} & ex_mem_q.result)
             | ({32{is_lw}}  & dmem_rdata);
    wb_value[7:0]   = wb_value[7:0]   | ({8{is_lb | is_lbu}}  & ld_byte)
                                      | ({8{is_lh | is_lhu}}  & ld_half[7:0]);
    wb_value[15:8]  = wb_value[15:8]  | ({8{is_lb}}           & {8{ld_bsign}})
                                      | ({8{is_lh | is_lhu}}  & ld_half[15:8]);
    wb_value[31:16] = wb_value[31:16] | ({16{is_lb}}          & {16{ld_bsign}})
                                      | ({16{is_lh}}          & {16{ld_hsign}});
  end

  assign load_shifted = '0;   // unused in this configuration
  assign load_data    = wb_value;
`else
  assign load_shifted = dmem_rdata >> {mem_off, 3'b000};

  always_comb begin
    unique case (ex_mem_q.funct3)
      3'b000:  load_data = {{24{load_shifted[7]}},  load_shifted[7:0]};   // LB
      3'b001:  load_data = {{16{load_shifted[15]}}, load_shifted[15:0]};  // LH
      3'b100:  load_data = {24'd0, load_shifted[7:0]};                    // LBU
      3'b101:  load_data = {16'd0, load_shifted[15:0]};                   // LHU
      default: load_data = dmem_rdata;                                    // LW
    endcase
  end

`endif

  always_comb begin
    mem_wb_d         = '0;
    mem_wb_d.valid   = ex_mem_q.valid;
    mem_wb_d.ctrl    = ex_mem_q.ctrl;
`ifdef OPT_FAST_LOAD
    mem_wb_d.wb_data = load_data;               // R3: already merged
`else
    mem_wb_d.wb_data = ex_mem_q.ctrl.mem_to_reg ? load_data : ex_mem_q.result;
`endif
    mem_wb_d.rd      = ex_mem_q.rd;
    mem_wb_d.pc      = ex_mem_q.pc;
    mem_wb_d.instr   = ex_mem_q.instr;
  end

  pipe_reg #(.W($bits(mem_wb_t))) u_mem_wb (
    .clk, .rst, .ce,
    .stall (freeze),
    .flush (1'b0),
    .d     (mem_wb_d),
    .q     (mem_wb_q)
  );

  // ===========================================================================
  // WB - write back
  // ===========================================================================
  assign wb_we   = mem_wb_q.valid && mem_wb_q.ctrl.reg_write && !freeze;
  assign wb_data = mem_wb_q.wb_data;

  // ===========================================================================
  // Hazard detection / pipeline-control FSM
  // ===========================================================================
  hazard_unit u_hazard (
    .clk, .rst, .ce,
    .id_valid    (if_id_q.valid),
    .id_rs1      (id_rs1),
    .id_rs2      (id_rs2),
    .id_uses_rs1 (id_uses_rs1),
    .id_uses_rs2 (id_uses_rs2),
    .id_halt     (id_ctrl.halt),
    .ex_mem_read (id_ex_q.valid && id_ex_q.ctrl.mem_read),
    .ex_rd       (id_ex_q.rd),
    .ex_redirect (ex_redirect),
    .wb_halt     (mem_wb_q.valid && mem_wb_q.ctrl.halt),
    .pc_stall    (pc_stall),
    .ifid_stall  (ifid_stall),
    .ifid_flush  (ifid_flush),
    .idex_flush  (idex_flush),
    .freeze      (freeze),
    .load_use    (load_use),
    .state       (state)
  );

  // ===========================================================================
  // Performance counters / status
  // ===========================================================================
  always_ff @(posedge clk) begin
    if (rst) begin
      cnt_cycles  <= '0;
      cnt_instret <= '0;
      cnt_stalls  <= '0;
      cnt_flushes <= '0;
    end else if (ce && state != S_HALT) begin
      cnt_cycles  <= cnt_cycles + 32'd1;
      if (mem_wb_q.valid)              cnt_instret <= cnt_instret + 32'd1;
      if (load_use && !ex_redirect)    cnt_stalls  <= cnt_stalls  + 32'd1;
      if (ex_redirect)                 cnt_flushes <= cnt_flushes + 32'd1;
    end
  end

  assign dbg_pc    = pc_q;
  assign dbg_state = state;
  assign halted    = (state == S_HALT);

endmodule
