`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// UNIT TEST: security_unit  (hardware shadow stack, DEPTH = 16)
//
//  1  reset state (protection ON by default)
//  2  nested calls/returns that match -> no violation
//  3  tampered return address        -> violation, trap, logged
//  4  return without a call (underflow) -> violation
//  5  overflow: 20-deep call chain, no false alarm
//  6  monitor mode: detect + count, but no trap
//  7  protection disabled: nothing checked or pushed
//  8  clear command
//  9  an instruction that does not complete changes nothing
// 10  CSR address decode
// ============================================================

module security_unit_tb;

`include "tb_report.vh"

reg         clk = 0;
reg         reset;
reg         is_call, is_ret;
reg  [31:0] call_link, ret_target;
reg         instr_retired, sec_trap_taken;
reg  [11:0] csr_addr;
reg         csr_we;
reg  [31:0] csr_wdata;
wire        fault_trap, fault_detect, csr_hit;
wire [31:0] csr_rdata;

security_unit #(.DEPTH(16)) dut (
    .clk(clk), .reset(reset),
    .is_call(is_call), .is_ret(is_ret), .call_link(call_link), .ret_target(ret_target),
    .instr_retired(instr_retired), .sec_trap_taken(sec_trap_taken),
    .fault_trap(fault_trap), .fault_detect(fault_detect),
    .csr_addr(csr_addr), .csr_we(csr_we), .csr_wdata(csr_wdata),
    .csr_hit(csr_hit), .csr_rdata(csr_rdata)
);

always #5 clk = ~clk;

reg quiet;                // suppresses the per-instruction log in long loops

always @(reset)
    tb_event("RESET", reset ? "reset asserted" : "reset released");

task check;
    input [31:0] got, expected;
    input [8*48-1:0] what;
    begin
        tb_check_eq(what, got, expected);
    end
endtask

task idle;
    begin
        is_call = 0; is_ret = 0; instr_retired = 0; sec_trap_taken = 0;
        csr_we = 0; call_link = 0; ret_target = 0;
    end
endtask

reg [31:0] v;

task read_csr;
    input  [11:0] a;
    output [31:0] d;
    begin
        csr_addr = a; #1 d = csr_rdata;
    end
endtask

