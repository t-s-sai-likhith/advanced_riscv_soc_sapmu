`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: custom_unit ISQRT corner cases (driven like the CPU does:
// the instruction is held while stall = 1 and retires on the first
// cycle with stall = 0)
//
//  1  latency: exactly 17 cycles, stall released once, correct result
//  2  back-to-back isqrt (second starts the cycle after the first retires)
//  3  isqrt directly followed by single-cycle mac / crc16 / min / max
//  4  trap in the FIRST cycle: no stall, nothing starts; the re-executed
//     isqrt takes the full 17 cycles and gives the new (not a stale) result
//  5  reset in the middle of an isqrt: unit idle afterwards, the next
//     isqrt is complete and correct (no stale partial result)
//  6  with clock gating and operand isolation on and off (LOW_POWER = 1)
// ============================================================

module isqrt_corner_tb;

`include "tb_report.vh"

reg         clk = 0;
reg         reset;
reg         cg_en, iso_en;
reg         valid;
reg  [2:0]  funct3;
reg         funct7_0;
reg  [31:0] a, b, c;
reg         trap_taken;
wire [31:0] result;
wire        stall;

custom_unit #(.LOW_POWER(1)) dut (
    .clk(clk), .reset(reset), .cg_en(cg_en), .iso_en(iso_en),
    .valid(valid), .funct3(funct3), .funct7_0(funct7_0),
    .a(a), .b(b), .c(c), .trap_taken(trap_taken),
    .result(result), .stall(stall)
);

always #5 clk = ~clk;

integer cyc, k, mode;
reg [8*100-1:0] title;

always @(reset)
    tb_event("RESET", reset ? "reset asserted" : "reset released");

task check;
    input [31:0] got, exp;
    input [8*44-1:0] what;
    begin
        tb_count(got === exp);
        if (got === exp)
            $fdisplay(tb_out, "  [PASS] %0s = %0d", what, got);
        else
            $fdisplay(tb_out, "  [FAIL] %0s : expected %0d (0x%08h), actual %0d (0x%08h)   <-- at %t",
                      what, exp, exp, got, got, $time);
    end
endtask

function [31:0] ref_isqrt;            // independent model: integer search
    input [31:0] v;
    reg [32:0] r;
    begin
        r = 0;
        while ((r + 1) * (r + 1) <= v) r = r + 1;
        ref_isqrt = r[31:0];
    end
endfunction

task none;
    begin valid = 0; trap_taken = 0; funct3 = 0; funct7_0 = 0; a = 0; b = 0; c = 0; end
endtask

// run one isqrt to completion; returns cycles used and the result
reg [31:0] res;
task run_isqrt;
    input [31:0] v;
    begin
        @(negedge clk);
        valid = 1; funct3 = 3'b010; a = v; trap_taken = 0;
        cyc = 1;
        #1;
        while (stall) begin
            @(negedge clk); #1;
            cyc = cyc + 1;
        end
        res = result;                 // retires in this cycle
        $fdisplay(tb_out, "  [%t] isqrt(%0d) retired: result %0d after %0d cycles", $time, v, res, cyc);
    end
endtask

task single;                          // one single-cycle custom instruction
    input [2:0] f3;
    input       u;
    input [31:0] va, vb, vc;
    begin
        @(negedge clk);
        valid = 1; funct3 = f3; funct7_0 = u; a = va; b = vb; c = vc; trap_taken = 0;
        #1;
        if (stall) tb_fail_msg("single-cycle op stalls");
        res = result;
    end
endtask

reg [31:0] vals [0:5];

