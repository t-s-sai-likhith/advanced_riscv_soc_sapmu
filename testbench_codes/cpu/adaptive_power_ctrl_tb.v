`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: adaptive_power_ctrl (SAPMU)
//
// Every expected value is written down by hand from the specification
// (docs/SAPMU_ARCHITECTURE.md); mode-cycle and transition counters are
// compared with counts the testbench keeps itself from the outputs.
//
//   1  reset values, CSR map, pass-through while EN = 0
//   2  NORMAL with a reduced rate, NORMAL -> WARNING -> NORMAL (risk)
//   3  WARNING divider never slower than NORMAL (clamp), WARN_SLEEP
//   4  RISK = 3 stored as 2 -> CRITICAL (full rate, no sleep, wake)
//   5  hardware critical overrides software risk, acknowledge / recovery
//   6  simultaneous software risk + hardware fault: hardware wins
//   7  core events ignored without a core clock edge (divider / sleep)
//   8  safety event (level): set wins over acknowledge, captured asleep
//   9  ECC warning policy: threshold, two events in one cycle, window
//  10  sampling periods (normal / warning, clamp, invalid when 0)
//  11  CSR write needs a core edge; escalate is a 1-cycle pulse
//  12  disable from WARNING -> NORMAL (reason 8), flags cleared
//  13  LOCK freezes EN / LOCK / configuration, RISK + ack still work
//  14  mode-cycle counters and transition counter vs testbench counts
//
// Console: every mode transition is printed with the mode NAMES and
// the transition reason, every change of the sticky fault flags and
// every escalate pulse, so the log alone shows how the unit reacted.
// ============================================================

module adaptive_power_ctrl_tb;

`include "tb_report.vh"

reg         clk = 1'b0;
reg         reset;
reg         core_en;
reg  [11:0] csr_addr;
reg         csr_we;
reg  [31:0] csr_wdata;
wire        csr_hit;
wire [31:0] csr_rdata;
reg         ecc_corr_rf, ecc_corr_mem, ecc_unc, sec_fault, safety_evt;
reg  [1:0]  lp_div;

wire        active, sleep_allow, wake_req, period_valid, escalate;
wire [1:0]  mode, div_eff;
wire [31:0] period;

always #5 clk = ~clk;

adaptive_power_ctrl #(.ENABLE(1)) dut (
    .clk(clk), .reset(reset), .core_en(core_en),
    .csr_addr(csr_addr), .csr_we(csr_we), .csr_wdata(csr_wdata),
    .csr_hit(csr_hit), .csr_rdata(csr_rdata),
    .ecc_corr_rf(ecc_corr_rf), .ecc_corr_mem(ecc_corr_mem),
    .ecc_unc(ecc_unc), .sec_fault(sec_fault),
    .safety_evt(safety_evt), .lp_div(lp_div),
    .active(active), .mode(mode), .div_eff(div_eff),
    .sleep_allow(sleep_allow), .wake_req(wake_req),
    .period(period), .period_valid(period_valid), .escalate(escalate)
);

localparam CTL = 12'h7C3, CFG = 12'h7C4, NPER = 12'h7C5, WPER = 12'h7C6, ACK = 12'h7C7;
localparam STAT = 12'hFC9, CYCN = 12'hFCA, CYCW = 12'hFCB, CYCC = 12'hFCC, TRANS = 12'hFCD;
localparam N = 2'd0, W = 2'd1, C = 2'd2;

// ---------------- names for the console ----------------
function [8*8-1:0] mname;
    input [1:0] m;
    case (m)
        2'd0: mname = "NORMAL  ";
        2'd1: mname = "WARNING ";
        2'd2: mname = "CRITICAL";
        default: mname = "???     ";
    endcase
endfunction

function [8*30-1:0] reason_name;
    input [3:0] r;
    case (r)
        4'd1: reason_name = "software risk = 1";
        4'd2: reason_name = "ECC warning threshold";
        4'd3: reason_name = "software risk = 2";
        4'd4: reason_name = "uncorrectable ECC error";
        4'd5: reason_name = "shadow-stack violation";
        4'd6: reason_name = "safety event (e-stop)";
        4'd7: reason_name = "acknowledged / risk lowered";
        4'd8: reason_name = "SAPMU disabled (EN = 0)";
        default: reason_name = "-";
    endcase
