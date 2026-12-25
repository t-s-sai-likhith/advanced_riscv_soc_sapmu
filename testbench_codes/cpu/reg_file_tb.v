`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: reg_file
//  - reset clears all registers
//  - write/read every register through both ports
//  - x0 ignores writes
//  - RegWrite = 0 blocks writes
//  - reads are asynchronous, writes happen on the clock edge
// The 32-register loops print one compact table instead of
// 96 separate lines; every failure is still reported.
// ============================================================

module reg_file_tb;

`include "tb_report.vh"

reg         clk = 0;
reg         reset;
reg  [4:0]  rs1, rs2, rd;
reg  [31:0] write_data;
reg         RegWrite;
wire [31:0] read_data1, read_data2;

reg_file dut (
    .clk(clk), .reset(reset), .cg_en(1'b1),
    .rs1(rs1), .rs2(rs2), .rd(rd),
    .write_data(write_data), .RegWrite(RegWrite),
    .read_data1(read_data1), .read_data2(read_data2)
);

always #5 clk = ~clk;

integer i;
reg [8*120-1:0] msg;

always @(reset)
    tb_event("RESET", reset ? "reset asserted (clears all 32 registers)" : "reset released");

// quiet check (counted, printed only on failure) and loud check
task expect_eq;
    input [31:0] got, expected;
    input [8*60-1:0] what;
    input loud;
    begin
        if (loud) begin
            $sformat(msg, "%0s", what);
            tb_check_eq(msg, got, expected);
        end else begin
            tb_count(got === expected);
            if (got !== expected)
                $fdisplay(tb_out, "  [FAIL] %0s : expected 0x%08h, actual 0x%08h   <-- at %t", what, expected, got, $time);
        end
    end
endtask

task write_reg;
    input [4:0]  r;
    input [31:0] v;
    begin
        @(negedge clk);
        rd = r; write_data = v; RegWrite = 1;
        @(negedge clk);
        RegWrite = 0;
    end
endtask

initial begin
    tb_begin("reg_file_tb", "reg_file",
             "32 x 32-bit register file with two asynchronous read ports and one synchronous write port: reset, all registers on both ports, x0 hard-wired to zero, RegWrite gating, write timing");
    tb_watchdog(100000);

    RegWrite = 0; rd = 0; rs1 = 0; rs2 = 0; write_data = 0;
    reset = 1;
    @(negedge clk); @(negedge clk);
    reset = 0;

    // After reset everything reads 0
    tb_test("Reset clears every register",
            "reset for two clock cycles, then read x0..x31 on port 1",
            "all 32 registers read 0x00000000");
    for (i = 0; i < 32; i = i + 1) begin
        rs1 = i; #1;
        $sformat(msg, "x%0d after reset", i);
        expect_eq(read_data1, 0, msg, 0);
    end
    $fdisplay(tb_out, "  x0..x31 read after reset: %0d of 32 are zero", 32 - tb_t_fail);

    // Write a unique pattern to every register
    tb_test("Write every register, read back on both ports",
            "write 0xA500_iiii (i = register number) to x0..x31; read port1 = xi, port2 = x(31-i)",
            "every register returns its own pattern; x0 reads 0 (write ignored)");
    for (i = 0; i < 32; i = i + 1)
        write_reg(i, 32'hA5000000 | (i << 8) | i);

    // Read back on both ports
    $fdisplay(tb_out, "   reg | port1 value   | reg | port2 value");
    for (i = 0; i < 32; i = i + 1) begin
        rs1 = i; rs2 = 31 - i; #1;
        $sformat(msg, "port1 read x%0d", i);
        expect_eq(read_data1, (i == 0) ? 0 : (32'hA5000000 | (i << 8) | i), msg, 0);
        $sformat(msg, "port2 read x%0d", 31 - i);
        expect_eq(read_data2, (31 - i == 0) ? 0 : (32'hA5000000 | ((31 - i) << 8) | (31 - i)), msg, 0);
        if (i < 4 || i > 27)
            $fdisplay(tb_out, "   x%2d | 0x%08h    | x%2d | 0x%08h", i, read_data1, 31 - i, read_data2);
        else if (i == 4)
            $fdisplay(tb_out, "   ... (x4..x27 checked silently, failures would be listed)");
    end

    // x0 stays zero
    tb_test("x0 is hard-wired to zero",
            "write 0xFFFFFFFF to x0, read x0 on both ports",
            "both ports read 0");
    write_reg(0, 32'hFFFFFFFF);
    rs1 = 0; rs2 = 0; #1;
    expect_eq(read_data1, 0, "x0 port1", 1);
    expect_eq(read_data2, 0, "x0 port2", 1);

    // RegWrite = 0 must not write
    tb_test("RegWrite = 0 blocks the write",
            "rd = x5, data 0x12345678, RegWrite = 0 over a clock edge",
            "x5 keeps 0xA5000505");
    @(negedge clk);
    rd = 5; write_data = 32'h12345678; RegWrite = 0;
    @(negedge clk);
    rs1 = 5; #1;
    expect_eq(read_data1, 32'hA5000505, "no write when RegWrite=0 (x5)", 1);

    // Write is synchronous: data visible only after the clock edge
    tb_test("Write is synchronous, read is asynchronous",
            "write 0xCAFEF00D to x7 and read x7 before and after the rising edge",
            "old value 0xA5000707 before the edge, 0xCAFEF00D after");
    @(negedge clk);
    rd = 7; write_data = 32'hCAFEF00D; RegWrite = 1; rs1 = 7;
    #1 expect_eq(read_data1, 32'hA5000707, "x7 old value before edge", 1);
    @(posedge clk); #1;
    expect_eq(read_data1, 32'hCAFEF00D, "x7 new value after edge", 1);
    RegWrite = 0;

    tb_finish;
end

endmodule
