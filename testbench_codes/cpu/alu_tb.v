`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// UNIT TEST: alu
// Directed corner cases + 500 random vectors per operation,
// compared against a behavioural reference model.
// Console / log: header, one line per directed vector (with the
// reason it is interesting), one summary line per random group,
// every failure with expected vs actual, final summary.
// ============================================================

module alu_tb;

`include "tb_report.vh"

reg  [31:0] A, B;
reg  [3:0]  ALUControl;
wire [31:0] Result;
wire        Zero;

alu dut (.A(A), .B(B), .ALUControl(ALUControl), .Result(Result), .Zero(Zero));

integer op, n, grp_fail;

function [31:0] model;
    input [3:0]  op_f;
    input [31:0] a, b;
    begin
        case (op_f)
            `ALU_ADD:  model = a + b;
            `ALU_SUB:  model = a - b;
            `ALU_AND:  model = a & b;
            `ALU_OR:   model = a | b;
            `ALU_XOR:  model = a ^ b;
            `ALU_SLL:  model = a << b[4:0];
            `ALU_SRL:  model = a >> b[4:0];
            `ALU_SRA:  model = $signed(a) >>> b[4:0];
            `ALU_SLT:  model = ($signed(a) < $signed(b)) ? 1 : 0;
            `ALU_SLTU: model = (a < b) ? 1 : 0;
            default:   model = 0;
        endcase
    end
endfunction

function [8*4-1:0] op_name;
    input [3:0] o;
    begin
        case (o)
            `ALU_ADD:  op_name = "ADD ";
            `ALU_SUB:  op_name = "SUB ";
            `ALU_AND:  op_name = "AND ";
            `ALU_OR:   op_name = "OR  ";
            `ALU_XOR:  op_name = "XOR ";
            `ALU_SLL:  op_name = "SLL ";
            `ALU_SRL:  op_name = "SRL ";
            `ALU_SRA:  op_name = "SRA ";
            `ALU_SLT:  op_name = "SLT ";
            `ALU_SLTU: op_name = "SLTU";
            default:   op_name = "??? ";
        endcase
    end
endfunction

// apply one vector; verbose = 1 prints the vector even when it passes
task check;
    input [3:0]  op_t;
    input [31:0] a, b;
    input [31:0] expected;
    input        verbose;
    input [8*40-1:0] why;
    reg          ok;
    begin
        ALUControl = op_t; A = a; B = b;
        #1;
        ok = (Result === expected && Zero === (expected == 0));
        tb_count(ok);
        if (!ok) grp_fail = grp_fail + 1;
        if (verbose || !ok)
            $fdisplay(tb_out, "  [%s] %s A=0x%08h B=0x%08h -> Result=0x%08h Zero=%b | expected 0x%08h Zero=%b  %0s",
                      ok ? "PASS" : "FAIL", op_name(op_t), a, b, Result, Zero, expected, (expected == 0), why);
    end
endtask

initial begin
    tb_begin("alu_tb", "alu",
             "32-bit ALU, 10 operations: directed corner cases (wrap-around, shift amount = B[4:0], signed vs unsigned compare, Zero flag) and 500 random vectors per operation compared with a reference model");
    tb_watchdog(1000000);

    tb_section("ALUControl encoding used in this test");
    for (op = 0; op <= 9; op = op + 1)
        $fdisplay(tb_out, "   ALUControl = %b (%0d) : %s", op[3:0], op, op_name(op[3:0]));

    // ---------------- directed corner cases ----------------
    tb_test("Directed corner cases (16 vectors)",
            "hand-picked A / B pairs for every operation",
            "Result = reference model; Zero = 1 exactly when Result = 0");
    grp_fail = 0;
    check(`ALU_ADD,  32'h7FFFFFFF, 32'h1,        32'h80000000, 1, "(signed overflow wraps)");
    check(`ALU_ADD,  32'hFFFFFFFF, 32'h1,        32'h0,        1, "(carry out lost, Zero = 1)");
    check(`ALU_SUB,  32'h0,        32'h1,        32'hFFFFFFFF, 1, "(0 - 1 = -1)");
    check(`ALU_SUB,  32'h5,        32'h5,        32'h0,        1, "(equal -> Zero = 1)");
    check(`ALU_SLL,  32'h1,        32'd31,       32'h80000000, 1, "(maximum shift)");
    check(`ALU_SLL,  32'h3,        32'd33,       32'h6,        1, "(only B[4:0] = 1 is used)");
    check(`ALU_SRL,  32'h80000000, 32'd31,       32'h1,        1, "(logical: zeros shifted in)");
    check(`ALU_SRA,  32'h80000000, 32'd31,       32'hFFFFFFFF, 1, "(arithmetic: sign copied)");
    check(`ALU_SRA,  32'h40000000, 32'd30,       32'h1,        1, "(positive operand)");
    check(`ALU_SLT,  32'hFFFFFFFF, 32'h1,        32'h1,        1, "(-1 < 1 signed)");
    check(`ALU_SLT,  32'h80000000, 32'h7FFFFFFF, 32'h1,        1, "(min < max signed)");
    check(`ALU_SLTU, 32'hFFFFFFFF, 32'h1,        32'h0,        1, "(0xFFFFFFFF is large unsigned)");
    check(`ALU_SLTU, 32'h0,        32'hFFFFFFFF, 32'h1,        1, "(0 < max unsigned)");
    check(`ALU_AND,  32'hF0F0F0F0, 32'h0FF00FF0, 32'h00F000F0, 1, "");
    check(`ALU_OR,   32'hF0F0F0F0, 32'h0FF00FF0, 32'hFFF0FFF0, 1, "");
    check(`ALU_XOR,  32'hFFFFFFFF, 32'hFFFFFFFF, 32'h0,        1, "(x ^ x = 0)");

    // ---------------- random vectors, one test per operation ----------------
    for (op = 0; op <= 9; op = op + 1) begin
        case (op)
            0: tb_test("Random vectors: ADD",  "500 random A/B pairs", "Result = A + B");
            1: tb_test("Random vectors: SUB",  "500 random A/B pairs", "Result = A - B");
            2: tb_test("Random vectors: AND",  "500 random A/B pairs", "Result = A & B");
            3: tb_test("Random vectors: OR",   "500 random A/B pairs", "Result = A | B");
            4: tb_test("Random vectors: XOR",  "500 random A/B pairs", "Result = A ^ B");
            5: tb_test("Random vectors: SLL",  "500 random A/B pairs", "Result = A << B[4:0]");
            6: tb_test("Random vectors: SRL",  "500 random A/B pairs", "Result = A >> B[4:0] (logical)");
            7: tb_test("Random vectors: SRA",  "500 random A/B pairs", "Result = A >>> B[4:0] (arithmetic)");
            8: tb_test("Random vectors: SLT",  "500 random A/B pairs", "Result = (A < B) signed ? 1 : 0");
            9: tb_test("Random vectors: SLTU", "500 random A/B pairs", "Result = (A < B) unsigned ? 1 : 0");
        endcase
        grp_fail = 0;
        for (n = 0; n < 500; n = n + 1) begin
            A = $random; B = $random;
            check(op[3:0], A, B, model(op[3:0], A, B), (n < 2), (n < 2) ? "(sample)" : "");
        end
        $fdisplay(tb_out, "  %s: 500 random vectors -> %0d passed, %0d failed (failures are listed above)",
                  op_name(op[3:0]), 500 - grp_fail, grp_fail);
    end

    tb_finish;
end

endmodule
