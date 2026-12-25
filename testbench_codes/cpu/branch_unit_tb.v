`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: branch_unit
// All 6 conditions on corner values + 300 random pairs,
// plus Branch = 0 and invalid funct3 must never branch.
// The corner-value results are printed as one truth table per
// condition (T = taken, . = not taken); random pairs report a
// summary plus every failure.
// ============================================================

module branch_unit_tb;

`include "tb_report.vh"

reg  [31:0] rs1_data, rs2_data;
reg  [2:0]  funct3;
reg         Branch;
wire        branch_taken;

branch_unit dut (
    .rs1_data(rs1_data), .rs2_data(rs2_data),
    .funct3(funct3), .Branch(Branch), .branch_taken(branch_taken)
);

integer i, f, k, grp_fail;
reg [8*6-1:0] row;
reg [31:0] corners [0:5];

function model;
    input [2:0]  f3;
    input [31:0] a, b;
    begin
        case (f3)
            3'b000:  model = (a == b);
            3'b001:  model = (a != b);
            3'b100:  model = ($signed(a) <  $signed(b));
            3'b101:  model = ($signed(a) >= $signed(b));
            3'b110:  model = (a <  b);
            3'b111:  model = (a >= b);
            default: model = 0;
        endcase
    end
endfunction

function [8*5-1:0] cond_name;
    input [2:0] f3;
    begin
        case (f3)
            3'b000:  cond_name = "BEQ  ";
            3'b001:  cond_name = "BNE  ";
            3'b100:  cond_name = "BLT  ";
            3'b101:  cond_name = "BGE  ";
            3'b110:  cond_name = "BLTU ";
            3'b111:  cond_name = "BGEU ";
            default: cond_name = "(inv)";
        endcase
    end
endfunction

task check;
    input        br;
    input [2:0]  f3;
    input [31:0] a, b;
    reg          expected;
    begin
        Branch = br; funct3 = f3; rs1_data = a; rs2_data = b;
        expected = br ? model(f3, a, b) : 1'b0;
        #1;
        tb_count(branch_taken === expected);
        if (branch_taken !== expected) begin
            grp_fail = grp_fail + 1;
            $fdisplay(tb_out, "  [FAIL] Branch=%b %s (funct3=%b) rs1=0x%08h rs2=0x%08h : taken=%b expected=%b",
                      br, cond_name(f3), f3, a, b, branch_taken, expected);
        end
    end
endtask

initial begin
    tb_begin("branch_unit_tb", "branch_unit",
             "branch decision for BEQ BNE BLT BGE BLTU BGEU on corner values and random pairs; Branch = 0 and the two invalid funct3 codes (010, 011) must never branch");
    tb_watchdog(1000000);

    corners[0] = 32'h00000000;
    corners[1] = 32'h00000001;
    corners[2] = 32'hFFFFFFFF;    // -1 / max unsigned
    corners[3] = 32'h7FFFFFFF;    // max signed
    corners[4] = 32'h80000000;    // min signed
    corners[5] = 32'h12345678;

    tb_section("Corner values: c0=0x00000000 c1=0x00000001 c2=0xFFFFFFFF (-1) c3=0x7FFFFFFF (max) c4=0x80000000 (min) c5=0x12345678");

    // Every condition on every corner pair
    tb_test("Every condition on every corner pair (8 x 36 pairs)",
            "funct3 = 000..111, rs1 / rs2 = all corner combinations, Branch = 1",
            "taken exactly as the reference model; invalid funct3 never taken");
    grp_fail = 0;
    for (f = 0; f < 8; f = f + 1) begin
        $fdisplay(tb_out, "  %s (funct3=%b)  rows = rs1 c0..c5, columns = rs2 c0..c5   (T taken, . not taken)",
                  cond_name(f[2:0]), f[2:0]);
        for (i = 0; i < 6; i = i + 1) begin
            row = "      ";
            for (k = 0; k < 6; k = k + 1) begin
                check(1'b1, f[2:0], corners[i], corners[k]);
                row = {row[8*5-1:0], branch_taken ? "T" : "."};
            end
            $fdisplay(tb_out, "     rs1=c%0d : %s", i, row);
        end
    end
    $fdisplay(tb_out, "  corner pairs: %0d checked, %0d failed", 8 * 36, grp_fail);

    // Random pairs
    tb_test("Random operand pairs (300 x 8 conditions)",
            "random rs1 / rs2 (every 4th pair uses rs2 = previous rs1)",
            "taken exactly as the reference model");
    grp_fail = 0;
    for (i = 0; i < 300; i = i + 1)
        for (f = 0; f < 8; f = f + 1)
            check(1'b1, f[2:0], $random, (i % 4 == 0) ? rs1_data : $random);
    $fdisplay(tb_out, "  random pairs: %0d checked, %0d failed", 300 * 8, grp_fail);

    // Branch = 0 never branches
    tb_test("Branch = 0 never branches",
            "rs1 = rs2 = 5 (would satisfy BEQ / BGE / BGEU), Branch = 0, all funct3",
            "branch_taken = 0 for every funct3");
    grp_fail = 0;
    for (f = 0; f < 8; f = f + 1) begin
        check(1'b0, f[2:0], 32'h5, 32'h5);
        $fdisplay(tb_out, "  [%s] Branch=0 %s : branch_taken = %b", (branch_taken === 1'b0) ? "PASS" : "FAIL",
                  cond_name(f[2:0]), branch_taken);
    end

    tb_finish;
end

endmodule
