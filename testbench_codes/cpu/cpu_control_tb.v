`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// UNIT TEST: cpu_control (main_control + alu_control together)
// Checks the full control vector for one instruction of every
// kind, and that invalid encodings raise IllegalInstr with
// every write enable OFF.
// ============================================================

module cpu_control_tb;

`include "tb_report.vh"

reg  [31:0] instruction;

wire        RegWrite, ALUSrcA, ALUSrc, MemRead, MemWrite, Branch;
wire [3:0]  ALUControl;
wire [2:0]  WBSelect;
wire [1:0]  PCSelect;
wire        CsrEnable, IsEcall, IsEbreak, IsMret, IllegalInstr;

cpu_control dut (
    .instruction(instruction),
    .RegWrite(RegWrite), .ALUSrcA(ALUSrcA), .ALUSrc(ALUSrc),
    .MemRead(MemRead), .MemWrite(MemWrite), .Branch(Branch),
    .ALUControl(ALUControl), .WBSelect(WBSelect), .PCSelect(PCSelect),
    .CsrEnable(CsrEnable), .IsEcall(IsEcall), .IsEbreak(IsEbreak),
    .IsMret(IsMret), .IllegalInstr(IllegalInstr)
);

// Control vector packing:
// {RegWrite, ALUSrcA, ALUSrc, MemRead, MemWrite, Branch,
//  WBSelect[2:0], PCSelect[1:0], ALUControl[3:0],
//  CsrEnable, IsEcall, IsEbreak, IsMret, IllegalInstr}
wire [19:0] ctrl = {RegWrite, ALUSrcA, ALUSrc, MemRead, MemWrite, Branch,
                    WBSelect, PCSelect, ALUControl,
                    CsrEnable, IsEcall, IsEbreak, IsMret, IllegalInstr};

// prints a 20-bit control vector field by field
task show;
    input [8*9-1:0] lbl;
    input [19:0]    v;
    begin
        $fdisplay(tb_out, "         %0s RW=%b SrcA=%b Src=%b MR=%b MW=%b BR=%b WB=%b PC=%b ALU=%b CSR=%b ECALL=%b EBRK=%b MRET=%b ILL=%b",
                  lbl, v[19], v[18], v[17], v[16], v[15], v[14], v[13:11], v[10:9], v[8:5],
                  v[4], v[3], v[2], v[1], v[0]);
    end
endtask

task check;
    input [31:0] instr;
    input [5:0]  en;        // RegWrite ALUSrcA ALUSrc MemRead MemWrite Branch
    input [2:0]  wb;
    input [1:0]  pcs;
    input [3:0]  aluc;
    input [4:0]  sys;       // Csr Ecall Ebreak Mret Illegal
    input [8*20-1:0] name;
    reg   [19:0] expected;
    begin
        instruction = instr;
        expected = {en, wb, pcs, aluc, sys};
        #1;
        tb_count(ctrl === expected);
        $fdisplay(tb_out, "  [%s] %0s (0x%08h)", (ctrl === expected) ? "PASS" : "FAIL", name, instr);
        if (ctrl !== expected) begin
            show("actual  :", ctrl);
            show("expected:", expected);
        end
    end
endtask

