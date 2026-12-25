`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: alu_operand_mux  (all 4 select combinations)
// ============================================================

module alu_operand_mux_tb;

`include "tb_report.vh"

reg  [31:0] rs1_data, rs2_data, pc, immediate;
reg         ALUSrcA, ALUSrc;
wire [31:0] alu_A, alu_B;

alu_operand_mux dut (
    .rs1_data(rs1_data), .rs2_data(rs2_data), .pc(pc), .immediate(immediate),
    .ALUSrcA(ALUSrcA), .ALUSrc(ALUSrc), .alu_A(alu_A), .alu_B(alu_B)
);

task check;
    input        sa, sb;
    input [31:0] exp_a, exp_b;
    input [8*40-1:0] use_case;
    begin
        ALUSrcA = sa; ALUSrc = sb;
        #1;
        $fdisplay(tb_out, "  ALUSrcA=%b ALUSrc=%b  (%0s)", sa, sb, use_case);
        tb_check_eq("    alu_A", alu_A, exp_a);
        tb_check_eq("    alu_B", alu_B, exp_b);
    end
endtask

initial begin
    tb_begin("alu_operand_mux_tb", "alu_operand_mux",
             "selection of the two ALU operands: A = rs1 or PC (ALUSrcA), B = rs2 or immediate (ALUSrc)");
    tb_watchdog(100000);

    rs1_data  = 32'h11111111;
    rs2_data  = 32'h22222222;
    pc        = 32'h00000400;
    immediate = 32'hFFFFF800;
    tb_section("Fixed inputs: rs1 = 0x11111111, rs2 = 0x22222222, PC = 0x00000400, imm = 0xFFFFF800");

    tb_test("All four select combinations",
            "ALUSrcA, ALUSrc = 00, 01, 11, 10",
            "A = rs1 (0) or PC (1); B = rs2 (0) or immediate (1)");
    check(0, 0, 32'h11111111, 32'h22222222, "R-type: rs1 op rs2");
    check(0, 1, 32'h11111111, 32'hFFFFF800, "I-type / load / store: rs1 op imm");
    check(1, 1, 32'h00000400, 32'hFFFFF800, "AUIPC: PC + imm");
    check(1, 0, 32'h00000400, 32'h22222222, "unused combination: PC op rs2");

    tb_finish;
end

endmodule
