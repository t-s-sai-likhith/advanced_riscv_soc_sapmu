`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// UNIT TEST: security_unit STRICT OVERFLOW MODE (msecctl[3])
//
//  1  msecctl / msecstat bit layout, strict off at reset
//  2  exact capacity (16 calls) in strict mode: no violation
//  3  17th call in strict trap mode: fault_trap, msecexp / msecgot,
//     and the TRAPPED call does not push (count stays 16, top unchanged)
//  4  the same call retried after switching to compatible mode: pushes,
//     overwrites the oldest entry (overflowed, lost = 1)
//  5  strict: return with an empty stack and lost entries -> violation,
//     the trapped return still pops the lost count (no double pop later)
//  6  strict + monitor mode: overflow counted, call executes (push)
//  7  an interrupt on a call / return (not retired, no security trap):
//     no push, no pop, no log
//  8  compatible mode identical to before: overflow never a violation
// ============================================================

module security_strict_tb;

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

integer i, n_trap;
reg [31:0] v;
reg quiet;

always @(reset)
    tb_event("RESET", reset ? "reset asserted" : "reset released");

task check;
    input [31:0] got, exp;
    input [8*60-1:0] what;
    begin
        tb_check_eq(what, got, exp);
    end
endtask

// quiet check for loops (printed only on failure)
task qcheck;
    input [31:0] got, exp;
    input [8*60-1:0] what;
    begin
        tb_count(got === exp);
        if (got !== exp)
            $fdisplay(tb_out, "  [FAIL] %0s : expected 0x%0h, actual 0x%0h   <-- at %t", what, exp, got, $time);
    end
endtask

task idle;
    begin
        is_call = 0; is_ret = 0; instr_retired = 0; sec_trap_taken = 0;
        csr_we = 0; call_link = 0; ret_target = 0;
    end
endtask

task rd;
    input  [11:0] a;
    output [31:0] d;
    begin csr_addr = a; #1 d = csr_rdata; end
endtask

task show_stat;
    reg [31:0] s;
    begin
        rd(`CSR_MSECSTAT, s);
        $fdisplay(tb_out, "         msecstat = 0x%08h : depth %0d, overflowed %b, strict-overflow seen %b, last violation = %s, lost %0d",
                  s, s[7:0], s[8], s[9], s[10] ? "overflow" : "return", s[31:16]);
    end
endtask

