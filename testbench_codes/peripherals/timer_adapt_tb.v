`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// UNIT TEST: timer_apb ADAPTIVE SAMPLING PERIOD (CTRL[3] ADAPT, SAPMU)
//
//  Expected times from the documented rule: an interval started with
//  VALUE = P expires (P + 1) * (PRESCALE + 1) clocks later.
//
//  1  ADAPT = 0: the SAPMU period is ignored (original timer)
//  2  ADAPT = 1: enable loads the SAPMU period, LOAD keeps its value
//  3  ADAPT = 1 but no valid period: falls back to LOAD
//  4  periodic: reload from the SAPMU period; a new period applies at the
//     next reload, the running interval is not disturbed
//  5  escalation pulse shortens a long running interval: irq exactly
//     (P + 1) clocks after the pulse
//  6  escalation does not lengthen a shorter running interval
//  7  APB write in the same cycle as an escalation: the APB write wins
//  8  prescaler with ADAPT
//  9  CTRL bit 3 reads back; reset value 0
// ============================================================

module timer_adapt_tb;

localparam CLK_NS = 10;

reg         PCLK = 0;
reg         PRESETn;
reg         PSEL, PENABLE, PWRITE;
reg  [11:0] PADDR;
reg  [31:0] PWDATA;
wire [31:0] PRDATA;
wire        PREADY, PSLVERR;
wire        irq;

reg  [31:0] adapt_period;
reg         adapt_valid, adapt_escalate;

timer_apb dut (
    .PCLK(PCLK), .PRESETn(PRESETn), .PSEL(PSEL), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR), .PWDATA(PWDATA), .PRDATA(PRDATA), .PREADY(PREADY), .PSLVERR(PSLVERR),
    .irq(irq),
    .adapt_period(adapt_period), .adapt_valid(adapt_valid), .adapt_escalate(adapt_escalate)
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

localparam EN = 1 << `TIMER_CTRL_EN;
localparam RL = 1 << `TIMER_CTRL_RELOAD;
localparam IE = 1 << `TIMER_CTRL_IE;
localparam AD = 1 << `TIMER_CTRL_ADAPT;

// expiry monitor (time of every rising edge of the irq line)
time    exp_t [0:15];
integer n_exp = 0;
always @(posedge irq)
    if (n_exp < 16) begin exp_t[n_exp] = $time; n_exp = n_exp + 1; end

// ---- console monitors: SAPMU inputs of the timer, irq ----
always @(PRESETn)        tb_event("RESET", !PRESETn ? "PRESETn = 0" : "PRESETn = 1 (reset released)");
always @(adapt_period)   $fdisplay(tb_out, "  [%t] SAPMU : adapt_period = %0d (interval would be %0d clocks)", $time, adapt_period, adapt_period + 1);
always @(adapt_valid)    $fdisplay(tb_out, "  [%t] SAPMU : adapt_valid = %b", $time, adapt_valid);
always @(posedge adapt_escalate) $fdisplay(tb_out, "  [%t] SAPMU : >> ESCALATE pulse (mode became more urgent)", $time);
always @(posedge irq)    $fdisplay(tb_out, "  [%t] >> IRQ : timer expired (irq rises), VALUE register = %0d", $time, dut.value_reg);

reg [31:0] r;
time t0, t1;

task clear_irq;
    begin apb_write(`TIMER_STATUS, 1); end
endtask

task esc_pulse;                       // one-cycle escalation pulse; returns its edge time
    begin
        @(posedge PCLK); #1 adapt_escalate = 1;
        @(posedge PCLK); t0 = $time;  #1 adapt_escalate = 0;
    end
endtask