// msecstat decoded
task show_stat;
    reg [31:0] s;
    begin
        read_csr(`CSR_MSECSTAT, s);
        $fdisplay(tb_out, "         msecstat = 0x%08h : depth %0d, overflowed %b, entries lost %0d", s, s[7:0], s[8], s[31:16]);
    end
endtask

task write_ctl;
    input [31:0] d;
    begin
        @(negedge clk);
        csr_addr = `CSR_MSECCTL; csr_wdata = d; csr_we = 1;
        $fdisplay(tb_out, "  [%t] CSR write msecctl = 0x%0h  (enable=%b trap=%b clear=%b)", $time, d, d[0], d[1], d[2]);
        @(negedge clk);
        idle;
    end
endtask

// One call instruction completing normally
task call;
    input [31:0] link;
    begin
        @(negedge clk);
        is_call = 1; call_link = link; instr_retired = 1;
        if (!quiet) $fdisplay(tb_out, "  [%t] CALL  link 0x%08h pushed", $time, link);
        @(negedge clk);
        idle;
    end
endtask

// One return instruction. Commits like the CPU does:
// a trapping violation commits through sec_trap_taken,
// otherwise the instruction retires normally.
reg seen_detect, seen_trap;
task ret;
    input [31:0] target;
    begin
        @(negedge clk);
        is_ret = 1; ret_target = target;
        #1;
        seen_detect = fault_detect;
        seen_trap   = fault_trap;
        if (!quiet)
            $fdisplay(tb_out, "  [%t] RET   to 0x%08h -> %0s", $time, target,
                      !fault_detect ? "matches the shadow stack" :
                      fault_trap ? "VIOLATION -> security trap (cause 24)" : "VIOLATION -> logged only (monitor mode)");
        if (fault_trap) sec_trap_taken = 1;
        else            instr_retired  = 1;
        @(negedge clk);
        idle;
    end
endtask

integer i, false_alarms;

initial begin
    tb_begin("security_unit_tb", "security_unit (shadow stack, DEPTH = 16)",
             "hardware shadow stack: reset state, matching nested calls, tampered return address, underflow, 20-deep overflow without false alarm, monitor mode, disabled mode, clear command, uncommitted instructions, CSR decode");
    tb_watchdog(100000);
    quiet = 0;
    idle; csr_addr = 0; csr_wdata = 0;
    reset = 1;
    @(negedge clk); @(negedge clk);
    reset = 0;

    // --------------------------------------------------------
    tb_test("Reset state",
            "read msecctl, msecstat, msecfaults after reset",
            "protection enabled with trap (msecctl = 3), empty stack, no faults");
    read_csr(`CSR_MSECCTL, v);    check(v, 32'h3, "msecctl (enable + trap)");
    read_csr(`CSR_MSECSTAT, v);   check(v, 0, "msecstat (empty)");
    read_csr(`CSR_MSECFAULTS, v); check(v, 0, "msecfaults");

    // --------------------------------------------------------
    tb_test("Nested matching calls / returns",
            "calls with links 0x100, 0x200, 0x300; returns to 0x300, 0x200, 0x100",
            "depth 3 after the calls, every return matches, depth back to 0, no fault");
    call(32'h100); call(32'h200); call(32'h300);
    read_csr(`CSR_MSECSTAT, v);   check(v[7:0], 3, "depth after 3 calls");
    ret(32'h300); check(seen_detect, 0, "return 3 ok");
    ret(32'h200); check(seen_detect, 0, "return 2 ok");
    ret(32'h100); check(seen_detect, 0, "return 1 ok");
    read_csr(`CSR_MSECSTAT, v);   check(v[7:0], 0, "depth back to 0");
    read_csr(`CSR_MSECFAULTS, v); check(v, 0, "no faults");

    // --------------------------------------------------------
    tb_test("Tampered return address (stack-smashing attack)",
            "call with link 0x444, return to 0xBAD",
            "violation detected and trap requested; msecexp = 0x444, msecgot = 0xBAD, counter 1, entry consumed");
    call(32'h0000_0444);
    ret(32'h0000_0BAD);
    check(seen_detect, 1, "violation detected");
    check(seen_trap,   1, "trap requested");
    read_csr(`CSR_MSECFAULTS, v); check(v, 1, "fault counter");
    read_csr(`CSR_MSECEXP, v);    check(v, 32'h444, "expected return address (msecexp)");
    read_csr(`CSR_MSECGOT, v);    check(v, 32'hBAD, "attempted return address (msecgot)");
    read_csr(`CSR_MSECSTAT, v);   check(v[7:0], 0, "entry consumed");

    // --------------------------------------------------------
    tb_test("Return without a matching call (underflow)",
            "return to 0x500 with an empty shadow stack",
            "violation, fault counter 2");
    ret(32'h0000_0500);
    check(seen_detect, 1, "underflow is a violation");
    read_csr(`CSR_MSECFAULTS, v); check(v, 2, "fault counter");

    // --------------------------------------------------------
    tb_test("Overflow: 20-deep call chain (compatible mode)",
            "20 calls (links 0x1000 + 4i), then the 20 matching returns",
            "depth saturates at 16, overflowed flag, 4 entries lost; no false alarm on any return");
    quiet = 1;
    for (i = 0; i < 20; i = i + 1) call(32'h1000 + 4*i);
    tb_note("20 calls executed (per-instruction log suppressed in this loop)");
    read_csr(`CSR_MSECSTAT, v);
    show_stat;
    check(v[7:0], 16, "depth saturates at 16");
    check(v[8], 1, "overflowed flag");
    check(v[31:16], 4, "4 entries lost");
    false_alarms = 0;
    for (i = 19; i >= 0; i = i - 1) begin
        ret(32'h1000 + 4*i);
        if (seen_detect) begin
            false_alarms = false_alarms + 1;
            $fdisplay(tb_out, "  [FAIL] false alarm on return %0d", i);
        end
    end
    quiet = 0;
    tb_check(false_alarms == 0, "20 returns, no false alarm (the 4 lost ones pass unchecked)");
    read_csr(`CSR_MSECSTAT, v);   check(v[31:16], 0, "lost count back to 0");
    read_csr(`CSR_MSECFAULTS, v); check(v, 2, "fault counter unchanged");

    // --------------------------------------------------------
    tb_test("Monitor mode (enable, no trap)",
            "msecctl = 1; call 0x600, return to 0x666",
            "violation detected and counted, but no trap");
    write_ctl(32'h1);
    call(32'h0000_0600);
    ret(32'h0000_0666);
    check(seen_detect, 1, "violation detected");
    check(seen_trap,   0, "no trap in monitor mode");
    read_csr(`CSR_MSECFAULTS, v); check(v, 3, "still counted");

    // --------------------------------------------------------
    tb_test("Protection disabled",
            "msecctl = 0; call 0x700, return to 0x777",
            "nothing pushed, nothing checked");
    write_ctl(32'h0);
    call(32'h0000_0700);
    read_csr(`CSR_MSECSTAT, v);   check(v[7:0], 0, "no push when disabled");
    ret(32'h0000_0777);
    check(seen_detect, 0, "no check when disabled");

    // --------------------------------------------------------
    tb_test("Clear command",
            "msecctl = 3, two calls, then msecctl = 7 (enable + trap + clear)",
            "stack and fault counter cleared, mode kept (msecctl reads 3)");
    write_ctl(32'h3);
    call(32'h800); call(32'h900);
    write_ctl(32'h7);                                  // enable + trap + clear
    read_csr(`CSR_MSECSTAT, v);   check(v, 0, "stack cleared");
    read_csr(`CSR_MSECFAULTS, v); check(v, 0, "faults cleared");
    read_csr(`CSR_MSECCTL, v);    check(v, 32'h3, "mode kept");

    // --------------------------------------------------------
    tb_test("Instruction that does not complete (e.g. interrupted)",
            "is_call = 1 with instr_retired = 0",
            "no push without commit");
    @(negedge clk);
    is_call = 1; call_link = 32'hA00; instr_retired = 0;
    tb_event("CALL", "call to link 0xA00 presented but NOT retired (interrupted)");
    @(negedge clk); idle;
    read_csr(`CSR_MSECSTAT, v);   check(v[7:0], 0, "no push without commit");

    // --------------------------------------------------------
    tb_test("CSR address decode",
            "csr_addr = msecctl, msecgot, 0x7FF, mstatus",
            "csr_hit only for the security CSRs");
    csr_addr = `CSR_MSECCTL;  #1 check(csr_hit, 1, "0x7C0 hit");
    csr_addr = `CSR_MSECGOT;  #1 check(csr_hit, 1, "0xFC3 hit");
    csr_addr = 12'h7FF;       #1 check(csr_hit, 0, "0x7FF not a security CSR");
    csr_addr = `CSR_MSTATUS;  #1 check(csr_hit, 0, "mstatus not a security CSR");

    tb_finish;
end

endmodule
