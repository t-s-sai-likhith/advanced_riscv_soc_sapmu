`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// MAIN CONTROL (INSTRUCTION DECODER)
//
// Generates every datapath control signal from the
// instruction and flags any encoding that is not a valid
// RV32I / Zicsr instruction as IllegalInstr.
//
// When IllegalInstr = 1 all write enables stay 0, so an
// illegal instruction never changes registers or memory.
// ============================================================

module main_control #(

    parameter CUSTOM_EXT = 1           // 1 = custom-0 instructions (custom_unit.v)

) (

    input  wire [31:0] instruction,

    output reg         RegWrite,
    output reg         ALUSrcA,
    output reg         ALUSrc,

    output reg         MemRead,
    output reg         MemWrite,

    output reg         Branch,

    output reg  [2:0]  WBSelect,
    output reg  [1:0]  PCSelect,
    output reg  [1:0]  ALUOp,

    output reg         CsrEnable,      // CSRRW/S/C(I)
    output reg         IsEcall,
    output reg         IsEbreak,
    output reg         IsMret,
    output reg         IsWfi,          // WFI: sleep request (low-power CPU)
    output reg         IsCustom,       // mac / crc16 / isqrt / min / max
    output reg         IllegalInstr

);

wire [6:0] opcode = instruction[6:0];
wire [2:0] funct3 = instruction[14:12];
wire [6:0] funct7 = instruction[31:25];

always @(*) begin

    // ========================================================
    // DEFAULTS = NOP
    // ========================================================

    RegWrite     = 1'b0;
    ALUSrcA      = 1'b0;
    ALUSrc       = 1'b0;
    MemRead      = 1'b0;
    MemWrite     = 1'b0;
    Branch       = 1'b0;
    WBSelect     = `WB_ALU;
    PCSelect     = `PC_PLUS4;
    ALUOp        = `ALUOP_ADD;
    CsrEnable    = 1'b0;
    IsEcall      = 1'b0;
    IsEbreak     = 1'b0;
    IsMret       = 1'b0;
    IsWfi        = 1'b0;
    IsCustom     = 1'b0;
    IllegalInstr = 1'b0;

    case (opcode)

        // ====================================================
        // R-TYPE: ADD SUB SLL SLT SLTU XOR SRL SRA OR AND
        // funct7 must be 0000000, or 0100000 for SUB / SRA
        // ====================================================
        `OPCODE_RTYPE: begin

            if (funct7 == 7'b0000000 ||
               (funct7 == 7'b0100000 && (funct3 == 3'b000 || funct3 == 3'b101))) begin
                RegWrite = 1'b1;
                ALUOp    = `ALUOP_RTYPE;
            end
            else
                IllegalInstr = 1'b1;

        end

        // ====================================================
        // I-TYPE ALU: ADDI SLTI SLTIU XORI ORI ANDI SLLI SRLI SRAI
        // Shift-immediates need a valid funct7.
        // ====================================================
        `OPCODE_ITYPE: begin

            if ((funct3 == 3'b001 && funct7 != 7'b0000000) ||
                (funct3 == 3'b101 && funct7 != 7'b0000000 && funct7 != 7'b0100000))
                IllegalInstr = 1'b1;
            else begin
                RegWrite = 1'b1;
                ALUSrc   = 1'b1;
                ALUOp    = `ALUOP_ITYPE;
            end

        end

        // ====================================================
        // LOAD: LB LH LW LBU LHU
        // ====================================================
        `OPCODE_LOAD: begin

            if (funct3 == 3'b011 || funct3 == 3'b110 || funct3 == 3'b111)
                IllegalInstr = 1'b1;
            else begin
                RegWrite = 1'b1;
                ALUSrc   = 1'b1;
                MemRead  = 1'b1;
                WBSelect = `WB_MEM;
            end

        end

        // ====================================================
        // STORE: SB SH SW
        // ====================================================
        `OPCODE_STORE: begin

            if (funct3[2] || funct3 == 3'b011)
                IllegalInstr = 1'b1;
            else begin
                ALUSrc   = 1'b1;
                MemWrite = 1'b1;
            end

        end

        // ====================================================
        // BRANCH: BEQ BNE BLT BGE BLTU BGEU
        // ====================================================
        `OPCODE_BRANCH: begin

            if (funct3 == 3'b010 || funct3 == 3'b011)
                IllegalInstr = 1'b1;
            else begin
                Branch   = 1'b1;
                PCSelect = `PC_BRANCH;
                ALUOp    = `ALUOP_BRANCH;
            end

        end

        // ====================================================
        // JAL
        // ====================================================
        `OPCODE_JAL: begin

            RegWrite = 1'b1;
            WBSelect = `WB_PC4;
            PCSelect = `PC_JAL;

        end

        // ====================================================
        // JALR  (target = (rs1 + imm) & ~1, computed by ALU)
        // ====================================================
        `OPCODE_JALR: begin

            if (funct3 != 3'b000)
                IllegalInstr = 1'b1;
            else begin
                RegWrite = 1'b1;
                ALUSrc   = 1'b1;
                WBSelect = `WB_PC4;
                PCSelect = `PC_JALR;
            end

        end

        // ====================================================
        // LUI
        // ====================================================
        `OPCODE_LUI: begin

            RegWrite = 1'b1;
            WBSelect = `WB_IMM;

        end

        // ====================================================
        // AUIPC  (rd = PC + imm)
        // ====================================================
        `OPCODE_AUIPC: begin

            RegWrite = 1'b1;
            ALUSrcA  = 1'b1;
            ALUSrc   = 1'b1;

        end

        // ====================================================
        // FENCE / FENCE.I
        // Single-cycle, in-order core with no caches:
        // memory is always coherent, so these are NOPs.
        // ====================================================
        `OPCODE_MISC_MEM: begin

            if (funct3 != 3'b000 && funct3 != 3'b001)
                IllegalInstr = 1'b1;

        end

        // ====================================================
        // SYSTEM: ECALL EBREAK MRET WFI CSRRW/S/C CSRRWI/SI/CI
        // ====================================================
        `OPCODE_SYSTEM: begin

            case (funct3)

                3'b000: begin
                    case (instruction)
                        `INSTR_ECALL:  IsEcall  = 1'b1;
                        `INSTR_EBREAK: IsEbreak = 1'b1;
                        `INSTR_MRET:   IsMret   = 1'b1;
                        `INSTR_WFI:    IsWfi    = 1'b1;  // NOP, or sleep (mlpctl.SLEEP_EN)
                        default:       IllegalInstr = 1'b1;
                    endcase
                end

                3'b100:
                    IllegalInstr = 1'b1;

                default: begin                           // CSR instructions
                    RegWrite  = 1'b1;
                    WBSelect  = `WB_CSR;
                    CsrEnable = 1'b1;
                end

            endcase

        end

        // ====================================================
        // CUSTOM-0: application-specific instructions
        //   funct3 0..2 (mac, crc16, isqrt): funct7 = 0
        //   funct3 3..4 (min/minu, max/maxu): funct7 = 0 or 1
        // ====================================================
        `OPCODE_CUSTOM0: begin

            if (CUSTOM_EXT &&
                ((funct3 <= 3'b010 && funct7 == 7'b0000000) ||
                 ((funct3 == 3'b011 || funct3 == 3'b100) && funct7[6:1] == 6'b000000))) begin
                RegWrite = 1'b1;
                WBSelect = `WB_CUSTOM;
                IsCustom = 1'b1;
            end
            else
                IllegalInstr = 1'b1;

        end

        // ====================================================
        // Everything else is illegal
        // ====================================================
        default: begin

            IllegalInstr = 1'b1;

        end

    endcase

end

endmodule
