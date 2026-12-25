`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// IMMEDIATE GENERATOR
//
// Builds the sign-extended 32-bit immediate for the
// I, S, B, U and J instruction formats.
// ============================================================

module immediate_generator (

    input  wire [31:0] instruction,
    output reg  [31:0] immediate

);

wire [6:0] opcode = instruction[6:0];

always @(*) begin

    case (opcode)

        // I-TYPE: ALU-immediate, LOAD, JALR
        `OPCODE_ITYPE,
        `OPCODE_LOAD,
        `OPCODE_JALR:
            immediate = {{20{instruction[31]}}, instruction[31:20]};

        // S-TYPE: SB, SH, SW
        `OPCODE_STORE:
            immediate = {{20{instruction[31]}}, instruction[31:25], instruction[11:7]};

        // B-TYPE: BEQ, BNE, BLT, BGE, BLTU, BGEU
        `OPCODE_BRANCH:
            immediate = {{19{instruction[31]}}, instruction[31], instruction[7],
                         instruction[30:25], instruction[11:8], 1'b0};

        // U-TYPE: LUI, AUIPC
        `OPCODE_LUI,
        `OPCODE_AUIPC:
            immediate = {instruction[31:12], 12'b0};

        // J-TYPE: JAL
        `OPCODE_JAL:
            immediate = {{11{instruction[31]}}, instruction[31], instruction[19:12],
                         instruction[20], instruction[30:21], 1'b0};

        default:
            immediate = 32'b0;

    endcase

end

endmodule
