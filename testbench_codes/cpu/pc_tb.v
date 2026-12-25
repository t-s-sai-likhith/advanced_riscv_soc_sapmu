`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: pc
//  - synchronous reset loads RESET_PC (checked AFTER a clock edge)
//  - updates to next_pc every clock when enable = 1
//  - holds its value when enable = 0 (stall)
// Every change of the PC register is logged with its time.
// ============================================================

module pc_tb;

`include "tb_report.vh"

reg         clk = 0;
reg         reset;
reg         enable;
reg  [31:0] next_pc;
wire [31:0] current_pc;

pc dut (.clk(clk), .reset(reset), .enable(enable), .next_pc(next_pc), .current_pc(current_pc));

always #5 clk = ~clk;

// ---- signal logging ----
always @(reset)
    tb_event("RESET", reset ? "reset asserted (synchronous: takes effect at the next rising edge)" : "reset released");
always @(enable)
    $fdisplay(tb_out, "  [%t] enable = %b %0s", $time, enable, enable ? "(PC follows next_pc)" : "(stall: PC must hold)");
always @(current_pc)
    $fdisplay(tb_out, "  [%t] current_pc -> 0x%08h", $time, current_pc);

task expect_pc;
    input [31:0] expected;
    input [8*24-1:0] what;
    reg [8*120-1:0] msg;
    begin
        $sformat(msg, "%0s : current_pc", what);
        tb_check_eq(msg, current_pc, expected);
    end
endtask

initial begin
    tb_begin("pc_tb", "pc",
             "program-counter register: synchronous reset to 0, load of next_pc on every rising edge when enable = 1, hold when enable = 0, reset while running");
    tb_watchdog(100000);

    tb_test("Synchronous reset",
            "reset = 1, enable = 1, next_pc = 0x100",
            "after the rising edge the PC is 0x00000000 (reset wins over next_pc)");
    reset = 1; enable = 1; next_pc = 32'h00000100;
    @(posedge clk); #1;
    expect_pc(32'h0, "reset");

    tb_test("Sequential update and jump",
            "reset = 0; next_pc = 0x4, 0x8, then 0x400",
            "the PC takes next_pc at each rising edge");
    @(negedge clk);
    reset = 0; next_pc = 32'h4;
    @(posedge clk); #1;
    expect_pc(32'h4, "PC = 4");

    next_pc = 32'h8;
    @(posedge clk); #1;
    expect_pc(32'h8, "PC = 8");

    next_pc = 32'h00000400;                     // jump
    @(posedge clk); #1;
    expect_pc(32'h400, "jump to 0x400");

    tb_test("Stall (enable = 0)",
            "enable = 0, next_pc = 0x404, three clock edges",
            "the PC holds 0x400 during the stall, then loads 0x404 after enable = 1");
    enable = 0; next_pc = 32'h00000404;         // stall: must hold
    repeat (3) @(posedge clk);
    #1 expect_pc(32'h400, "hold while enable=0");

    enable = 1;
    @(posedge clk); #1;
    expect_pc(32'h404, "resume");

    tb_test("Reset while running",
            "reset = 1 while PC = 0x404",
            "PC = 0 after the next rising edge");
    reset = 1;                                   // reset while running
    @(posedge clk); #1;
    expect_pc(32'h0, "reset again");

    tb_finish;
end

endmodule
