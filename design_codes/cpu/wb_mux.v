`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// WRITE-BACK MUX
// ============================================================

module wb_mux (

    input  wire [2:0]  WBSelect,

    input  wire [31:0] alu_result,
    input  wire [31:0] mem_data,
    input  wire [31:0] pc_plus4,
    input  wire [31:0] immediate,
    input  wire [31:0] csr_data,
    input  wire [31:0] custom_data,

    output reg  [31:0] write_back_data

);

always @(*) begin

    case (WBSelect)

        `WB_ALU: write_back_data = alu_result;   // R/I-type, AUIPC
        `WB_MEM: write_back_data = mem_data;     // LOAD
        `WB_PC4: write_back_data = pc_plus4;     // JAL / JALR link
        `WB_IMM: write_back_data = immediate;    // LUI
        `WB_CSR: write_back_data = csr_data;     // CSRR* old value
        `WB_CUSTOM: write_back_data = custom_data; // custom instructions
        default: write_back_data = 32'b0;

    endcase

end

endmodule
