`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// UNIT TEST: timer_apb
//  exact one-shot delay, exact periodic period with prescaler,
//  one-shot auto-disable, W1C, irq enable, VALUE counting,
//  LOAD restart, disable freezes the count.
//
//  Expected period = (LOAD + 1) * (PRESCALE + 1) clocks
// ============================================================

module timer_apb_tb;

localparam CLK_NS = 10;

reg         PCLK = 0;
reg         PRESETn;
reg         PSEL, PENABLE, PWRITE;
reg  [11:0] PADDR;
reg  [31:0] PWDATA;
wire [31:0] PRDATA;
wire        PREADY, PSLVERR;
wire        irq;

timer_apb dut (
    .PCLK(PCLK), .PRESETn(PRESETn), .PSEL(PSEL), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR), .PWDATA(PWDATA), .PRDATA(PRDATA), .PREADY(PREADY), .PSLVERR(PSLVERR),
    .irq(irq),
    .adapt_period(32'b0), .adapt_valid(1'b0), .adapt_escalate(1'b0)    // SAPMU not used
);

always #(CLK_NS/2) PCLK = ~PCLK;

function [8*8-1:0] reg_name;
    input [11:0] a;
    case (a)
        `TIMER_LOAD:     reg_name = "LOAD    ";
        `TIMER_VALUE:    reg_name = "VALUE   ";
        `TIMER_CTRL:     reg_name = "CTRL    ";
        `TIMER_STATUS:   reg_name = "STATUS  ";
        `TIMER_PRESCALE: reg_name = "PRESCALE";
        default:         reg_name = "(other) ";
    endcase
endfunction

`include "apb_master_bfm.vh"

// Expiry event monitor: time of every expiry (VALUE == 0 on a tick)
time    expiry_t [0:15];
integer n_expiry = 0;
integer n_exp_all = 0;

always @(posedge PCLK)
    if (dut.tick && dut.value_reg == 0 && n_expiry < 16) begin
        expiry_t[n_expiry] = $time;
        n_expiry = n_expiry + 1;
    end

// ---- console monitors ----
always @(PRESETn) tb_event("RESET", !PRESETn ? "PRESETn = 0" : "PRESETn = 1 (reset released)");
always @(posedge PCLK)
    if (PRESETn && dut.tick && dut.value_reg == 0) begin
        n_exp_all = n_exp_all + 1;
        if (n_exp_all <= 30)
            $fdisplay(tb_out, "  [%t] >> EXPIRY : counter reached 0 (expiry #%0d)", $time, n_exp_all);
    end
always @(irq) $fdisplay(tb_out, "  [%t] >> IRQ : irq = %b", $time, irq);

localparam EN = 1 << `TIMER_CTRL_EN;
localparam RL = 1 << `TIMER_CTRL_RELOAD;
localparam IE = 1 << `TIMER_CTRL_IE;

reg [31:0] r, v1, v2;
time       t0, t1;

