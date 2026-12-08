`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// riscv_pkg.sv
// Shared types for the 5-stage pipelined RV32I core: opcodes, ALU operations,
// control word, and the four pipeline-register payloads (IF/ID, ID/EX, EX/MEM,
// MEM/WB).
// -----------------------------------------------------------------------------
package riscv_pkg;

  // ---------------------------------------------------------------- opcodes
  localparam logic [6:0] OP_LUI    = 7'b0110111;
  localparam logic [6:0] OP_AUIPC  = 7'b0010111;
  localparam logic [6:0] OP_JAL    = 7'b1101111;
  localparam logic [6:0] OP_JALR   = 7'b1100111;
  localparam logic [6:0] OP_BRANCH = 7'b1100011;
  localparam logic [6:0] OP_LOAD   = 7'b0000011;
  localparam logic [6:0] OP_STORE  = 7'b0100011;
  localparam logic [6:0] OP_IMM    = 7'b0010011;
  localparam logic [6:0] OP_REG    = 7'b0110011;
  localparam logic [6:0] OP_FENCE  = 7'b0001111;
  localparam logic [6:0] OP_SYSTEM = 7'b1110011;

  localparam logic [31:0] INSTR_NOP    = 32'h0000_0013; // addi x0, x0, 0
  localparam logic [31:0] INSTR_ECALL  = 32'h0000_0073;
  localparam logic [31:0] INSTR_EBREAK = 32'h0010_0073;

  // ------------------------------------------------------------- ALU / mux
  typedef enum logic [3:0] {
    ALU_ADD, ALU_SUB, ALU_SLL, ALU_SLT, ALU_SLTU,
    ALU_XOR, ALU_SRL, ALU_SRA, ALU_OR,  ALU_AND
  } alu_op_t;

  typedef enum logic [2:0] { IMM_I, IMM_S, IMM_B, IMM_U, IMM_J } imm_type_t;

  typedef enum logic [1:0] { SRCA_RS1, SRCA_PC, SRCA_ZERO } src_a_t;

  // Forwarding select for an EX-stage operand
  typedef enum logic [1:0] { FWD_NONE, FWD_EXMEM, FWD_MEMWB } fwd_sel_t;

  // Pipeline-control FSM states (see hazard_unit.sv)
  typedef enum logic [2:0] {
    S_RUN,          // normal issue
    S_LOAD_STALL,   // last edge inserted a load-use bubble (PC + IF/ID held)
    S_BRANCH_FLUSH, // last edge redirected the PC and squashed IF/ID + ID/EX
    S_DRAIN,        // ECALL/EBREAK decoded: fetch stopped, pipeline draining
    S_HALT          // ECALL/EBREAK retired: core frozen until reset
  } pipe_state_t;

  // --------------------------------------------------------- control word
  typedef struct packed {
    logic    reg_write;  // writes rd in WB
    logic    mem_read;   // load
    logic    mem_write;  // store
    logic    mem_to_reg; // WB value comes from data memory
    logic    branch;     // conditional branch
    logic    jal;
    logic    jalr;
    logic    link;       // EX result is PC+4 (JAL / JALR)
    src_a_t  alu_src_a;
    logic    alu_src_b;  // 1 = immediate, 0 = rs2
    alu_op_t alu_op;
    logic    halt;       // legacy halt (unused: ECALL/EBREAK now trap)
    logic    csr;        // CSRRW/CSRRS/CSRRC (+ immediate forms)
    logic    ecall;      // ECALL  -> trap, mcause 11
    logic    ebreak;     // EBREAK -> trap, mcause 3
    logic    mret;       // MRET   -> return to mepc
    logic    illegal;    // unsupported encoding (executed as NOP)
  } ctrl_t;

  // ------------------------------------------------- pipeline register data
  typedef struct packed {
    logic        valid;
    logic [31:0] pc;
    logic [31:0] instr;
  } if_id_t;

  typedef struct packed {
    logic        valid;
    ctrl_t       ctrl;
    logic [31:0] pc;
    logic [31:0] rs1_data;
    logic [31:0] rs2_data;
    logic [31:0] imm;
    logic [4:0]  rs1;
    logic [4:0]  rs2;
    logic [4:0]  rd;
    logic [2:0]  funct3;
    logic [31:0] instr;
`ifdef OPT_FWD_ID
    fwd_sel_t    fwd_a;      // STA fix R1: forwarding decided one stage early
    fwd_sel_t    fwd_b;
`endif
  } id_ex_t;

  typedef struct packed {
    logic        valid;
    ctrl_t       ctrl;
    logic [31:0] result;     // ALU result or PC+4 (address for loads/stores)
    logic [31:0] store_data; // forwarded rs2
    logic [4:0]  rd;
    logic [2:0]  funct3;
    logic [31:0] pc;
    logic [31:0] instr;
  } ex_mem_t;

  typedef struct packed {
    logic        valid;
    ctrl_t       ctrl;
    logic [31:0] wb_data;
    logic [4:0]  rd;
    logic [31:0] pc;
    logic [31:0] instr;
  } mem_wb_t;

endpackage
