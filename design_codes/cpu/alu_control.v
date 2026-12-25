`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// ALU CONTROL
//
// Converts ALUOp (from main_control) + funct3/funct7
// into the 4-bit ALU operation.
// ============================================================

module alu_control (

    input  wire [1:0] ALUOp,
    input  wire [2:0] funct3,
    input  wire [6:0] funct7,

    output reg  [3:0] ALUControl

);

always @(*) begin

    ALUControl = `ALU_ADD;

    case (ALUOp)

        // Address calculation: LOAD, STORE, JALR, AUIPC
        `ALUOP_ADD:
            ALUControl = `ALU_ADD;

        // Branch comparison itself is done in branch_unit
        `ALUOP_BRANCH:
            ALUControl = `ALU_SUB;

        // ----------------------------------------------------
        // R-TYPE / I-TYPE share the funct3 encoding.
        // Only R-type uses funct7[5] to select SUB.
        // Both use funct7[5] to select SRA / SRAI.
        // ----------------------------------------------------
        `ALUOP_RTYPE,
        `ALUOP_ITYPE: begin

            case (funct3)

                3'b000: ALUControl = (ALUOp == `ALUOP_RTYPE && funct7[5]) ?
                                     `ALU_SUB : `ALU_ADD;
                3'b001: ALUControl = `ALU_SLL;
                3'b010: ALUControl = `ALU_SLT;
                3'b011: ALUControl = `ALU_SLTU;
                3'b100: ALUControl = `ALU_XOR;
                3'b101: ALUControl = funct7[5] ? `ALU_SRA : `ALU_SRL;
                3'b110: ALUControl = `ALU_OR;
                3'b111: ALUControl = `ALU_AND;

            endcase

        end

    endcase

end

endmodule
