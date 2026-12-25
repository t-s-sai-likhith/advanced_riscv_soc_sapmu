`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// UNIT TEST: main_control
// Checks the ALUOp / WBSelect / PCSelect / enables generated
// for each opcode class, and that unknown opcodes are flagged
// illegal with every write enable OFF.
// (cpu_control_tb checks the complete control vector.)
// ============================================================

module main_control_tb;

`include "tb_report.vh"

reg  [31:0] instruction;

wire        RegWrite, ALUSrcA, ALUSrc, MemRead, MemWrite, Branch;
wire [2:0]  WBSelect;
wire [1:0]  PCSelect, ALUOp;
wire        CsrEnable, IsEcall, IsEbreak, IsMret, IllegalInstr;

main_control dut (
    .instruction(instruction),
    .RegWrite(RegWrite), .ALUSrcA(ALUSrcA), .ALUSrc(ALUSrc),
    .MemRead(MemRead), .MemWrite(MemWrite), .Branch(Branch),
    .WBSelect(WBSelect), .PCSelect(PCSelect), .ALUOp(ALUOp),
    .CsrEnable(CsrEnable), .IsEcall(IsEcall), .IsEbreak(IsEbreak),
    .IsMret(IsMret), .IllegalInstr(IllegalInstr)
);

integer op, n_illegal, n_illegal_ok;

function [8*6-1:0] aluop_name;
    input [1:0] o;
    case (o)
        `ALUOP_RTYPE:  aluop_name = "RTYPE ";
        `ALUOP_ITYPE:  aluop_name = "ITYPE ";
        `ALUOP_ADD:    aluop_name = "ADD   ";
        `ALUOP_BRANCH: aluop_name = "BRANCH";
        default:       aluop_name = "??    ";
    endcase
endfunction

function [8*6-1:0] wb_name;
    input [2:0] w;
    case (w)
        `WB_ALU:    wb_name = "ALU   ";
        `WB_MEM:    wb_name = "MEM   ";
        `WB_PC4:    wb_name = "PC+4  ";
        `WB_IMM:    wb_name = "IMM   ";
        `WB_CSR:    wb_name = "CSR   ";
        `WB_CUSTOM: wb_name = "CUSTOM";
        default:    wb_name = "??    ";
    endcase
endfunction

function [8*6-1:0] pc_name;
    input [1:0] p;
    case (p)
        `PC_PLUS4:  pc_name = "PC+4  ";
        `PC_BRANCH: pc_name = "BRANCH";
        `PC_JAL:    pc_name = "JAL   ";
        `PC_JALR:   pc_name = "JALR  ";
        default:    pc_name = "??    ";
    endcase
endfunction

task check;
    input [31:0] instr;
    input [1:0]  exp_aluop;
    input [2:0]  exp_wb;
    input [1:0]  exp_pc;
    input        exp_regwrite;
    input        exp_illegal;
    input [8*28-1:0] name;
    reg ok;
    begin
        instruction = instr;
        #1;
        ok = (ALUOp === exp_aluop && WBSelect === exp_wb && PCSelect === exp_pc &&
              RegWrite === exp_regwrite && IllegalInstr === exp_illegal);
        tb_count(ok);
        $fdisplay(tb_out, "  [%s] %0s  (instr 0x%08h, opcode %b)", ok ? "PASS" : "FAIL", name, instr, instr[6:0]);
        $fdisplay(tb_out, "         got      ALUOp=%s WB=%s PC=%s RegWrite=%b Illegal=%b",
                  aluop_name(ALUOp), wb_name(WBSelect), pc_name(PCSelect), RegWrite, IllegalInstr);
        if (!ok)
            $fdisplay(tb_out, "         expected ALUOp=%s WB=%s PC=%s RegWrite=%b Illegal=%b",
                      aluop_name(exp_aluop), wb_name(exp_wb), pc_name(exp_pc), exp_regwrite, exp_illegal);
    end
endtask

