`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: instr_mem
//  - program file test_rv32i.mem is loaded with $readmemh
//  - word addressing (addr[1:0] ignored)
//  - unused locations read as NOP (ADDI x0, x0, 0)
//
// Expected words are the first instructions of
// programs/test_rv32i.lst:
//   0x00  000012b7   lui  t0, %hi(trap_handler)
//   0x04  99028293   addi t0, t0, %lo(trap_handler)
//   0x08  30529073   csrw mtvec, t0
// ============================================================

module instr_mem_tb;

`include "tb_report.vh"

reg  [31:0] addr;
wire [31:0] instruction;

instr_mem #(.INIT_FILE("test_rv32i.mem")) dut (.addr(addr), .instruction(instruction));

reg [8*120-1:0] msg;

task check;
    input [31:0] a, expected;
    input [8*24-1:0] what;
    begin
        addr = a;
        #1;
        $sformat(msg, "%0s : addr=0x%08h -> instruction", what, a);
        tb_check_eq(msg, instruction, expected);
    end
endtask

// reference copy of the program file, read independently
reg [31:0] ref_words [0:3];

initial begin
    tb_begin("instr_mem_tb", "instr_mem",
             "instruction memory loaded from test_rv32i.mem: word addressing (addr[1:0] ignored) and unused words reading as NOP (0x00000013)");
    tb_watchdog(100000);

    $readmemh("test_rv32i.mem", ref_words, 0, 3);
    tb_section("Reference: first words of test_rv32i.mem read independently with $readmemh");
    $fdisplay(tb_out, "   word 0 = 0x%08h, word 1 = 0x%08h, word 2 = 0x%08h", ref_words[0], ref_words[1], ref_words[2]);
    if (ref_words[0] === 32'hxxxxxxxx)
        tb_note("WARNING: the reference words are X - test_rv32i.mem is not in the simulation folder");

    tb_test("Program words and address decoding",
            "addresses 0x0, 0x4, 0x8, 0xA (unaligned) and 0xFFC (unused)",
            "words 0..2 of the program, 0xA reads word 2, unused word = NOP 0x00000013");
    check(32'h00000000, ref_words[0], "word 0");
    check(32'h00000004, ref_words[1], "word 1");
    check(32'h00000008, ref_words[2], "word 2");
    check(32'h0000000A, ref_words[2], "addr[1:0] ignored");
    check(32'h00000FFC, 32'h00000013, "unused = NOP");

    if (tb_nfail != 0)
        tb_note("NOTE: test_rv32i.mem must be in the simulation folder (add it to the Vivado project)");

    tb_finish;
end

endmodule