initial begin
    tb_begin("timer_adapt_tb", "timer_apb (ADAPT mode, period from the SAPMU)",
             "adaptive sampling period: with CTRL.ADAPT the interval comes from the SAPMU (adapt_period) at enable and at every reload, an escalation pulse shortens a long running interval, the APB write always wins, prescaler applies; ADAPT = 0 is the original timer");
    tb_watchdog(200000);
    apb_idle;
    adapt_period = 0; adapt_valid = 0; adapt_escalate = 0;
    PRESETn = 0; #45 PRESETn = 1;

    // ---------------------------------------------- 9 (reset)
    tb_test("CTRL reset value",
            "read CTRL after reset",
            "0 (ADAPT off)");
    apb_read(`TIMER_CTRL, r); check(r, 0, "CTRL reset");

    // ---------------------------------------------- 1
    tb_test("ADAPT = 0 ignores the SAPMU period",
            "adapt_period = 19 (valid), LOAD = 9, CTRL = EN | IE",
            "interval = LOAD + 1 = 10 clocks (original behaviour)");
    adapt_period = 19; adapt_valid = 1;
    apb_write(`TIMER_LOAD, 9);
    apb_write(`TIMER_CTRL, EN | IE);
    t0 = $time - 1;
    @(posedge irq); t1 = $time;
    check((t1 - t0) / CLK_NS, 10, "LOAD + 1 clocks");
    clear_irq;

    // ---------------------------------------------- 2
    tb_test("ADAPT = 1: enable loads the SAPMU period",
            "CTRL = EN | IE | ADAPT with adapt_period = 19",
            "interval 20 clocks; LOAD unchanged (9); one-shot clears EN, ADAPT reads back");
    apb_write(`TIMER_CTRL, EN | IE | AD);
    t0 = $time - 1;
    @(posedge irq); t1 = $time;
    check((t1 - t0) / CLK_NS, 20, "period 19 -> 20 clocks");
    apb_read(`TIMER_LOAD, r); check(r, 9, "LOAD unchanged");
    apb_read(`TIMER_CTRL, r); check(r, IE | AD, "one-shot: EN cleared, ADAPT reads back");
    clear_irq;

    // ---------------------------------------------- 3
    tb_test("ADAPT = 1 without a valid period",
            "adapt_valid = 0, LOAD = 9, CTRL = EN | IE | ADAPT",
            "falls back to LOAD: 10 clocks");
    adapt_valid = 0;
    apb_write(`TIMER_LOAD, 9);
    apb_write(`TIMER_CTRL, EN | IE | AD);
    t0 = $time - 1;
    @(posedge irq); t1 = $time;
    check((t1 - t0) / CLK_NS, 10, "fallback LOAD + 1");
    clear_irq;
    adapt_valid = 1;

    // ---------------------------------------------- 4
    tb_test("Periodic reload from the SAPMU period",
            "adapt_period = 7, periodic ADAPT; during the 3rd interval adapt_period -> 11",
            "intervals 8, 8, 8 (running interval not disturbed), then 12 from the next reload");
    adapt_period = 7;
    apb_write(`TIMER_CTRL, 0);
    n_exp = 0;
    apb_write(`TIMER_CTRL, EN | RL | IE | AD);
    t0 = $time - 1;
    wait (n_exp == 1);
    check((exp_t[0] - t0) / CLK_NS, 8, "first interval 8");
    clear_irq;
    wait (n_exp == 2);
    check((exp_t[1] - exp_t[0]) / CLK_NS, 8, "second interval 8");
    clear_irq;
    @(posedge PCLK); #1 adapt_period = 11;   // change during the 3rd interval
    wait (n_exp == 3);
    check((exp_t[2] - exp_t[1]) / CLK_NS, 8, "running interval not disturbed");
    clear_irq;
    wait (n_exp == 4);
    check((exp_t[3] - exp_t[2]) / CLK_NS, 12, "new period at the next reload");
    apb_write(`TIMER_CTRL, 0);
    clear_irq;

    // ---------------------------------------------- 5
    tb_test("Escalation shortens a long interval",
            "interval of 100 clocks running; after 10 clocks adapt_period = 19 and an escalate pulse",
            "irq exactly 20 clocks after the escalation pulse (not after 100)");
    adapt_period = 99;
    apb_write(`TIMER_CTRL, EN | IE | AD);
    repeat (10) @(posedge PCLK);
    adapt_period = 19;
    esc_pulse;
    @(posedge irq); t1 = $time;
    check((t1 - t0) / CLK_NS, 20, "irq (P + 1) clocks after the escalation");
    clear_irq;

    // ---------------------------------------------- 6
    tb_test("Escalation never lengthens a shorter interval",
            "interval of 6 clocks running; adapt_period = 40 and an escalate pulse",
            "still expires after 6 clocks");
    adapt_period = 5;
    apb_write(`TIMER_CTRL, EN | IE | AD);
    t0 = $time - 1;
    @(posedge PCLK); #1 adapt_period = 40;
    @(posedge PCLK); #1 adapt_escalate = 1;
    @(posedge PCLK); #1 adapt_escalate = 0;
    @(posedge irq); t1 = $time;
    check((t1 - t0) / CLK_NS, 6, "still P + 1 = 6 clocks");
    clear_irq;

    // ---------------------------------------------- 7
    tb_test("APB write wins over an escalation in the same cycle",
            "LOAD write of 300 whose access edge coincides with an escalation (period 5)",
            "VALUE comes from the APB write (291..300), not 5");
    adapt_period = 1000;
    apb_write(`TIMER_CTRL, EN | AD);           // no irq
    adapt_period = 5;
    @(posedge PCLK); #1;                        // LOAD write with escalate on its access edge
    PSEL = 1; PENABLE = 0; PWRITE = 1; PADDR = `TIMER_LOAD; PWDATA = 300;
    @(posedge PCLK); #1;
    PENABLE = 1; adapt_escalate = 1;
    @(posedge PCLK); #1;
    PSEL = 0; PENABLE = 0; PWRITE = 0; adapt_escalate = 0;
    tb_note("hand-driven APB write of LOAD = 300 with adapt_escalate = 1 on its access edge");
    apb_read(`TIMER_VALUE, r);
    $fdisplay(tb_out, "  VALUE after the collision = %0d", r);
    check(r > 290 && r <= 300, 1, "VALUE from the APB write (not 5)");
    apb_write(`TIMER_CTRL, 0);

    // ---------------------------------------------- 8
    tb_test("Prescaler with ADAPT",
            "adapt_period = 4, PRESCALE = 2, periodic ADAPT",
            "interval (4+1) x (2+1) = 15 clocks");
    adapt_period = 4;
    apb_write(`TIMER_PRESCALE, 2);
    n_exp = 0;
    apb_write(`TIMER_CTRL, EN | RL | IE | AD);
    wait (n_exp == 1); clear_irq;
    wait (n_exp == 2);
    check((exp_t[1] - exp_t[0]) / CLK_NS, 15, "(P+1)(PRESCALE+1)");
    apb_write(`TIMER_CTRL, 0);
    clear_irq;

    finish_test;
end

endmodule