endfunction

function [8*34-1:0] flag_names;
    input [3:0] f;
    begin
        flag_names = "";
        if (f == 0) flag_names = "none";
        else
            flag_names = {f[0] ? "ECC_WARN " : "", f[1] ? "ECC_UNC " : "", f[2] ? "SEC " : "", f[3] ? "ESTOP" : ""};
    end
endfunction

// ---------------- independent bookkeeping (from outputs only) ----------------
integer tb_cyc [0:2];
integer tb_trans;
integer esc_pulses;
reg [1:0] last_mode;
reg       counting;

initial begin
    tb_cyc[0] = 0; tb_cyc[1] = 0; tb_cyc[2] = 0;
    tb_trans = 0; esc_pulses = 0; counting = 0; last_mode = N;
end

always @(posedge clk) begin
    if (counting) begin
        if (active) tb_cyc[mode] = tb_cyc[mode] + 1;
        if (mode != last_mode) tb_trans = tb_trans + 1;
        if (escalate) esc_pulses = esc_pulses + 1;
    end
    last_mode = mode;
end

// ---------------- console monitors ----------------
reg [1:0] mon_mode = 2'd0;
reg [3:0] mon_flags = 4'd0;
always @(reset)
    tb_event("RESET", reset ? "reset asserted" : "reset released");
always @(posedge clk) begin
    #0.1;
    if (!reset && mode !== mon_mode) begin
        $fdisplay(tb_out, "  [%t] >> MODE  : %s -> %s   reason: %0s   (div_eff=%0d, sleep_allow=%b, wake_req=%b)",
                  $time, mname(mon_mode), mname(mode), reason_name(dut.sapmu.reason), div_eff, sleep_allow, wake_req);
        mon_mode = mode;
    end
    if (!reset && dut.sapmu.flags !== mon_flags) begin
        $fdisplay(tb_out, "  [%t] >> FLAGS : sticky fault flags now = %b (%0s)", $time, dut.sapmu.flags, flag_names(dut.sapmu.flags));
        mon_flags = dut.sapmu.flags;
    end
    if (escalate)
        $fdisplay(tb_out, "  [%t] >> ESCALATE pulse (mode became more urgent)", $time);
end

// ---------------- helpers ----------------
task check;
    input [31:0] got, exp;
    input [8*50-1:0] what;
    begin
        tb_check_eq(what, got, exp);
    end
endtask

task csr_w;                                  // one CSR write on a core edge
    input [11:0] a;
    input [31:0] d;
    begin
        @(negedge clk);
        csr_addr = a; csr_wdata = d; csr_we = 1'b1; core_en = 1'b1;
        $fdisplay(tb_out, "  [%t] CSR write %s = 0x%08h", $time,
                  (a == CTL) ? "mapctl " : (a == CFG) ? "mapcfg " : (a == NPER) ? "mapnper" :
                  (a == WPER) ? "mapwper" : (a == ACK) ? "mapack " : "(csr)  ", d);
        @(negedge clk);
        csr_we = 1'b0;
    end
endtask

task csr_r;
    input  [11:0] a;
    output [31:0] d;
    begin
        csr_addr = a;
        #1 d = csr_rdata;
    end
endtask

task pulse;                                  // event pulse in one core cycle
    input integer which;                     // 0 rf 1 mem 2 unc 3 sec 4 rf+mem
    begin
        @(negedge clk);
        core_en = 1'b1;
        case (which)
            0: ecc_corr_rf = 1;
            1: ecc_corr_mem = 1;
            2: ecc_unc = 1;
            3: sec_fault = 1;
            4: begin ecc_corr_rf = 1; ecc_corr_mem = 1; end
        endcase
        $fdisplay(tb_out, "  [%t] event pulse: %0s", $time,
                  (which == 0) ? "corrected ECC error (register file)" : (which == 1) ? "corrected ECC error (data memory)" :
                  (which == 2) ? "UNCORRECTABLE ECC error" : (which == 3) ? "shadow-stack violation" :
                  "two corrected ECC errors in one cycle (rf + mem)");
        @(negedge clk);
        ecc_corr_rf = 0; ecc_corr_mem = 0; ecc_unc = 0; sec_fault = 0;
        @(negedge clk);                      // core events are registered once (1 clock)
    end