task ctl;
    input [31:0] d;
    begin
        @(negedge clk);
        csr_addr = `CSR_MSECCTL; csr_wdata = d; csr_we = 1;
        $fdisplay(tb_out, "  [%t] CSR write msecctl = 0x%0h  (enable=%b trap=%b clear=%b STRICT=%b)",
                  $time, d, d[0], d[1], d[2], d[3]);
        @(negedge clk);
        idle;
    end
endtask

// a call / return as the CPU presents it: kind 0 = retires,
// 1 = takes the security trap (if the unit asks for one), 2 = interrupted
task insn;
    input        call;
    input [31:0] addr;              // link (call) / target (return)
    input integer kind;
    begin
        @(negedge clk);
        is_call = call; is_ret = !call;
        call_link = addr; ret_target = addr;
        #1;
        if (!quiet)
            $fdisplay(tb_out, "  [%t] %s 0x%08h %0s -> %0s", $time, call ? "CALL link" : "RET  to  ", addr,
                      (kind == 2) ? "(interrupted, not retired)" : "",
                      (kind == 2) ? "no commit" : fault_trap ? "SECURITY TRAP" : fault_detect ? "violation logged (monitor)" : "ok");
        if (kind == 2)       begin instr_retired = 0; sec_trap_taken = 0; end
        else if (fault_trap) begin instr_retired = 0; sec_trap_taken = 1; end
        else                 begin instr_retired = 1; sec_trap_taken = 0; end
        @(negedge clk);
        idle;
    end
endtask

reg trapped;
task insn_t;                         // same, returns whether it trapped
    input        call;
    input [31:0] addr;
    begin
        @(negedge clk);
        is_call = call; is_ret = !call;
        call_link = addr; ret_target = addr;
        #1 trapped = fault_trap;
        if (!quiet)
            $fdisplay(tb_out, "  [%t] %s 0x%08h -> %0s", $time, call ? "CALL link" : "RET  to  ", addr,
                      trapped ? "SECURITY TRAP (exception 24)" : "ok");
        instr_retired = !trapped; sec_trap_taken = trapped;
        @(negedge clk);
        idle;
    end
endtask

initial begin
    tb_begin("security_strict_tb", "security_unit (strict overflow mode, msecctl[3])",
             "strict shadow-stack mode: exact 16-entry capacity, precise trap on the 17th call without a push, retry in compatible mode, unverifiable returns, monitor mode, interrupted calls/returns, unchanged compatible mode");
    tb_watchdog(100000);
    quiet = 0;
    idle; csr_addr = 0; csr_wdata = 0;
    reset = 1; repeat (2) @(negedge clk); reset = 0;

    // ---------------------------------------------- 1
    tb_test("Bit layout and reset value",
            "read msecctl, write 0xF (clear + strict + trap + enable)",
            "reset msecctl = 3 (strict off); after the write 0xB (clear bit self-clears), msecstat 0");
    rd(`CSR_MSECCTL, v); check(v, 32'h3, "msecctl reset (strict off)");
    ctl(32'hF);
    rd(`CSR_MSECCTL, v); check(v, 32'hB, "msecctl strict + trap + enable");
    rd(`CSR_MSECSTAT, v); check(v, 32'h0, "msecstat cleared");

    // ---------------------------------------------- 2
    tb_test("Exact capacity in strict mode",
            "16 calls (links 0x1000 + 4i)",
            "no trap; 16 entries, no overflow, no fault");
    quiet = 1;
    n_trap = 0;
    for (i = 0; i < 16; i = i + 1) begin
        insn_t(1, 32'h1000 + 4 * i);
        qcheck(trapped, 0, "call within capacity");
        n_trap = n_trap + trapped;
    end
    quiet = 0;
    $fdisplay(tb_out, "  16 calls executed, %0d trapped (expected 0)", n_trap);
    show_stat;
    rd(`CSR_MSECSTAT, v); check(v, 32'h10, "16 entries, no overflow");
    rd(`CSR_MSECFAULTS, v); check(v, 0, "no fault at exact capacity");

    // ---------------------------------------------- 3
    tb_test("17th call in strict trap mode",
            "call with link 0x2000 while the shadow stack is full",
            "precise trap BEFORE the call executes: no push (depth stays 16, top unchanged), msecexp = msecgot = 0x2000");
    insn_t(1, 32'h2000);
    check(trapped, 1, "17th call traps (strict)");
    show_stat;
    rd(`CSR_MSECSTAT, v); check(v, 32'h610, "count 16, ovf seen, last = overflow, not overflowed");
    rd(`CSR_MSECFAULTS, v); check(v, 1, "one violation");
    rd(`CSR_MSECEXP, v); check(v, 32'h2000, "msecexp = link that was not saved");
    rd(`CSR_MSECGOT, v); check(v, 32'h2000, "msecgot = call target");
    // the top must still be the 16th link: a matching return does not fault
    @(negedge clk); is_ret = 1; ret_target = 32'h1000 + 4 * 15; #1;
    check(fault_detect, 0, "top still the 16th entry (no push by the trapped call)");
    idle;

    // ---------------------------------------------- 4
    tb_test("Retry in compatible mode",
            "msecctl = 3 (compatible), retry the call to 0x2000, then return through all entries",
            "the call pushes and overwrites the oldest entry (lost 1, overflowed); all returns match");
    ctl(32'h3);                              // compatible, retry the call
    insn_t(1, 32'h2000);
    check(trapped, 0, "retried call accepted in compatible mode");
    show_stat;
    rd(`CSR_MSECSTAT, v); check(v, 32'h0001_0710, "lost 1, overflowed, count 16");
    insn_t(0, 32'h2000);
    check(trapped, 0, "return to the retried call matches");
    quiet = 1;
    for (i = 14; i >= 0; i = i - 1) begin
        insn_t(0, 32'h1000 + 4 * (i + 1));  // entries 15..1 (entry 0 was overwritten)
        qcheck(trapped, 0, "matching returns");
    end
    quiet = 0;
    tb_note("15 further returns to entries 15..1 executed (logged silently, failures listed)");
    rd(`CSR_MSECSTAT, v); check(v[7:0], 8'd0, "stack empty");
    check(v[31:16], 16'd1, "one entry lost");

    // ---------------------------------------------- 5
    tb_test("Strict mode: unverifiable returns",
            "msecctl = 0xB (strict); return to the lost entry 0x1000, then another return with nothing left",
            "both trap; the first consumes the lost count (no double pop later); 3 violations in total");
    ctl(32'hB);                              // strict again (no clear)
    insn_t(0, 32'h1000);                     // the lost entry: unverifiable
    check(trapped, 1, "strict: empty return with lost entries traps");
    rd(`CSR_MSECSTAT, v); check(v[31:16], 16'd0, "trapped return consumed the lost entry");
    check(v[10], 1'b0, "last violation = return");
    insn_t(0, 32'h1000);                     // nothing left at all
    check(trapped, 1, "strict: empty return traps");
    rd(`CSR_MSECFAULTS, v); check(v, 3, "3 violations so far");

    // ---------------------------------------------- 6
    tb_test("Strict + monitor mode",
            "msecctl = 0xD (clear, strict, enable, no trap), 17 calls",
            "the overflow is counted but the call executes (push, lost 1)");
    ctl(32'hD);                              // clear, strict, enable, MONITOR
    quiet = 1;
    for (i = 0; i < 17; i = i + 1) insn(1, 32'h3000 + 4 * i, 0);
    quiet = 0;
    tb_note("17 calls executed");
    show_stat;
    rd(`CSR_MSECFAULTS, v); check(v, 1, "monitor: overflow counted");
    rd(`CSR_MSECSTAT, v); check(v, 32'h0001_0710, "monitor: call executed (lost 1, overflowed)");

    // ---------------------------------------------- 7
    tb_test("Interrupted call / return",
            "msecctl = 0xF; interrupted call, normal call, interrupted bad return, matching return",
            "an instruction that is not retired neither pushes nor pops nor logs");
    ctl(32'hF);                              // clear, strict, trap
    insn(1, 32'h4000, 2);                    // interrupted call
    rd(`CSR_MSECSTAT, v); check(v, 32'h0, "interrupted call: no push");
    insn(1, 32'h4000, 0);
    insn(0, 32'h4444, 2);                    // interrupted (bad) return
    rd(`CSR_MSECSTAT, v); check(v, 32'h1, "interrupted return: no pop");
    rd(`CSR_MSECFAULTS, v); check(v, 0, "interrupted return: not logged");
    insn(0, 32'h4000, 0);
    rd(`CSR_MSECSTAT, v); check(v, 32'h0, "matching return pops");

    // ---------------------------------------------- 8
    tb_test("Compatible mode unchanged",
            "msecctl = 7 (clear, compatible), 20 calls and 20 returns",
            "no trap at all, no violation (lost entries let through, exactly the original behaviour)");
    ctl(32'h7);                              // clear, compatible
    quiet = 1;
    n_trap = 0;
    for (i = 0; i < 20; i = i + 1) begin
        insn_t(1, 32'h5000 + 4 * i);
        qcheck(trapped, 0, "compatible: deep calls never trap");
        n_trap = n_trap + trapped;
    end
    for (i = 19; i >= 0; i = i - 1) begin
        insn_t(0, 32'h5000 + 4 * i);
        qcheck(trapped, 0, "compatible: returns (lost ones let through)");
        n_trap = n_trap + trapped;
    end
    quiet = 0;
    $fdisplay(tb_out, "  20 calls + 20 returns, %0d traps (expected 0)", n_trap);
    rd(`CSR_MSECFAULTS, v); check(v, 0, "compatible: no violation");

    tb_finish;
end

endmodule
