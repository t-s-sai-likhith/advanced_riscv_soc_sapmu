`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// ALU - 10 RV32I OPERATIONS
// ============================================================

module alu (

    input  wire [31:0] A,
    input  wire [31:0] B,

    input  wire [3:0]  ALUControl,

    output reg  [31:0] Result,
    output wire        Zero

);

always @(*) begin

    case (ALUControl)

        `ALU_ADD:  Result = A + B;
        `ALU_SUB:  Result = A - B;
        `ALU_AND:  Result = A & B;
        `ALU_OR:   Result = A | B;
        `ALU_XOR:  Result = A ^ B;

        // Shift amount is the low 5 bits of B
        `ALU_SLL:  Result = A << B[4:0];
        `ALU_SRL:  Result = A >> B[4:0];
        `ALU_SRA:  Result = $signed(A) >>> B[4:0];

        // Set-less-than (signed / unsigned)
        `ALU_SLT:  Result = ($signed(A) < $signed(B)) ? 32'd1 : 32'd0;
        `ALU_SLTU: Result = (A < B)                   ? 32'd1 : 32'd0;

        default:   Result = 32'b0;

    endcase

end

assign Zero = (Result == 32'b0);

endmodule