endtask

task idle;
    input integer n;
    repeat (n) @(negedge clk);
endtask

reg [31:0] r;
integer i, esc0;

initial begin
    tb_begin("adaptive_power_ctrl_tb", "adaptive_power_ctrl (SAPMU)",
             "the safety-aware adaptive power manager on its own: CSR map, NORMAL / WARNING / CRITICAL selection from software risk and hardware faults, priority, sticky flags and acknowledge, ECC warning policy, sampling periods, escalate pulse, disable, LOCK, cycle counters");
    tb_watchdog(200000);

    reset = 1; core_en = 1; csr_addr = 0; csr_we = 0; csr_wdata = 0;
    ecc_corr_rf = 0; ecc_corr_mem = 0; ecc_unc = 0; sec_fault = 0; safety_evt = 0;
    lp_div = 2'd2;
    repeat (3) @(negedge clk);
    reset = 0;
    @(negedge clk);

    // -------------------------------------------------- 1
    tb_test("Reset values, CSR map, pass-through while EN = 0",
            "read every CSR after reset; probe csr_hit; fault events while disabled",
            "all zero except mapcfg = 0x10, mapstat = 0x18; unit transparent (div_eff = mlpctl.DIV); no flag latched while EN = 0");
    csr_r(CTL, r);  check(r, 32'h0, "mapctl reset");
    csr_r(CFG, r);  check(r, 32'h10, "mapcfg reset (WARN_SLEEP)");
    csr_r(NPER, r); check(r, 32'h0, "mapnper reset");
    csr_r(WPER, r); check(r, 32'h0, "mapwper reset");
    csr_r(ACK, r);  check(r, 32'h0, "mapack reads 0");
    csr_r(STAT, r); check(r, 32'h18, "mapstat reset (sleep ok, DIV = lp_div 2)");
    csr_r(TRANS, r); check(r, 0, "maptrans reset");
    check(mode, N, "mode reset (0 = NORMAL)");
    check(div_eff, 2'd2, "EN=0: div_eff = mlpctl.DIV");
    check(sleep_allow, 1, "EN=0: sleep allowed");
    check(wake_req, 0, "EN=0: no wake");
    check(period_valid, 0, "EN=0: no period");
    for (i = 12'h7C3; i <= 12'h7C7; i = i + 1) begin csr_addr = i; #1 check(csr_hit, 1, "csr_hit 0x7C3..7C7"); end
    for (i = 12'hFC9; i <= 12'hFCD; i = i + 1) begin csr_addr = i; #1 check(csr_hit, 1, "csr_hit 0xFC9..FCD"); end
    csr_addr = 12'h7C2; #1 check(csr_hit, 0, "no hit meccinj 0x7C2");
    csr_addr = 12'h7C8; #1 check(csr_hit, 0, "no hit mpmppol 0x7C8");
    csr_addr = 12'hFC8; #1 check(csr_hit, 0, "no hit meccunc 0xFC8");
    csr_addr = 12'h7C0; #1 check(csr_hit, 0, "no hit msecctl 0x7C0");
    lp_div = 2'd0;
    // events while disabled are not latched
    tb_note("fault events while the unit is disabled (EN = 0):");
    pulse(2); pulse(3); safety_evt = 1; idle(2); safety_evt = 0;
    csr_r(STAT, r); check(r[11:8], 4'h0, "EN=0: no flags latched");
    check(mode, N, "EN=0: still NORMAL");

    // -------------------------------------------------- 2
    tb_test("NORMAL (reduced rate) -> WARNING -> NORMAL by software risk",
            "mapcfg = 0x16 (DIV_N 2, DIV_W 1, WARN_SLEEP); EN; risk 1; risk 0",
            "NORMAL at clk/4 with sleep, WARNING at clk/2 with sleep, reasons 1 and 7");
    counting = 1;
    csr_w(CFG, 32'h0000_0016);              // DIV_N 2, DIV_W 1, WARN_SLEEP
    csr_w(CTL, 32'h1);                      // EN
    check(active, 1, "enabled");
    check(mode, N, "NORMAL after enable");
    check(div_eff, 2'd2, "NORMAL: DIV_N = 2");
    check(sleep_allow, 1, "NORMAL: sleep allowed");
    csr_w(CTL, 32'h5);                      // RISK 1
    check(mode, W, "risk 1 -> WARNING");
    check(div_eff, 2'd1, "WARNING: DIV_W = 1");
    check(sleep_allow, 1, "WARNING + WARN_SLEEP: sleep allowed");
    csr_r(STAT, r); check(r[15:12], 4'd1, "reason 1 (risk)");
    csr_w(CTL, 32'h1);                      // RISK 0
    check(mode, N, "risk 0 -> NORMAL");
    csr_r(STAT, r); check(r[15:12], 4'd7, "reason 7 (recovered)");

    // -------------------------------------------------- 3
    tb_test("WARNING divider clamp and WARN_SLEEP = 0",
            "mapcfg = 0x0D (DIV_N 1, DIV_W 3 = slower than NORMAL, WARN_SLEEP 0), risk 1; then all-ones",
            "DIV_W clamped to DIV_N (WARNING never slower); no sleep + wake request; WARL bits 7:6 read 0");
    csr_w(CFG, 32'h0000_000D);              // DIV_N 1, DIV_W 3 (slower!), WARN_SLEEP 0
    csr_r(CFG, r); check(r, 32'h0D, "mapcfg stored");
    csr_w(CTL, 32'h5);
    check(mode, W, "WARNING");
    check(div_eff, 2'd1, "DIV_W clamped to DIV_N");
    check(sleep_allow, 0, "WARN_SLEEP 0: no sleep");
    check(wake_req, 1, "WARN_SLEEP 0: wake request");
    csr_w(CFG, 32'hFFFF_FFFF);
    csr_r(CFG, r); check(r, 32'hFFFF_FF3F, "mapcfg WARL bits 7:6 = 0");
    csr_w(CFG, 32'h0000_0016);
    csr_w(CTL, 32'h1);

    // -------------------------------------------------- 4
    tb_test("RISK = 3 is stored as 2 -> CRITICAL",
            "mapctl = 0xD (EN, RISK 3); then CRIT_SLEEP = 1",
            "risk stored as 2; CRITICAL at full rate, no sleep, wake request; CRIT_SLEEP allows sleep but keeps full rate");
    csr_w(CTL, 32'hD);                      // RISK 3
    csr_r(CTL, r); check(r, 32'h9, "risk 3 stored as 2");
    check(mode, C, "risk 2 -> CRITICAL");
    check(div_eff, 2'd0, "CRITICAL: full rate");
    check(sleep_allow, 0, "CRITICAL: no sleep");
    check(wake_req, 1, "CRITICAL: wake");
    csr_r(STAT, r); check(r[15:12], 4'd3, "reason 3 (sw critical)");
    csr_w(CFG, 32'h0000_0036);              // CRIT_SLEEP = 1
    check(sleep_allow, 1, "CRIT_SLEEP 1: sleep allowed");
    check(div_eff, 2'd0, "CRIT_SLEEP keeps full rate");
    csr_w(CFG, 32'h0000_0016);
    csr_w(CTL, 32'h1);
    check(mode, N, "back to NORMAL");

    // -------------------------------------------------- 5
    tb_test("Hardware critical overrides software risk; acknowledge",
            "uncorrectable ECC pulse, risk writes 0 / 1, ack; then a security violation and a wrong / right ack",
            "software cannot leave CRITICAL while a hardware flag is set; after the ack the software risk decides");
    pulse(2);                                // uncorrectable ECC
    check(mode, C, "ECC_UNC -> CRITICAL");
    csr_r(STAT, r); check(r[11:8], 4'b0010, "flag ECC_UNC");
    check(r[15:12], 4'd4, "reason 4");
    csr_w(CTL, 32'h1);                       // software says risk 0
    check(mode, C, "risk 0 cannot leave CRITICAL");
    csr_w(CTL, 32'h5);                       // software says risk 1
    check(mode, C, "risk 1 cannot lower CRITICAL");
    csr_w(ACK, 32'h2);                       // acknowledge ECC_UNC
    check(mode, W, "after ack: risk 1 -> WARNING");
    csr_w(CTL, 32'h1);
    check(mode, N, "risk 0 -> NORMAL");
    pulse(3);                                // security violation
    check(mode, C, "SEC -> CRITICAL");
    csr_r(STAT, r); check(r[15:12], 4'd5, "reason 5");
    csr_w(ACK, 32'h1);                       // wrong bit
    check(mode, C, "ack of another flag does not recover");
    csr_w(ACK, 32'h4);
    check(mode, N, "ack SEC -> NORMAL");

    // -------------------------------------------------- 6
    tb_test("Simultaneous software risk and hardware fault",
            "risk-1 CSR write in the same cycle as a security fault; then an ack in the cycle the (registered) fault arrives",
            "hardware wins (CRITICAL, reason 5); set wins over acknowledge in the same cycle");
    @(negedge clk);
    csr_addr = CTL; csr_wdata = 32'h5; csr_we = 1; core_en = 1; sec_fault = 1;
    tb_event("STIM", "mapctl <- risk 1 and sec_fault = 1 in the same cycle");
    @(negedge clk);
    csr_we = 0; sec_fault = 0;
    @(negedge clk);                          // the registered event lands one clock later
    check(mode, C, "same instruction: hardware wins");
    csr_r(STAT, r); check(r[11:8], 4'b0100, "SEC flag");
    check(r[15:12], 4'd5, "reason 5 (not risk)");
    csr_w(ACK, 32'hF);
    check(mode, W, "ack: software risk 1 remains");
    @(negedge clk);                          // fault, then its ack in the cycle
    ecc_unc = 1; core_en = 1;                // in which the (registered) fault
    tb_event("STIM", "ecc_unc pulse, acknowledge written in the cycle it reaches the flags");
    @(negedge clk);                          // reaches the flags
    ecc_unc = 0;
    csr_addr = ACK; csr_wdata = 32'h2; csr_we = 1;
    @(negedge clk);
    csr_we = 0;
    csr_r(STAT, r); check(r[11:8], 4'b0010, "set wins over ack (same cycle)");
    check(mode, C, "still CRITICAL");
    csr_w(ACK, 32'h2);
    csr_w(CTL, 32'h1);
    check(mode, N, "NORMAL");

    // -------------------------------------------------- 7
    tb_test("Core events need a core clock edge",
            "events with core_en = 0; then a corrected-error level held over 3 cycles without core edges",
            "nothing latched without a core edge; a held event is counted once");
    @(negedge clk);
    core_en = 0; sec_fault = 1; ecc_unc = 1; ecc_corr_rf = 1;
    tb_event("STIM", "sec_fault, ecc_unc, ecc_corr_rf = 1 while core_en = 0 (no core edge)");
    @(negedge clk);
    sec_fault = 0; ecc_unc = 0; ecc_corr_rf = 0; core_en = 1;
    csr_r(STAT, r); check(r[11:8], 4'b0000, "no flag without core edge");
    check(r[23:16], 8'd0, "no ECC count without core edge");
    // held signal over several divider cycles counted once
    csr_w(CFG, 32'h0000_0A16);               // ECC_THR 10
    @(negedge clk);
    ecc_corr_mem = 1; core_en = 0;
    @(negedge clk); @(negedge clk); @(negedge clk);
    core_en = 1;
    @(negedge clk);
    ecc_corr_mem = 0;
    @(negedge clk);                          // registered event
    idle(3);
    csr_r(STAT, r); check(r[23:16], 8'd1, "held event counted once (1 core edge)");
    csr_w(ACK, 32'h1);
    csr_r(STAT, r); check(r[23:16], 8'd0, "ack ECC_WARN clears the count");

    // -------------------------------------------------- 8
    tb_test("Safety event (level): captured asleep, set wins over ack",
            "safety_evt = 1 while the core sleeps (core_en = 0); ack while still active; release; ack again",
            "CRITICAL + wake request at once (reason 6); the flag stays while the source is active and after it ends until acknowledged");
    @(negedge clk);
    core_en = 0; safety_evt = 1;             // core asleep
    tb_event("STIM", "safety_evt = 1 (e-stop pressed) while the core is asleep");
    @(negedge clk);
    check(mode, C, "safety event -> CRITICAL while asleep");
    check(wake_req, 1, "wake request");
    core_en = 1;
    csr_r(STAT, r); check(r[15:12], 4'd6, "reason 6");
    check(r[7], 1, "live safety bit");
    csr_w(ACK, 32'h8);
    csr_r(STAT, r); check(r[11], 1, "source still active: flag stays");
    check(mode, C, "still CRITICAL");
    safety_evt = 0;
    tb_event("STIM", "safety_evt = 0 (button released)");
    idle(2);
    csr_r(STAT, r); check(r[11], 1, "flag sticky after source ends");
    csr_w(ACK, 32'h8);
    check(mode, N, "ack -> NORMAL");

    // -------------------------------------------------- 9
    tb_test("ECC warning policy",
            "ECC_THR 3: three corrections; ECC_THR 2: two in one cycle; window 16 cycles; ECC_THR 0",
            "WARNING exactly at the threshold (reason 2); the window restarts the count; threshold 0 = policy off");
    csr_w(CFG, 32'h0000_0316);               // ECC_THR 3, no window
    pulse(0); pulse(1);
    check(mode, N, "2 corrections < 3");
    csr_r(STAT, r); check(r[23:16], 8'd2, "count 2");
    pulse(0);
    check(mode, W, "3rd correction -> WARNING");
    csr_r(STAT, r); check(r[11:8], 4'b0001, "flag ECC_WARN");
    check(r[15:12], 4'd2, "reason 2");
    csr_w(ACK, 32'h1);
    check(mode, N, "ack -> NORMAL");
    csr_w(CFG, 32'h0000_0216);               // ECC_THR 2
    pulse(4);                                // rf + mem in one cycle = 2
    check(mode, W, "two corrections in one cycle");
    csr_w(ACK, 32'h1);
    csr_w(CFG, 32'h0001_0216);               // window 1 x 16 cycles
    pulse(0);
    idle(20);                                // window ends
    csr_r(STAT, r); check(r[23:16], 8'd0, "window end restarts the count");
    pulse(0);
    check(mode, N, "1 per window: no warning");
    pulse(0);
    check(mode, W, "2 within the window -> WARNING");
    csr_w(ACK, 32'h1);
    csr_w(CFG, 32'h0000_0016);               // policy off
    pulse(0); pulse(0); pulse(0);
    check(mode, N, "ECC_THR 0: policy off");
    csr_w(ACK, 32'h1);

    // -------------------------------------------------- 10
    tb_test("Sampling periods",
            "mapnper = 1000, mapwper = 300 in NORMAL / WARNING / CRITICAL; then mapwper = 2000",
            "period 0 = not valid; NORMAL 1000, WARNING and CRITICAL 300; the warning period is clamped to the normal one");
    check(period_valid, 0, "period 0 -> not valid");
    csr_w(NPER, 32'd1000);
    csr_w(WPER, 32'd300);
    check(period, 32'd1000, "NORMAL period");
    check(period_valid, 1, "valid");
    csr_w(CTL, 32'h5);
    check(period, 32'd300, "WARNING period");
    csr_w(CTL, 32'h9);
    check(period, 32'd300, "CRITICAL uses the warning period");
    csr_w(WPER, 32'd2000);
    check(period, 32'd1000, "warning period clamped to normal");
    csr_w(CTL, 32'h1);
    csr_w(WPER, 32'd300);

    // -------------------------------------------------- 11
    tb_test("CSR write needs a core edge; escalate pulse",
            "mapnper write with core_en = 0; then N -> W -> C -> N",
            "write ignored without a core edge; exactly one 1-cycle escalate pulse per escalation (2), none when going back");
    @(negedge clk);
    csr_addr = NPER; csr_wdata = 32'd77; csr_we = 1; core_en = 0;
    tb_event("STIM", "mapnper <- 77 with core_en = 0 (no core edge)");
    @(negedge clk);
    csr_we = 0; core_en = 1;
    csr_r(NPER, r); check(r, 32'd1000, "write without core edge ignored");
    esc0 = esc_pulses;
    csr_w(CTL, 32'h5);                       // N -> W
    idle(3);
    csr_w(CTL, 32'h9);                       // W -> C
    idle(3);
    csr_w(CTL, 32'h1);                       // C -> N (no escalation)
    idle(3);
    check(esc_pulses - esc0, 2, "one 1-cycle escalate pulse per escalation");

    // -------------------------------------------------- 12
    tb_test("Disable while CRITICAL",
            "risk 1 + security fault (CRITICAL), then mapctl = 0, then re-enable",
            "NORMAL, inactive, div = mlpctl.DIV, reason 8, flags cleared; re-enabled in NORMAL");
    csr_w(CTL, 32'h5);
    pulse(3);
    check(mode, C, "CRITICAL");
    csr_w(CTL, 32'h0);                       // disable
    idle(1);
    check(mode, N, "disabled -> NORMAL");
    check(active, 0, "inactive");
    check(div_eff, 2'd0, "div = mlpctl.DIV (0)");
    csr_r(STAT, r); check(r[15:12], 4'd8, "reason 8 (disabled)");
    check(r[11:8], 4'b0000, "flags cleared while disabled");
    csr_w(CTL, 32'h1);
    check(mode, N, "re-enabled: NORMAL (risk 0, no flags)");

    // -------------------------------------------------- 14 (before lock)
    tb_test("Mode-cycle and transition counters",
            "read mapcycn / mapcycw / mapcycc / maptrans",
            "equal to the counts the testbench kept itself from the mode output");
    idle(5);
    @(negedge clk);
    csr_r(CYCN, r); check(r, tb_cyc[0], "mapcycn");
    csr_r(CYCW, r); check(r, tb_cyc[1], "mapcycw");
    csr_r(CYCC, r); check(r, tb_cyc[2], "mapcycc");
    csr_r(TRANS, r); check(r, tb_trans, "maptrans");
    $fdisplay(tb_out, "     testbench counts: cycles NORMAL / WARNING / CRITICAL = %0d / %0d / %0d, transitions = %0d",
              tb_cyc[0], tb_cyc[1], tb_cyc[2], tb_trans);

    // -------------------------------------------------- 13
    tb_test("LOCK",
            "mapctl = 7 (EN | LOCK | risk 1); try to disable, change mapcfg and mapnper; hardware fault + ack",
            "EN and LOCK stay, RISK still writable; configuration frozen; faults and acknowledge still work");
    csr_w(CTL, 32'h7);                       // EN | LOCK | RISK 1
    check(mode, W, "locked, WARNING");
    csr_w(CTL, 32'h0);                       // try to disable
    csr_r(CTL, r); check(r, 32'h3, "EN + LOCK stay, RISK writable");
    check(mode, N, "risk 0 -> NORMAL (still enabled)");
    csr_w(CFG, 32'h0000_0000);
    csr_r(CFG, r); check(r, 32'h16, "mapcfg frozen");
    csr_w(NPER, 32'd5);
    csr_r(NPER, r); check(r, 32'd1000, "mapnper frozen");
    pulse(2);
    check(mode, C, "locked: hardware fault -> CRITICAL");
    csr_w(ACK, 32'h2);
    check(mode, N, "locked: ack works");

    tb_finish;
end

endmodule