// Illegal: only checks IllegalInstr = 1 and that nothing is written
task check_illegal;
    input [31:0] instr;
    input [8*20-1:0] name;
    reg ok;
    begin
        instruction = instr;
        #1;
        ok = (IllegalInstr && !RegWrite && !MemRead && !MemWrite && !Branch &&
              !CsrEnable && PCSelect == `PC_PLUS4);
        tb_count(ok);
        $fdisplay(tb_out, "  [%s] illegal %0s (0x%08h): IllegalInstr=%b RegWrite=%b MemRead=%b MemWrite=%b Branch=%b Csr=%b PC=%b",
                  ok ? "PASS" : "FAIL", name, instr, IllegalInstr, RegWrite, MemRead, MemWrite, Branch,
                  CsrEnable, PCSelect);
    end
endtask

initial begin
    tb_begin("cpu_control_tb", "cpu_control (main_control + alu_control)",
             "complete 20-bit control vector for 27 representative instructions, and rejection of 14 invalid encodings (IllegalInstr = 1, no register / memory / CSR write, no branch)");
    tb_watchdog(100000);

    tb_section("Control vector = {RegWrite ALUSrcA ALUSrc MemRead MemWrite Branch | WBSelect | PCSelect | ALUControl | Csr Ecall Ebreak Mret Illegal}");

    tb_test("ALU instructions (R-type and I-type)",
            "add sub sra sltu addi xori slli srai addi(-1024)",
            "RegWrite = 1, ALU write-back, ALU operation from funct3/funct7");
    //                    RW SA S MR MW B   WB       PC          ALU         C E B M I
    check(32'h00b50633, 6'b1_0_0_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "add");
    check(32'h40b50633, 6'b1_0_0_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_SUB,  5'b0_0_0_0_0, "sub");
    check(32'h40b55633, 6'b1_0_0_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_SRA,  5'b0_0_0_0_0, "sra");
    check(32'h00b53633, 6'b1_0_0_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_SLTU, 5'b0_0_0_0_0, "sltu");
    check(32'h00150513, 6'b1_0_1_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "addi");
    check(32'hfff54513, 6'b1_0_1_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_XOR,  5'b0_0_0_0_0, "xori");
    check(32'h00351513, 6'b1_0_1_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_SLL,  5'b0_0_0_0_0, "slli");
    check(32'h40355513, 6'b1_0_1_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_SRA,  5'b0_0_0_0_0, "srai");
    check(32'hc0050513, 6'b1_0_1_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "addi -1024");

    tb_test("Loads and stores",
            "lw lbu sw sb",
            "address = rs1 + imm (ADD); loads write back memory data; stores do not write a register");
    check(32'h00812583, 6'b1_0_1_1_0_0, `WB_MEM, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "lw");
    check(32'h00054583, 6'b1_0_1_1_0_0, `WB_MEM, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "lbu");
    check(32'h00b12423, 6'b0_0_1_0_1_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "sw");
    check(32'hfec40fa3, 6'b0_0_1_0_1_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "sb");

    tb_test("Control transfers and upper immediates",
            "beq bltu jal jalr lui auipc",
            "branches compare with SUB; jumps write PC+4; LUI writes the immediate; AUIPC adds PC");
    check(32'h00b50463, 6'b0_0_0_0_0_1, `WB_ALU, `PC_BRANCH, `ALU_SUB,  5'b0_0_0_0_0, "beq");
    check(32'h00b56463, 6'b0_0_0_0_0_1, `WB_ALU, `PC_BRANCH, `ALU_SUB,  5'b0_0_0_0_0, "bltu");
    check(32'h008000ef, 6'b1_0_0_0_0_0, `WB_PC4, `PC_JAL,    `ALU_ADD,  5'b0_0_0_0_0, "jal");
    check(32'h00008067, 6'b1_0_1_0_0_0, `WB_PC4, `PC_JALR,   `ALU_ADD,  5'b0_0_0_0_0, "jalr");
    check(32'h123452b7, 6'b1_0_0_0_0_0, `WB_IMM, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "lui");
    check(32'hfffff517, 6'b1_1_1_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "auipc");

    tb_test("System and fence instructions",
            "fence fence.i ecall ebreak mret wfi csrrw csrrsi",
            "no write except the CSR instructions; ECALL / EBREAK / MRET flags set");
    check(32'h0ff0000f, 6'b0_0_0_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "fence");
    check(32'h0000100f, 6'b0_0_0_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "fence.i");
    check(32'h00000073, 6'b0_0_0_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_1_0_0_0, "ecall");
    check(32'h00100073, 6'b0_0_0_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_1_0_0, "ebreak");
    check(32'h30200073, 6'b0_0_0_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_1_0, "mret");
    check(32'h10500073, 6'b0_0_0_0_0_0, `WB_ALU, `PC_PLUS4,  `ALU_ADD,  5'b0_0_0_0_0, "wfi");
    check(32'h30029573, 6'b1_0_0_0_0_0, `WB_CSR, `PC_PLUS4,  `ALU_ADD,  5'b1_0_0_0_0, "csrrw");
    check(32'h30446073, 6'b1_0_0_0_0_0, `WB_CSR, `PC_PLUS4,  `ALU_ADD,  5'b1_0_0_0_0, "csrrsi");

    // ---------------- illegal encodings ----------------
    tb_test("Illegal encodings are rejected",
            "14 encodings that are not valid RV32I / custom-0 instructions",
            "IllegalInstr = 1, no register / memory / CSR write, no branch, PCSelect = PC+4");
    check_illegal(32'h0000700b, "custom-0 funct3=7");
    check_illegal(32'h00000000, "all zeros");
    check_illegal(32'hffffffff, "all ones");
    check_illegal(32'h02b50633, "mul (M ext)");
    check_illegal(32'h40b51633, "sll funct7=0x20");
    check_illegal(32'h40351513, "slli funct7=0x20");
    check_illegal(32'h20355513, "srai bad funct7");
    check_illegal(32'h00813583, "ld (RV64)");
    check_illegal(32'h00b13423, "sd (RV64)");
    check_illegal(32'h00b52463, "branch f3=010");
    check_illegal(32'h00009067, "jalr f3=001");
    check_illegal(32'h3002c573, "system f3=100");
    check_illegal(32'h10200073, "sret");
    check_illegal(32'h0000200f, "misc-mem f3=010");

    tb_finish;
end

endmodule
