`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// UNIT TEST: alu_control
// All R-type and I-type funct3/funct7 combinations, plus the
// ADD (address) and BRANCH modes. Every decode is printed as a
// table row: instruction, inputs, decoded ALU operation.
// ============================================================

module alu_control_tb;

`include "tb_report.vh"

reg  [1:0] ALUOp;
reg  [2:0] funct3;
reg  [6:0] funct7;
wire [3:0] ALUControl;

alu_control dut (.ALUOp(ALUOp), .funct3(funct3), .funct7(funct7), .ALUControl(ALUControl));

function [8*4-1:0] alu_name;
    input [3:0] o;
    begin
        case (o)
            `ALU_ADD:  alu_name = "ADD ";
            `ALU_SUB:  alu_name = "SUB ";
            `ALU_AND:  alu_name = "AND ";
            `ALU_OR:   alu_name = "OR  ";
            `ALU_XOR:  alu_name = "XOR ";
            `ALU_SLL:  alu_name = "SLL ";
            `ALU_SRL:  alu_name = "SRL ";
            `ALU_SRA:  alu_name = "SRA ";
            `ALU_SLT:  alu_name = "SLT ";
            `ALU_SLTU: alu_name = "SLTU";
            default:   alu_name = "??? ";
        endcase
    end
endfunction

function [8*6-1:0] aluop_name;
    input [1:0] o;
    begin
        case (o)
            `ALUOP_RTYPE:  aluop_name = "RTYPE ";
            `ALUOP_ITYPE:  aluop_name = "ITYPE ";
            `ALUOP_ADD:    aluop_name = "ADD   ";
            `ALUOP_BRANCH: aluop_name = "BRANCH";
            default:       aluop_name = "??    ";
        endcase
    end
endfunction

task check;
    input [1:0] op;
    input [2:0] f3;
    input [6:0] f7;
    input [3:0] expected;
    input [8*8-1:0] name;
    reg ok;
    begin
        ALUOp = op; funct3 = f3; funct7 = f7;
        #1;
        ok = (ALUControl === expected);
        tb_count(ok);
        $fdisplay(tb_out, "  [%s] %8s | ALUOp=%s funct3=%b funct7=%b -> ALUControl=%b (%s) | expected %b (%s)",
                  ok ? "PASS" : "FAIL", name, aluop_name(op), f3, f7, ALUControl, alu_name(ALUControl),
                  expected, alu_name(expected));
    end
endtask

initial begin
    tb_begin("alu_control_tb", "alu_control",
             "decoding of ALUOp + funct3 + funct7 into the 4-bit ALU operation for every RV32I R-type and I-type instruction, loads/stores (address add) and branches (compare by subtract)");
    tb_watchdog(100000);

    tb_test("R-type instructions (ALUOp = RTYPE)",
            "funct3 / funct7 of ADD SUB SLL SLT SLTU XOR SRL SRA OR AND",
            "funct7[5] selects SUB / SRA, everything else from funct3");
    check(`ALUOP_RTYPE, 3'b000, 7'b0000000, `ALU_ADD,  "ADD");
    check(`ALUOP_RTYPE, 3'b000, 7'b0100000, `ALU_SUB,  "SUB");
    check(`ALUOP_RTYPE, 3'b001, 7'b0000000, `ALU_SLL,  "SLL");
    check(`ALUOP_RTYPE, 3'b010, 7'b0000000, `ALU_SLT,  "SLT");
    check(`ALUOP_RTYPE, 3'b011, 7'b0000000, `ALU_SLTU, "SLTU");
    check(`ALUOP_RTYPE, 3'b100, 7'b0000000, `ALU_XOR,  "XOR");
    check(`ALUOP_RTYPE, 3'b101, 7'b0000000, `ALU_SRL,  "SRL");
    check(`ALUOP_RTYPE, 3'b101, 7'b0100000, `ALU_SRA,  "SRA");
    check(`ALUOP_RTYPE, 3'b110, 7'b0000000, `ALU_OR,   "OR");
    check(`ALUOP_RTYPE, 3'b111, 7'b0000000, `ALU_AND,  "AND");

    tb_test("I-type instructions (ALUOp = ITYPE)",
            "funct3 / immediate bits of ADDI SLLI SLTI SLTIU XORI SRLI SRAI ORI ANDI",
            "funct7 ignored except for the shift right (SRLI / SRAI)");
    check(`ALUOP_ITYPE, 3'b000, 7'b0000000, `ALU_ADD,  "ADDI");
    // ADDI with a negative immediate has imm[11:5] = 1xxxxxx in the
    // funct7 position - it must still be ADD, never SUB
    tb_note("next: ADDI with a negative immediate - imm[11:5] lands in the funct7 field, must stay ADD");
    check(`ALUOP_ITYPE, 3'b000, 7'b1100000, `ALU_ADD,  "ADDI-ve");
    check(`ALUOP_ITYPE, 3'b001, 7'b0000000, `ALU_SLL,  "SLLI");
    check(`ALUOP_ITYPE, 3'b010, 7'b1111111, `ALU_SLT,  "SLTI");
    check(`ALUOP_ITYPE, 3'b011, 7'b0000000, `ALU_SLTU, "SLTIU");
    check(`ALUOP_ITYPE, 3'b100, 7'b1111111, `ALU_XOR,  "XORI");
    check(`ALUOP_ITYPE, 3'b101, 7'b0000000, `ALU_SRL,  "SRLI");
    check(`ALUOP_ITYPE, 3'b101, 7'b0100000, `ALU_SRA,  "SRAI");
    check(`ALUOP_ITYPE, 3'b110, 7'b0000000, `ALU_OR,   "ORI");
    check(`ALUOP_ITYPE, 3'b111, 7'b0000000, `ALU_AND,  "ANDI");

    tb_test("Address calculation and branch compare",
            "ALUOp = ADD (loads / stores) and ALUOp = BRANCH, with misleading funct bits",
            "ADD for the address, SUB for the branch comparison");
    check(`ALUOP_ADD,    3'b010, 7'b0100000, `ALU_ADD, "LW/SW");
    check(`ALUOP_BRANCH, 3'b000, 7'b0000000, `ALU_SUB, "BRANCH");

    tb_finish;
end

endmodule
