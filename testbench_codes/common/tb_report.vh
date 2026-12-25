// =============================================================================
// tb_report.vh  -  common console / log-file reporting for every testbench
//
// `include "tb_report.vh" inside a testbench module (plain Verilog-2005, works
// in Vivado XSIM). Everything written with
//
//      $fdisplay(tb_out, "...", ...);
//
// appears in the Vivado Tcl console AND in <testbench>_console.log (the file is
// created in the simulation directory): tb_out is a multichannel descriptor,
// bit 0 = console, the other bit = the log file, so one call writes to both.
// The log file keeps the complete output even if the Tcl console truncates it.
//
//   tb_begin(name, dut, description)   header, $timeformat, opens the log file
//   tb_watchdog(limit_ns)              hang protection: if the simulation is
//                                      still running after limit_ns it reports
//                                      the test it was stuck in and finishes
//   tb_section(title)                  separator line + title
//   tb_test(title, stimulus, expected) starts "TEST n" (closes the previous one)
//   tb_check(ok, what)                 one self-check: [PASS] / [FAIL]
//   tb_check_eq(what, actual, expected)   same, with expected vs actual values
//                                      (hex and decimal) shown on failure
//   tb_note(text)                      indented explanation line
//   tb_event(kind, text)               time-stamped key event (RESET, STATE, ...)
//   tb_fail_msg(text)                  counts a failure found by custom logic
//   tb_finish                          per-test table, totals, simulated time,
//                                      verdict, then $finish
//
// The verdict line is "RESULT : PASS" or "RESULT : FAIL" (the regression
// scripts look for it). Individual checks are printed as "[PASS]" / "[FAIL]",
// so they can never be confused with the verdict.
// =============================================================================

integer        tb_out      = 1;      // console only until tb_begin opens the file
integer        tb_fd       = 0;
integer        tb_nchk     = 0;      // checks
integer        tb_npass    = 0;
integer        tb_nfail    = 0;
integer        tb_ntest    = 0;      // tests started
integer        tb_t_chk    = 0;      // checks in the current test
integer        tb_t_fail   = 0;      // failures in the current test
integer        tb_tests_failed = 0;
integer        tb_i;
reg            tb_done     = 1'b0;
reg   [63:0]   tb_wd_ns    = 64'd0;
reg [8*48-1:0]  tb_name    = "testbench";
reg [8*80-1:0]  tb_dut     = "";
reg [8*100-1:0] tb_title   = "(before the first test)";
reg [8*100-1:0] tb_last    = "(none)";
reg [8*120-1:0] tb_fname;

// per-test table for the summary (up to 96 tests)
reg [8*64-1:0] tb_ttitle [1:96];
integer        tb_tchk   [1:96];
integer        tb_tfail  [1:96];

task tb_line;
    begin
        $fdisplay(tb_out, "==============================================================================");
    end
endtask

task tb_thin;
    begin
        $fdisplay(tb_out, "------------------------------------------------------------------------------");
    end
endtask