initial begin
    tb_begin("main_control_tb", "main_control",
             "main decoder: ALUOp, write-back source, next-PC source, RegWrite and IllegalInstr for every RV32I opcode class and the custom-0 instructions; every other opcode must be illegal with all enables off");
    tb_watchdog(100000);

    tb_test("One instruction of every RV32I opcode class",
            "R-type, I-type, LOAD, STORE, BRANCH, JAL, JALR, LUI, AUIPC, CSR, FENCE",
            "control signals as in the RV32I datapath table; none illegal");
    //            instruction    ALUOp          WB       PC          RW ILL
    check(32'h00b50633, `ALUOP_RTYPE,  `WB_ALU, `PC_PLUS4,  1, 0, "R-type (add a2,a0,a1)");
    check(32'h00150513, `ALUOP_ITYPE,  `WB_ALU, `PC_PLUS4,  1, 0, "I-type (addi a0,a0,1)");
    check(32'h00812583, `ALUOP_ADD,    `WB_MEM, `PC_PLUS4,  1, 0, "LOAD (lw a1,8(sp))");
    check(32'h00b12423, `ALUOP_ADD,    `WB_ALU, `PC_PLUS4,  0, 0, "STORE (sw a1,8(sp))");
    check(32'h00b50463, `ALUOP_BRANCH, `WB_ALU, `PC_BRANCH, 0, 0, "BRANCH (beq a0,a1,+8)");
    check(32'h008000ef, `ALUOP_ADD,    `WB_PC4, `PC_JAL,    1, 0, "JAL (jal ra,+8)");
    check(32'h00008067, `ALUOP_ADD,    `WB_PC4, `PC_JALR,   1, 0, "JALR (ret)");
    check(32'h123452b7, `ALUOP_ADD,    `WB_IMM, `PC_PLUS4,  1, 0, "LUI");
    check(32'hfffff517, `ALUOP_ADD,    `WB_ALU, `PC_PLUS4,  1, 0, "AUIPC");
    check(32'h30029573, `ALUOP_ADD,    `WB_CSR, `PC_PLUS4,  1, 0, "CSR (csrrw)");
    check(32'h0ff0000f, `ALUOP_ADD,    `WB_ALU, `PC_PLUS4,  0, 0, "FENCE");

    // Custom-0 instructions (custom_unit.v): legal, write back the custom result
    tb_test("Custom-0 instructions",
            "MAC, MAXU, ISQRT and two invalid custom-0 encodings",
            "valid ones write back the custom unit result; funct3 = 7 and MAC with funct7 = 1 are illegal");
    check(32'h00c5850b, `ALUOP_ADD,    `WB_CUSTOM, `PC_PLUS4, 1, 0, "MAC");
    check(32'h02c5c50b, `ALUOP_ADD,    `WB_CUSTOM, `PC_PLUS4, 1, 0, "MAXU");
    check(32'h0005a50b, `ALUOP_ADD,    `WB_CUSTOM, `PC_PLUS4, 1, 0, "ISQRT");
    check(32'h0000750b, `ALUOP_ADD,    `WB_ALU,    `PC_PLUS4, 0, 1, "custom-0 funct3=7 illegal");
    check(32'h02c5850b, `ALUOP_ADD,    `WB_ALU,    `PC_PLUS4, 0, 1, "MAC funct7=1 illegal");

    // Every opcode that is not RV32I (or custom-0) must be illegal
    tb_test("Every other opcode is illegal",
            "all 128 opcodes except the 12 valid ones, other instruction bits 0",
            "IllegalInstr = 1 and RegWrite, MemRead, MemWrite, Branch, CsrEnable all 0");
    n_illegal = 0; n_illegal_ok = 0;
    for (op = 0; op < 128; op = op + 1) begin
        if (op != 7'b0110011 && op != 7'b0010011 && op != 7'b0000011 &&
            op != 7'b0100011 && op != 7'b1100011 && op != 7'b1101111 &&
            op != 7'b1100111 && op != 7'b0110111 && op != 7'b0010111 &&
            op != 7'b0001111 && op != 7'b1110011 && op != 7'b0001011) begin
            instruction = {25'b0, op[6:0]};
            #1;
            n_illegal = n_illegal + 1;
            tb_count(IllegalInstr && !RegWrite && !MemRead && !MemWrite && !Branch && !CsrEnable);
            if (IllegalInstr && !RegWrite && !MemRead && !MemWrite && !Branch && !CsrEnable)
                n_illegal_ok = n_illegal_ok + 1;
            else
                $fdisplay(tb_out, "  [FAIL] opcode %b not flagged illegal (Illegal=%b RW=%b MR=%b MW=%b BR=%b CSR=%b)",
                          op[6:0], IllegalInstr, RegWrite, MemRead, MemWrite, Branch, CsrEnable);
        end
    end
    $fdisplay(tb_out, "  %0d non-RV32I opcodes applied: %0d rejected correctly, %0d not rejected",
              n_illegal, n_illegal_ok, n_illegal - n_illegal_ok);

    tb_finish;
end

endmodule