initial begin
    tb_begin("timer_apb_tb", "timer_apb",
             "32-bit down-counter: LOAD also loads VALUE, exact one-shot delay of (LOAD+1) clocks, periodic auto-reload with prescaler ((LOAD+1)(PRESCALE+1) clocks), STATUS W1C, irq enable, disable freezes the count, LOAD = 0");
    tb_watchdog(200000);
    apb_idle;
    PRESETn = 0; #45 PRESETn = 1;

    // --------------------------------------------------------
    tb_test("Reset values",
            "read LOAD, VALUE, CTRL, STATUS, PRESCALE",
            "all 0");
    apb_read(`TIMER_LOAD, r);     check(r, 0, "LOAD");
    apb_read(`TIMER_VALUE, r);    check(r, 0, "VALUE");
    apb_read(`TIMER_CTRL, r);     check(r, 0, "CTRL");
    apb_read(`TIMER_STATUS, r);   check(r, 0, "STATUS");
    apb_read(`TIMER_PRESCALE, r); check(r, 0, "PRESCALE");

    // --------------------------------------------------------
    tb_test("Writing LOAD also loads VALUE",
            "LOAD = 9",
            "VALUE reads 9");
    apb_write(`TIMER_LOAD, 9);
    apb_read(`TIMER_VALUE, r);    check(r, 9, "VALUE after LOAD write");

    // --------------------------------------------------------
    tb_test("One-shot delay",
            "LOAD = 9, CTRL = EN | IE (one-shot)",
            "irq exactly 10 clocks after the enable; enable cleared, VALUE stays 0, STATUS.expired = 1");
    apb_write(`TIMER_CTRL, EN | IE);
    t0 = $time - 1;                                   // edge the write took effect
    @(posedge irq); t1 = $time;
    $fdisplay(tb_out, "  enable took effect at %t, irq rose at %t -> %0d clocks", t0, t1, (t1 - t0) / CLK_NS);
    check((t1 - t0) / CLK_NS, 10, "delay in clocks (LOAD+1)");
    apb_read(`TIMER_CTRL, r);     check(r & EN, 0, "one-shot cleared enable");
    apb_read(`TIMER_VALUE, r);    check(r, 0, "VALUE stays 0");
    apb_read(`TIMER_STATUS, r);   check(r, 1, "STATUS.expired");

    // --------------------------------------------------------
    tb_test("W1C clears expired and irq",
            "write 0, then 1 to STATUS",
            "writing 0 changes nothing, writing 1 clears expired and irq");
    apb_write(`TIMER_STATUS, 0);
    apb_read(`TIMER_STATUS, r);   check(r, 1, "writing 0 does not clear");
    apb_write(`TIMER_STATUS, 1);
    apb_read(`TIMER_STATUS, r);   check(r, 0, "writing 1 clears");
    check(irq, 0, "irq low");

    // --------------------------------------------------------
    tb_test("Periodic mode with prescaler",
            "PRESCALE = 2, LOAD = 4, CTRL = EN | RELOAD | IE; measure 4 expiries",
            "period (4+1) x (2+1) = 15 clocks, timer stays enabled, irq held until cleared");
    apb_write(`TIMER_PRESCALE, 2);
    apb_write(`TIMER_LOAD, 4);
    n_expiry = 0;
    apb_write(`TIMER_CTRL, EN | RL | IE);
    wait (n_expiry == 4);
    $fdisplay(tb_out, "  expiry times: %t, %t, %t, %t", expiry_t[0], expiry_t[1], expiry_t[2], expiry_t[3]);
    check((expiry_t[1] - expiry_t[0]) / CLK_NS, 15, "period 1 (clocks)");
    check((expiry_t[2] - expiry_t[1]) / CLK_NS, 15, "period 2 (clocks)");
    check((expiry_t[3] - expiry_t[2]) / CLK_NS, 15, "period 3 (clocks)");
    apb_read(`TIMER_CTRL, r);     check(r & EN, EN, "still enabled (auto-reload)");
    check(irq, 1, "irq held until cleared");

    // --------------------------------------------------------
    tb_test("VALUE counts down",
            "CTRL = 0, PRESCALE = 0, LOAD = 1000, enable, two back-to-back VALUE reads",
            "VALUE decreases by 3 between the reads (an APB read takes 3 clocks)");
    apb_write(`TIMER_CTRL, 0);
    apb_write(`TIMER_PRESCALE, 0);
    apb_write(`TIMER_LOAD, 1000);
    apb_write(`TIMER_CTRL, EN);
    apb_read(`TIMER_VALUE, v1);
    apb_read(`TIMER_VALUE, v2);
    // back-to-back APB reads are 3 clocks apart (SETUP, ACCESS, sample edge)
    $fdisplay(tb_out, "  VALUE read 1 = %0d, read 2 = %0d", v1, v2);
    check(v1 - v2, 3, "VALUE drop between back-to-back reads (3 clocks)");

    // --------------------------------------------------------
    tb_test("Disable freezes VALUE, LOAD write restarts",
            "CTRL = 0, wait 20 clocks, then LOAD = 77",
            "VALUE unchanged while disabled; reloaded with 77");
    apb_write(`TIMER_CTRL, 0);
    apb_read(`TIMER_VALUE, v1);
    repeat (20) @(posedge PCLK);
    apb_read(`TIMER_VALUE, v2);
    check(v2, v1, "VALUE frozen while disabled");
    apb_write(`TIMER_LOAD, 77);
    apb_read(`TIMER_VALUE, r);    check(r, 77, "VALUE reloaded by LOAD write");

    // --------------------------------------------------------
    tb_test("Expiry without interrupt enable",
            "LOAD = 3, CTRL = EN (no IE), then CTRL = IE",
            "STATUS.expired set but irq = 0; irq appears as soon as IE is set");
    apb_write(`TIMER_STATUS, 1);
    apb_write(`TIMER_LOAD, 3);
    apb_write(`TIMER_CTRL, EN);
    repeat (10) @(posedge PCLK);
    apb_read(`TIMER_STATUS, r);   check(r, 1, "expired");
    check(irq, 0, "no irq when irq_en = 0");
    apb_write(`TIMER_CTRL, IE);
    check(irq, 1, "irq appears when irq_en set");
    apb_write(`TIMER_STATUS, 1);

    // --------------------------------------------------------
    tb_test("LOAD = 0 in periodic mode",
            "LOAD = 0, CTRL = EN | RELOAD",
            "the timer expires on every clock (period 1)");
    apb_write(`TIMER_LOAD, 0);
    n_expiry = 0;
    apb_write(`TIMER_CTRL, EN | RL);
    wait (n_expiry == 3);
    check((expiry_t[2] - expiry_t[1]) / CLK_NS, 1, "period with LOAD 0");
    apb_write(`TIMER_CTRL, 0);
    $fdisplay(tb_out, "  (expiries with LOAD = 0 happen every clock - only the first 30 expiries of the run are printed)");

    finish_test;
end

endmodule