// print text word-wrapped; the caller has already printed the label (indent = its width)
task tb_wrap(input integer indent, input [8*300-1:0] s);
    integer wi, wk, col, wlen, wmax;
    reg [7:0]      wc;
    reg [8*80-1:0] word;
    begin
        wmax = 78 - indent; col = 0; wlen = 0; word = 0;
        for (wi = 299; wi >= -1; wi = wi - 1) begin
            wc = (wi >= 0) ? s[8*wi +: 8] : 8'h20;          // a final space flushes the last word
            if (wc == 8'h20) begin
                if (wlen > 0) begin
                    if (col > 0 && col + 1 + wlen > wmax) begin
                        $fdisplay(tb_out, "");
                        for (wk = 0; wk < indent; wk = wk + 1) $fwrite(tb_out, " ");
                        col = 0;
                    end
                    if (col > 0) begin $fwrite(tb_out, " "); col = col + 1; end
                    $fwrite(tb_out, "%0s", word);
                    col = col + wlen; wlen = 0; word = 0;
                end
            end
            else if (wc != 8'h00) begin
                word = {word[8*79-1:0], wc};
                wlen = wlen + 1;
            end
        end
        $fdisplay(tb_out, "");
    end
endtask

// one numbered-free story line: what the testbench does (printed once, at the top)
task tb_story(input [8*300-1:0] text);
    begin
        $fwrite(tb_out, "   >  ");
        tb_wrap(6, text);
    end
endtask

task tb_begin(input [8*48-1:0] name, input [8*80-1:0] dut, input [8*300-1:0] desc);
    begin
        $timeformat(-9, 1, " ns", 12);
        tb_name = name;
        tb_dut  = dut;
        $sformat(tb_fname, "%0s_console.log", name);
        tb_fd  = $fopen(tb_fname);
        tb_out = (tb_fd != 0) ? (tb_fd | 1) : 1;
        tb_line;
        $fdisplay(tb_out, " TESTBENCH : %0s", name);
        $fdisplay(tb_out, " DUT       : %0s", dut);
        $fwrite(tb_out,   " PURPOSE   : ");
        tb_wrap(13, desc);
        $fdisplay(tb_out, " LOG FILE  : %0s  (same text as this console)", tb_fname);
        $fdisplay(tb_out, " TIME UNIT : ns (all time stamps are simulation time)");
        $fdisplay(tb_out, " HOW TO READ THIS OUTPUT");
        $fdisplay(tb_out, "   [ time ] >> KIND : text   something happened at that time (reset, mode change, e-stop, ...)");
        $fdisplay(tb_out, "   [PASS] / [FAIL] ...       one self-check, with the value it checked");
        $fdisplay(tb_out, "   => TEST n PASSED/FAILED   verdict of one test (input, expected result, then the checks)");
        tb_line;
    end
endtask

task tb_watchdog(input [63:0] limit_ns);
    begin
        tb_wd_ns = limit_ns;
        $fdisplay(tb_out, " watchdog  : the simulation is stopped if it is still running at %0d ns", limit_ns);
    end
endtask

task tb_section(input [8*100-1:0] title);
    begin
        $fdisplay(tb_out, "");
        tb_thin;
        $fdisplay(tb_out, " %0s", title);
        tb_thin;
    end
endtask

// close the running test: one line with its result
task tb_end_test;
    begin
        if (tb_ntest > 0 && tb_ntest <= 96) begin
            tb_tchk[tb_ntest]  = tb_t_chk;
            tb_tfail[tb_ntest] = tb_t_fail;
        end
        if (tb_ntest > 0) begin
            if (tb_t_fail == 0)
                $fdisplay(tb_out, "  => TEST %0d PASSED (%0d checks)", tb_ntest, tb_t_chk);
            else begin
                $fdisplay(tb_out, "  => TEST %0d FAILED (%0d of %0d checks failed)", tb_ntest, tb_t_fail, tb_t_chk);
                tb_tests_failed = tb_tests_failed + 1;
            end
        end
        tb_t_chk  = 0;
        tb_t_fail = 0;
    end
endtask

task tb_test(input [8*100-1:0] title, input [8*200-1:0] stim, input [8*200-1:0] expect);
    begin
        tb_end_test;
        tb_ntest = tb_ntest + 1;
        tb_title = title;
        if (tb_ntest <= 96) tb_ttitle[tb_ntest] = title;
        $fdisplay(tb_out, "");
        tb_thin;
        $fdisplay(tb_out, " TEST %0d : %0s", tb_ntest, title);
        $fwrite(tb_out,   "   input    : ");
        tb_wrap(14, stim);
        $fwrite(tb_out,   "   expected : ");
        tb_wrap(14, expect);
        $fdisplay(tb_out, "   started  : %t", $time);
        tb_thin;
    end
endtask

task tb_count(input ok);
    begin
        tb_nchk  = tb_nchk + 1;
        tb_t_chk = tb_t_chk + 1;
        if (ok) tb_npass = tb_npass + 1;
        else begin
            tb_nfail  = tb_nfail + 1;
            tb_t_fail = tb_t_fail + 1;
        end
    end
endtask

task tb_check(input ok, input [8*120-1:0] what);
    begin
        tb_count(ok);
        if (ok) $fdisplay(tb_out, "  [PASS] %0s", what);
        else    $fdisplay(tb_out, "  [FAIL] %0s   <-- check failed at %t", what, $time);
    end
endtask

task tb_check_eq(input [8*120-1:0] what, input [63:0] act, input [63:0] exp);
    begin
        tb_count(act === exp);
        if (act === exp)
            $fdisplay(tb_out, "  [PASS] %0s = 0x%0h (%0d)", what, act, act);
        else
            $fdisplay(tb_out, "  [FAIL] %0s : expected 0x%0h (%0d), actual 0x%0h (%0d)   <-- at %t",
                      what, exp, exp, act, act, $time);
    end
endtask

task tb_fail_msg(input [8*160-1:0] text);
    begin
        tb_count(1'b0);
        $fdisplay(tb_out, "  [FAIL] %0s   <-- at %t", text, $time);
    end
endtask

task tb_note(input [8*200-1:0] text);
    begin
        $fdisplay(tb_out, "         %0s", text);
    end
endtask

task tb_event(input [8*16-1:0] kind, input [8*160-1:0] text);
    begin
        tb_last = text;
        $fdisplay(tb_out, "  [%t] >> %0s : %0s", $time, kind, text);
    end
endtask

task tb_finish;
    begin
        tb_end_test;
        tb_done = 1'b1;
        $fdisplay(tb_out, "");
        tb_line;
        $fdisplay(tb_out, " SUMMARY : %0s   (DUT: %0s)", tb_name, tb_dut);
        tb_thin;
        if (tb_ntest > 0) begin
            $fdisplay(tb_out, "   #   result  checks  test");
            for (tb_i = 1; tb_i <= tb_ntest && tb_i <= 96; tb_i = tb_i + 1)
                $fdisplay(tb_out, "  %3d   %s    %4d   %0s", tb_i,
                          (tb_tfail[tb_i] == 0) ? "PASS" : "FAIL", tb_tchk[tb_i], tb_ttitle[tb_i]);
            tb_thin;
        end
        $fdisplay(tb_out, "  tests run        : %0d  (%0d passed, %0d failed)",
                  tb_ntest, tb_ntest - tb_tests_failed, tb_tests_failed);
        $fdisplay(tb_out, "  checks performed : %0d  (%0d passed, %0d failed)", tb_nchk, tb_npass, tb_nfail);
        $fdisplay(tb_out, "  simulation time  : %t", $time);
        $fdisplay(tb_out, "  log file         : %0s", tb_fname);
        if (tb_nfail == 0 && tb_nchk > 0)
            $fdisplay(tb_out, "  VERDICT          : every check passed - the design behaved exactly as expected");
        else if (tb_nchk == 0)
            $fdisplay(tb_out, "  VERDICT          : no check was executed - this run tested nothing");
        else
            $fdisplay(tb_out, "  VERDICT          : %0d check(s) FAILED - read the [FAIL] lines above (expected vs actual)", tb_nfail);
        tb_line;
        if (tb_nfail == 0 && tb_nchk > 0)
            $fdisplay(tb_out, " RESULT : PASS");
        else if (tb_nchk == 0)
            $fdisplay(tb_out, " RESULT : FAIL  (no check was executed)");
        else
            $fdisplay(tb_out, " RESULT : FAIL  (%0d of %0d checks failed)", tb_nfail, tb_nchk);
        tb_line;
        if (tb_fd != 0) $fclose(tb_fd);
        tb_out = 1;
        $finish;
    end
endtask

// hang protection (armed by tb_watchdog)
initial begin : tb_watchdog_proc
    wait (tb_wd_ns != 0);
    #(tb_wd_ns);
    if (!tb_done) begin
        $fdisplay(tb_out, "");
        tb_line;
        $fdisplay(tb_out, " !! WATCHDOG : simulation still running at %t - it is stuck", $time);
        $fdisplay(tb_out, " !! stuck in : TEST %0d : %0s", tb_ntest, tb_title);
        $fdisplay(tb_out, " !! last key event : %0s", tb_last);
        tb_line;
        tb_count(1'b0);
        tb_finish;
    end
end
