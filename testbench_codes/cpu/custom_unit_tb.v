`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: custom_unit  (mac, crc16, isqrt, min/minu, max/maxu)
//
//  * 2000 random operand sets per single-cycle instruction, checked
//    against reference expressions written independently here
//  * isqrt: edge values + 300 random values, each checked against a
//    reference square root AND for the exact latency (17 cycles)
//  * an isqrt cancelled by a trap in its first cycle does not start
//  * operand isolation: with iso_en = 1 and no custom instruction,
//    the function blocks see only zeros (result = 0 for mac)
// ============================================================

module custom_unit_tb;

`include "tb_report.vh"

reg         clk = 1'b0;
reg         reset;
reg         valid;
reg  [2:0]  funct3;
reg         funct7_0;
reg  [31:0] a, b, c;
reg         trap_taken;
reg         iso_en;
wire [31:0] result;
wire        stall;

always #5 clk = ~clk;

custom_unit #(.LOW_POWER(1)) dut (
    .clk(clk), .reset(reset), .cg_en(1'b1), .iso_en(iso_en),
    .valid(valid), .funct3(funct3), .funct7_0(funct7_0),
    .a(a), .b(b), .c(c), .trap_taken(trap_taken),
    .result(result), .stall(stall)
);

integer i, n, grp_fail;
integer op_fail [0:6];
reg     verbose_isqrt;

always @(reset)
    tb_event("RESET", reset ? "reset asserted" : "reset released");

// counted check, printed on failure (with the operands)
task check;
    input [31:0] got, exp;
    input [8*24-1:0] what;
    begin
        tb_count(got === exp);
        if (got !== exp) begin
            grp_fail = grp_fail + 1;
            $fdisplay(tb_out, "  [FAIL] %0s: a=0x%08h b=0x%08h c=0x%08h -> got 0x%08h, expected 0x%08h   <-- at %t",
                      what, a, b, c, got, exp, $time);
        end
    end
endtask

// ---------------- reference models ----------------
function [15:0] ref_crc;
    input [15:0] crc;
    input [7:0]  data;
    integer k;
    reg [15:0] r;
    begin
        r = crc ^ data;
        for (k = 0; k < 8; k = k + 1)
            if (r[0]) r = (r >> 1) ^ 16'hA001;
            else      r = r >> 1;
        ref_crc = r;
    end
endfunction

function [31:0] ref_isqrt;              // binary search: largest r with r*r <= v
    input [31:0] v;
    reg [32:0] lo, hi, mid;
    begin
        lo = 0;
        hi = 65536;
        while (hi - lo > 1) begin
            mid = (lo + hi) >> 1;
            if (mid * mid <= v) lo = mid;
            else                hi = mid;
        end
        ref_isqrt = lo[31:0];
    end
endfunction

task run_isqrt;
    input [31:0] v;
    integer cyc;
    time    t_start;
    begin
        @(negedge clk);
        valid = 1'b1; funct3 = 3'b010; a = v; cyc = 1;
        t_start = $time;
        #1;
        while (stall) begin
            @(negedge clk);
            cyc = cyc + 1;
        end
        check(result, ref_isqrt(v), "isqrt");
        tb_count(cyc == 17);
        if (cyc != 17) begin
            grp_fail = grp_fail + 1;
            $fdisplay(tb_out, "  [FAIL] isqrt(%0d) took %0d cycles, expected 17", v, cyc);
        end
        if (verbose_isqrt)
            $fdisplay(tb_out, "  [%s] isqrt(%0d = 0x%08h) = %0d (reference %0d); started %t, stall released after %0d cycles (expected 17)",
                      (result === ref_isqrt(v) && cyc == 17) ? "PASS" : "FAIL", v, v, result, ref_isqrt(v), t_start, cyc);
        @(negedge clk);                 // the retiring cycle's edge
        valid = 1'b0;
    end
endtask

