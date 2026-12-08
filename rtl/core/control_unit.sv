`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// control_unit.sv - main decoder (ID stage)
// Produces the control word that travels down the pipeline, the immediate
// format, and which source registers the instruction really reads (so the
// hazard unit never stalls on garbage rs1/rs2 fields, e.g. of LUI or JAL).
// Unsupported encodings set ctrl.illegal and raise an illegal-instruction
// trap (mcause 2) when they reach EX.
// -----------------------------------------------------------------------------
import riscv_pkg::*;
module control_unit
(
  input  logic [31:0] instr,
  output ctrl_t       ctrl,
  output imm_type_t   imm_type,
  output logic        uses_rs1,
  output logic        uses_rs2
);

  logic [6:0] opcode;
  logic [2:0] funct3;
  logic [6:0] funct7;
  logic       bad;

  assign opcode = instr[6:0];
  assign funct3 = instr[14:12];
  assign funct7 = instr[31:25];

  // ALU operation selected by funct3 (+ funct7[5] for SUB / SRA)
  function automatic alu_op_t decode_alu(input logic [2:0] f3, input logic alt, input logic is_reg);
    alu_op_t op;
    case (f3)
      3'b000:  op = (is_reg && alt) ? ALU_SUB : ALU_ADD;
      3'b001:  op = ALU_SLL;
      3'b010:  op = ALU_SLT;
      3'b011:  op = ALU_SLTU;
      3'b100:  op = ALU_XOR;
      3'b101:  op = alt ? ALU_SRA : ALU_SRL;
      3'b110:  op = ALU_OR;
      default: op = ALU_AND;
    endcase
    return op;
  endfunction

  always_comb begin
    ctrl     = '0;            // NOP: nothing written, ALU_ADD, SRCA_RS1
    imm_type = IMM_I;
    uses_rs1 = 1'b0;
    uses_rs2 = 1'b0;
    bad      = 1'b0;

    case (opcode)
      OP_LUI: begin
        ctrl.reg_write = 1'b1;
        ctrl.alu_src_a = SRCA_ZERO;
        ctrl.alu_src_b = 1'b1;
        imm_type       = IMM_U;
      end

      OP_AUIPC: begin
        ctrl.reg_write = 1'b1;
        ctrl.alu_src_a = SRCA_PC;
        ctrl.alu_src_b = 1'b1;
        imm_type       = IMM_U;
      end

      OP_JAL: begin
        ctrl.reg_write = 1'b1;
        ctrl.jal       = 1'b1;
        ctrl.link      = 1'b1;
        imm_type       = IMM_J;
      end

      OP_JALR: begin
        ctrl.reg_write = 1'b1;
        ctrl.jalr      = 1'b1;
        ctrl.link      = 1'b1;
        ctrl.alu_src_b = 1'b1;     // ALU computes rs1 + imm = jump target
        imm_type       = IMM_I;
        uses_rs1       = 1'b1;
        bad            = (funct3 != 3'b000);
      end

      OP_BRANCH: begin
        ctrl.branch    = 1'b1;
        imm_type       = IMM_B;
        uses_rs1       = 1'b1;
        uses_rs2       = 1'b1;
        bad            = (funct3 == 3'b010 || funct3 == 3'b011);
      end

      OP_LOAD: begin              // LB LH LW LBU LHU
        ctrl.reg_write  = 1'b1;
        ctrl.mem_read   = 1'b1;
        ctrl.mem_to_reg = 1'b1;
        ctrl.alu_src_b  = 1'b1;
        imm_type        = IMM_I;
        uses_rs1        = 1'b1;
        bad             = (funct3 == 3'b011 || funct3 == 3'b110 || funct3 == 3'b111);
      end

      OP_STORE: begin             // SB SH SW
        ctrl.mem_write = 1'b1;
        ctrl.alu_src_b = 1'b1;
        imm_type       = IMM_S;
        uses_rs1       = 1'b1;
        uses_rs2       = 1'b1;
        bad            = (funct3[2] || funct3 == 3'b011);
      end

      OP_IMM: begin
        ctrl.reg_write = 1'b1;
        ctrl.alu_src_b = 1'b1;
        // only SRAI uses funct7[5]; for ADDI etc. that bit belongs to the immediate
        ctrl.alu_op    = decode_alu(funct3, (funct3 == 3'b101) && funct7[5], 1'b0);
        imm_type       = IMM_I;
        uses_rs1       = 1'b1;
      end

      OP_REG: begin
        ctrl.reg_write = 1'b1;
        ctrl.alu_op    = decode_alu(funct3, funct7[5], 1'b1);
        uses_rs1       = 1'b1;
        uses_rs2       = 1'b1;
        // RV32I only: anything but funct7 = 0 (or 0x20 for SUB/SRA) is
        // illegal, so M-extension encodings trap instead of running as ADD.
        bad            = !(funct7 == 7'd0 ||
                           (funct7 == 7'h20 && (funct3 == 3'b000 || funct3 == 3'b101)));
      end

      OP_FENCE: begin
        // single hart, in-order, no caches: FENCE / FENCE.I behave as NOP
      end

      OP_SYSTEM: begin
        if (funct3 != 3'b000 && funct3 != 3'b100) begin
          // Zicsr: CSRRW/CSRRS/CSRRC read rs1, the *I forms use the 5-bit
          // zimm in the rs1 field. Unknown CSR addresses trap in EX.
          ctrl.csr       = 1'b1;
          ctrl.reg_write = 1'b1;
          uses_rs1       = !funct3[2];
        end else if (instr == INSTR_ECALL)
          ctrl.ecall = 1'b1;
        else if (instr == INSTR_EBREAK)
          ctrl.ebreak = 1'b1;
        else if (instr == 32'h3020_0073)
          ctrl.mret = 1'b1;
        else if (instr == 32'h1050_0073)
          ;                       // WFI: legal, executed as a NOP
        else
          bad = 1'b1;
      end

      default: bad = 1'b1;
    endcase

    if (bad) begin
      ctrl         = '0;
      ctrl.illegal = 1'b1;
      uses_rs1     = 1'b0;
      uses_rs2     = 1'b0;
    end
  end

endmodule
