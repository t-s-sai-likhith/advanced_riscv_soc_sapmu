`timescale 1ns / 1ps

// ============================================================
// ALU OPERAND MUX
//
// A = rs1 or PC        (PC used by AUIPC)
// B = rs2 or immediate
// ============================================================

module alu_operand_mux (

    input  wire [31:0] rs1_data,
    input  wire [31:0] rs2_data,

    input  wire [31:0] pc,
    input  wire [31:0] immediate,

    input  wire        ALUSrcA,
    input  wire        ALUSrc,

    output wire [31:0] alu_A,
    output wire [31:0] alu_B

);

assign alu_A = ALUSrcA ? pc        : rs1_data;
assign alu_B = ALUSrc  ? immediate : rs2_data;

endmodule