initial begin
    tb_begin("custom_unit_tb", "custom_unit (LOW_POWER = 1)",
             "custom-0 instructions mac (c + a*b), crc16 (one CRC-16/MODBUS byte step), min/max signed and unsigned on 2000 random operand sets each; isqrt result and exact 17-cycle latency; operand isolation; isqrt cancelled by a trap in its first cycle");
    tb_watchdog(2000000);

    reset = 1'b1; valid = 0; funct3 = 0; funct7_0 = 0; a = 0; b = 0; c = 0;
    trap_taken = 0; iso_en = 1;
    repeat (2) @(posedge clk);
    #1 reset = 1'b0;

    // ---------------- single-cycle instructions ----------------
    tb_test("Single-cycle instructions: 2000 operand sets each",
            "random a, b, c (first 8 sets: corner values 0xFFFFFFFF / 0x80000000 and 0 / 0x7FFFFFFF)",
            "mac = c + a*b, crc16 = CRC step of b[7:0] on a[15:0], min / max / minu / maxu; never stalls");
    grp_fail = 0;
    valid = 1'b1;
    for (i = 0; i < 2000; i = i + 1) begin
        a = $random; b = $random; c = $random;
        if (i < 8) begin                    // corner values
            a = (i & 1) ? 32'h8000_0000 : 32'hFFFF_FFFF;
            b = (i & 2) ? 32'h7FFF_FFFF : 32'h0000_0000;
        end
        funct7_0 = 0;
        funct3 = 3'b000; #1 check(result, c + a * b, "mac");
        if (i < 2) $fdisplay(tb_out, "  sample: mac   a=0x%08h b=0x%08h c=0x%08h -> 0x%08h", a, b, c, result);
        funct3 = 3'b001; #1 check(result, {16'b0, ref_crc(a[15:0], b[7:0])}, "crc16");
        if (i < 2) $fdisplay(tb_out, "  sample: crc16 crc=0x%04h byte=0x%02h -> 0x%08h", a[15:0], b[7:0], result);
        funct3 = 3'b011; #1 check(result, ($signed(a) < $signed(b)) ? a : b, "min");
        funct3 = 3'b100; #1 check(result, ($signed(a) < $signed(b)) ? b : a, "max");
        funct7_0 = 1;
        funct3 = 3'b011; #1 check(result, (a < b) ? a : b, "minu");
        if (i < 2) $fdisplay(tb_out, "  sample: minu  a=0x%08h b=0x%08h -> 0x%08h", a, b, result);
        funct3 = 3'b100; #1 check(result, (a < b) ? b : a, "maxu");
        check({31'b0, stall}, 32'b0, "no stall");
    end
    $fdisplay(tb_out, "  single-cycle instructions : 6 x 2000 random operand sets + stall check -> %0d failures", grp_fail);

    // ---------------- operand isolation ----------------
    tb_test("Operand isolation",
            "valid = 0 (no custom instruction), iso_en = 1, non-zero a / b / c on the inputs",
            "function blocks see zeros: mac result 0, crc16 result = CRC step of (0, 0)");
    grp_fail = 0;
    valid = 1'b0; funct3 = 3'b000; a = 32'h1234_5678; b = 32'h9ABC_DEF0; c = 32'h1111_1111;
    #1 check(result, 32'b0, "isolated mac");
    $fdisplay(tb_out, "  isolated mac   result = 0x%08h (expected 0)", result);
    funct3 = 3'b001; #1 check(result, {16'b0, ref_crc(16'h0, 8'h0)}, "isolated crc");
    $fdisplay(tb_out, "  isolated crc16 result = 0x%08h (expected 0x%08h)", result, {16'b0, ref_crc(16'h0, 8'h0)});

    // ---------------- isqrt ----------------
    tb_test("isqrt edge values (result and latency)",
            "0, 1, 2, 3, 4, 0x80000000, 0xFFFE0000, 0xFFFE0001, 0xFFFFFFFF",
            "largest r with r*r <= v; stall for 16 cycles, result in cycle 17");
    grp_fail = 0;
    verbose_isqrt = 1;
    run_isqrt(32'd0);
    run_isqrt(32'd1);
    run_isqrt(32'd2);
    run_isqrt(32'd3);
    run_isqrt(32'd4);
    run_isqrt(32'h8000_0000);
    run_isqrt(32'hFFFE_0000);
    run_isqrt(32'hFFFE_0001);
    run_isqrt(32'hFFFF_FFFF);

    tb_test("isqrt on 300 random values",
            "300 random 32-bit values",
            "correct root and 17-cycle latency for every value");
    grp_fail = 0;
    verbose_isqrt = 0;
    for (n = 0; n < 300; n = n + 1)
        run_isqrt($random);
    $fdisplay(tb_out, "  isqrt: 300 random values -> %0d failures (results and latencies)", grp_fail);

    // back-to-back isqrt
    tb_test("Back-to-back isqrt",
            "isqrt(144) immediately followed by isqrt(169)",
            "12 and 13, each with 17 cycles");
    grp_fail = 0;
    verbose_isqrt = 1;
    run_isqrt(32'd144);
    run_isqrt(32'd169);

    // ---------------- isqrt cancelled by a trap in its first cycle ----------------
    tb_test("isqrt cancelled by a trap in its first cycle",
            "isqrt(10000) issued together with trap_taken = 1, then 3 idle cycles, then re-executed",
            "no stall (the PC must reach the handler), unit stays idle, the re-executed isqrt returns 100");
    grp_fail = 0;
    @(negedge clk);
    valid = 1'b1; funct3 = 3'b010; a = 32'd10000; trap_taken = 1'b1;
    tb_event("TRAP", "trap_taken = 1 in the first cycle of an isqrt");
    #1 check({31'b0, stall}, 32'b0, "no stall when trapped");   // PC must reach the handler
    $fdisplay(tb_out, "  stall during the trapped cycle = %b (expected 0)", stall);
    @(negedge clk);                         // trap: the CPU goes elsewhere
    valid = 1'b0; trap_taken = 1'b0; funct3 = 3'b000;
    repeat (3) @(negedge clk);
    tb_check(!(dut.sq_busy || dut.sq_done), "isqrt state machine did not start (sq_busy = 0, sq_done = 0)");
    run_isqrt(32'd10000);                   // re-executed after the trap: works
    tb_note("trap in the first cycle: isqrt not started, re-run OK");

    tb_finish;
end

endmodule
