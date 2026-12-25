`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: immediate_generator
// Uses real instruction encodings (checked against the
// RISC-V spec / GNU assembler) for every format.
// ============================================================

module immediate_generator_tb;

`include "tb_report.vh"

reg  [31:0] instruction;
wire [31:0] immediate;

immediate_generator dut (.instruction(instruction), .immediate(immediate));

task check;
    input [31:0] instr;
    input [31:0] expected;
    input [8*32-1:0] name;
    reg ok;
    begin
        instruction = instr;
        #1;
        ok = (immediate === expected);
        tb_count(ok);
        $fdisplay(tb_out, "  [%s] %0s", ok ? "PASS" : "FAIL", name);
        $fdisplay(tb_out, "         instr=0x%08h opcode=%b -> imm=0x%08h (%0d) | expected 0x%08h (%0d)",
                  instr, instr[6:0], immediate, $signed(immediate), expected, $signed(expected));
    end
endtask

initial begin
    tb_begin("immediate_generator_tb", "immediate_generator",
             "sign-extended immediate for the I, S, B, U and J instruction formats, using real assembler encodings including the most positive and most negative values; R-type has no immediate (0)");
    tb_watchdog(100000);

    tb_test("I-type (ADDI, LW, JALR): imm = sign-extend(instr[31:20])",
            "ADDI -1 / 2047 / -2048, LW +8 / -4, JALR 0",
            "12-bit immediate sign-extended to 32 bits");
    check(32'hfff00513, 32'hFFFFFFFF, "addi a0,zero,-1");
    check(32'h7ff00513, 32'h000007FF, "addi a0,zero,2047");
    check(32'h80000513, 32'hFFFFF800, "addi a0,zero,-2048");
    check(32'h00812583, 32'h00000008, "lw a1,8(sp)");
    check(32'hffc12583, 32'hFFFFFFFC, "lw a1,-4(sp)");
    check(32'h00008067, 32'h00000000, "jalr x0,0(ra)");

    tb_test("S-type (SB, SW): imm = {instr[31:25], instr[11:7]}",
            "store offsets -1, 8, 2047",
            "split immediate reassembled and sign-extended");
    check(32'hfec40fa3, 32'hFFFFFFFF, "sb a2,-1(s0)");
    check(32'h00b12423, 32'h00000008, "sw a1,8(sp)");
    check(32'h7eb12fa3, 32'h000007FF, "sw a1,2047(sp)");

    tb_test("B-type (BEQ): 13-bit even branch offset",
            "branch offsets -28, +8, +4094 (max), -4096 (min)",
            "{imm[12], imm[11], imm[10:5], imm[4:1], 0} sign-extended");
    check(32'hfeb502e3, 32'hFFFFFFE4, "beq a0,a1,-28");
    check(32'h00b50463, 32'h00000008, "beq a0,a1,+8");
    check(32'h7eb50fe3, 32'h00000FFE, "beq a0,a1,+4094");
    check(32'h80b50063, 32'hFFFFF000, "beq a0,a1,-4096");

    tb_test("U-type (LUI, AUIPC): imm = {instr[31:12], 12'b0}",
            "LUI 0x12345, AUIPC 0xfffff",
            "upper 20 bits, low 12 bits zero");
    check(32'h123452b7, 32'h12345000, "lui t0,0x12345");
    check(32'hfffff517, 32'hFFFFF000, "auipc a0,0xfffff");

    tb_test("J-type (JAL): 21-bit even jump offset",
            "jump offsets -32, +8, +1048574 (max), -1048576 (min)",
            "{imm[20], imm[10:1], imm[11], imm[19:12], 0} sign-extended");
    check(32'hfe1ff0ef, 32'hFFFFFFE0, "jal ra,-32");
    check(32'h008000ef, 32'h00000008, "jal ra,+8");
    check(32'h7ffff06f, 32'h000FFFFE, "jal x0,+1048574");
    check(32'h8000006f, 32'hFFF00000, "jal x0,-1048576");

    tb_test("R-type has no immediate",
            "add t0,t0,a0",
            "immediate = 0");
    check(32'h00a282b3, 32'h00000000, "add t0,t0,a0");

    tb_finish;
end

endmodule