initial begin
    tb_begin("isqrt_corner_tb", "custom_unit (isqrt path, LOW_POWER = 1)",
             "isqrt driven like the CPU drives it (instruction held while stall = 1): 17-cycle latency, back-to-back, followed by single-cycle ops, trap in the first cycle, reset in the middle; repeated for all four combinations of clock gating and operand isolation");
    tb_watchdog(1000000);

    vals[0] = 0; vals[1] = 1; vals[2] = 2; vals[3] = 99; vals[4] = 1000000; vals[5] = 32'hFFFFFFFF;
    none;
    for (mode = 0; mode < 4; mode = mode + 1) begin
        cg_en = mode[0]; iso_en = mode[1];
        tb_section(mode == 0 ? "MODE 0 : clock gating OFF, operand isolation OFF" :
                   mode == 1 ? "MODE 1 : clock gating ON,  operand isolation OFF" :
                   mode == 2 ? "MODE 2 : clock gating OFF, operand isolation ON" :
                               "MODE 3 : clock gating ON,  operand isolation ON");
        reset = 1; @(negedge clk); @(negedge clk); reset = 0;

        // 1 latency + result
        $sformat(title, "mode %0d: latency and result (6 values)", mode);
        tb_test(title, "isqrt of 0, 1, 2, 99, 1000000, 0xFFFFFFFF",
                "17 cycles each; results 0, 1, 1, 9, 1000, 65535");
        for (k = 0; k < 6; k = k + 1) begin
            run_isqrt(vals[k]);
            check(cyc, 17, "isqrt latency");
            check(res, ref_isqrt(vals[k]), "isqrt result");
        end

        // 2 back to back
        $sformat(title, "mode %0d: back-to-back isqrt", mode);
        tb_test(title, "isqrt(12345678), next cycle isqrt(3513)", "3513 then 59, second also 17 cycles");
        run_isqrt(12345678);
        check(res, 3513, "first of two");
        run_isqrt(3513);
        check(cyc, 17, "second latency");
        check(res, 59, "second of two");

        // 3 followed by single-cycle ops (operands chosen independently)
        $sformat(title, "mode %0d: isqrt followed by single-cycle ops", mode);
        tb_test(title, "isqrt(2756), then mac 10+7*6, crc16(0xFFFF, 0x31), min(-5,52), maxu(-5,52)",
                "52, 52, 0x947E, -5, 0xFFFFFFFB; no stale isqrt value");
        run_isqrt(2756);
        check(res, 52, "isqrt 2756");
        single(3'b000, 0, 7, 6, 10);  check(res, 52, "mac 10 + 7*6");
        single(3'b001, 0, 32'hFFFF, 32'h31, 0); check(res, 32'h947E, "crc16");
        single(3'b011, 0, -5, 52, 0); check(res, -5, "min signed");
        single(3'b100, 1, -5, 52, 0); check(res, -5, "maxu (0xFFFFFFFB)");

        // 4 trap in the first cycle
        $sformat(title, "mode %0d: trap in the first isqrt cycle", mode);
        tb_test(title, "isqrt(400) with trap_taken = 1, 3 handler cycles, then isqrt(10000)",
                "no stall while trapped; re-executed isqrt takes 17 cycles and returns 100 (not 20)");
        @(negedge clk);
        valid = 1; funct3 = 3'b010; a = 32'd400; trap_taken = 1;
        tb_event("TRAP", "isqrt(400) issued together with trap_taken = 1");
        #1 check(stall, 0, "trapped isqrt does not stall");
        @(negedge clk);
        none;                          // handler runs ...
        repeat (3) @(negedge clk);
        run_isqrt(32'd10000);          // ... then the isqrt is re-executed
        check(cyc, 17, "re-executed isqrt: full latency");
        check(res, 100, "re-executed isqrt: new result (not 20)");

        // 5 reset in the middle
        $sformat(title, "mode %0d: reset in the middle of an isqrt", mode);
        tb_test(title, "isqrt(123456), reset after 6 cycles, then isqrt(49)",
                "unit idle after reset (stall = 0); isqrt(49) = 7 in 17 cycles");
        @(negedge clk);
        valid = 1; funct3 = 3'b010; a = 32'd123456; trap_taken = 0;
        repeat (6) @(negedge clk);
        none;
        reset = 1; @(negedge clk); reset = 0;
        #1 check(stall, 0, "idle after reset");
        run_isqrt(32'd49);
        check(cyc, 17, "after reset: full latency");
        check(res, 7, "after reset: correct result");
        @(negedge clk); none;
    end

    tb_finish;
end

endmodule
