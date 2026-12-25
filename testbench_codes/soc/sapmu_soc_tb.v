`timescale 1ns / 1ps

// ============================================================
// SAPMU SoC INTEGRATION TEST  -  soc_top running programs/sapmu_soc.s
//
// The firmware checks modes / flags itself and prints PASS. This bench
// checks the timing INDEPENDENTLY of the DUT's own status registers:
//
//   * every timer expiry interval (exact expiry = tick with VALUE 0):
//       interval started in NORMAL  -> exactly 1000 clocks (mapnper 999)
//       interval started in WARNING / CRITICAL -> exactly 250 (mapwper 249)
//       interval with an escalation inside -> expires <= 250 clocks after it
//   * an ordinary UART RX interrupt never changes the SAPMU mode
//   * e-stop (gpio_in[15] falling) while the core sleeps:
//       pin -> CRITICAL mode, pin -> relay (gpio_out[0]) opened,
//       both within fixed bounds (cycles)
//   * interrupt-to-handler latency (irq_external rise -> trap taken),
//     per mode, average and maximum (reported as METRIC lines)
//   * no bus error, no FAIL
//
// Console output also goes to sapmu_soc_tb_console.log (tb_report.vh).
// The METRIC lines start in column 0 (parsed by scripts/sapmu_eval.py).
// ============================================================

module sapmu_soc_tb;

`include "tb_report.vh"

parameter BAUD_DIV = 16;
parameter CLK_NS   = 10;
parameter TIMEOUT  = 400000;

localparam NPER_CLK = 1000;
localparam WPER_CLK = 250;
localparam ESTOP_MODE_MAX  = 8;       // pin -> CRITICAL (sync 2 + edge 1 + latch + mode)
localparam ESTOP_RELAY_MAX = 400;     // pin -> relay open (wake + ISR, full rate)
localparam LOG_MAX  = 30;             // mode changes logged individually
localparam LOG_IV   = 3;              // timer intervals of each kind logged individually

reg  clk = 0;
reg  reset;
always #(CLK_NS/2) clk = ~clk;

wire        uart_tx;
reg         uart_rx_drv = 1'b1;
wire        spi_sclk, spi_mosi, spi_cs_n;
wire [15:0] gpio_out, gpio_oe;
reg  [15:0] gpio_in = 16'h8000;       // e-stop idle high
wire [31:0] debug_pc;
wire        debug_retired, debug_trap, debug_sec_fault, bus_error;

soc_top #(.IMEM_FILE("sapmu_soc.mem"), .UART_BAUD_DIV(BAUD_DIV)) dut (
    .clk(clk), .reset(reset),
    .uart_tx(uart_tx), .uart_rx(uart_rx_drv),
    .spi_sclk(spi_sclk), .spi_mosi(spi_mosi), .spi_miso(spi_mosi), .spi_cs_n(spi_cs_n),
    .gpio_out(gpio_out), .gpio_oe(gpio_oe), .gpio_in(gpio_in),
    .debug_pc(debug_pc), .debug_retired(debug_retired), .debug_trap(debug_trap),
    .debug_sec_fault(debug_sec_fault), .bus_error(bus_error)
);

wire [1:0] mode      = dut.cpu.sapmu_mode;
wire       escalate  = dut.cpu.sapmu_escalate;
wire       sleeping  = dut.cpu.sleeping;
wire       irq_ext   = dut.irq_external;
// the trap is only taken on a core clock edge (core_en): with the divider or
// asleep, trap_taken can be high for several clocks before that edge
wire       irq_taken = debug_trap && dut.cpu.core_en &&
                       dut.cpu.core_inst.datapath_inst.csr_inst.interrupt_taken;

// cycle stamp from the simulation time (no ordering race between always blocks)
`define NOW ($time / CLK_NS)
wire       expiry    = dut.periph.timer.tick && dut.periph.timer.value_reg == 0;

integer cycles = 0;
always @(posedge clk) if (!reset) cycles = cycles + 1;

reg [8*160-1:0] msg;

function [8*8-1:0] mode_name(input [1:0] m);
    case (m)
        2'd0:    mode_name = "NORMAL";
        2'd1:    mode_name = "WARNING";
        2'd2:    mode_name = "CRITICAL";
        default: mode_name = "?";
    endcase
endfunction

// ============================================================
// SAPMU mode monitor
// ============================================================
reg [1:0] mode_q = 2'd0;
integer   n_mode_chg = 0;
reg       esc_q = 1'b0, berr_q = 1'b0;

always @(posedge clk) begin
    if (!reset && mode != mode_q) begin
        n_mode_chg = n_mode_chg + 1;
        if (n_mode_chg <= LOG_MAX) begin
            $sformat(msg, "SAPMU mode %0s -> %0s  (cycle %0d)%0s", mode_name(mode_q), mode_name(mode), `NOW,
                     (n_mode_chg == LOG_MAX) ? " - further changes only counted" : "");
            tb_event("STATE", msg);
        end
    end
    if (!reset && escalate && !esc_q) begin
        $sformat(msg, "SAPMU escalate pulse in mode %0s (cycle %0d)", mode_name(mode), `NOW);
        tb_event("ESCAL", msg);
    end
    if (!reset && bus_error && !berr_q) begin
        $sformat(msg, "bus error, PC=0x%h", debug_pc);
        tb_event("ERROR", msg);
    end
    mode_q <= reset ? 2'd0 : mode;
    esc_q  <= escalate;
    berr_q <= bus_error;
end

// ============================================================
// UART monitor / stimulus  (line buffered console)
// ============================================================
localparam BIT_NS = BAUD_DIV * CLK_NS;
reg [63:0] last8 = 0;
reg [7:0]  ch;
integer    b;
reg        saw_pass = 0, saw_fail = 0, key_sent = 0, stp_seen = 0;
reg [8*120-1:0] uline = 0;
integer    ulen = 0;

task uart_flush;
    begin
        if (uline != 0) $fdisplay(tb_out, "  [%t] UART> %0s", $time, uline);   // blank lines are not shown
        uline = 0;
        ulen  = 0;
    end
endtask

always begin
    @(negedge uart_tx);
    #(BIT_NS / 2);
    for (b = 0; b < 8; b = b + 1) begin #(BIT_NS); ch[b] = uart_tx; end
    #(BIT_NS);
    last8 = {last8[55:0], ch};
    if (ch == 8'h0A)            uart_flush;
    else if (ch != 8'h0D) begin
        uline = {uline[8*119-1:0], ch};
        ulen  = ulen + 1;
        if (ulen >= 120) uart_flush;
    end
    if (last8[39:0] == "PASS\n") saw_pass = 1;
    if (last8[31:0] == "FAIL")   saw_fail = 1;
    if (last8[31:0] == "KEY?" && !key_sent) begin key_sent = 1; -> send_key; end
    if (last8[31:0] == "STP?" && !stp_seen) begin stp_seen = 1; -> do_estop; end
end

event send_key, do_estop;
integer i;

reg [1:0] mode_at_rx;
reg       rx_checked = 0;
always @(send_key) begin
    if (ulen > 0) uart_flush;
    tb_event("UART", "prompt KEY? seen - testbench sends 'Z' into uart_rx (UART RX interrupt)");
    #(5 * BIT_NS);
    uart_rx_drv = 1'b0; #(BIT_NS);
    for (i = 0; i < 8; i = i + 1) begin uart_rx_drv = "Z" >> i; #(BIT_NS); end
    uart_rx_drv = 1'b1; #(BIT_NS);
end

// mode must not change while the UART interrupt is pending / handled
reg     uart_irq_q = 0;
integer rx_mode_err = 0;
always @(posedge clk) begin
    if (dut.periph.irq_uart && !uart_irq_q) begin
        mode_at_rx = mode;
        $sformat(msg, "UART RX interrupt raised, SAPMU mode %0s", mode_name(mode));
        tb_event("IRQ", msg);
    end
    if (dut.periph.irq_uart && mode != mode_at_rx) begin
        rx_mode_err = rx_mode_err + 1;
        if (rx_mode_err == 1) tb_event("ERROR", "SAPMU mode changed during a UART interrupt");
    end
    if (!dut.periph.irq_uart && uart_irq_q) begin
        rx_checked = 1;
        tb_event("IRQ", "UART RX interrupt cleared by the handler");
    end
    uart_irq_q <= dut.periph.irq_uart;
end

// ============================================================
// e-stop: pull pin 15 low while the core sleeps
// ============================================================
integer t_pin = -1, t_crit = -1, t_relay = -1;
reg [1:0] mode_before_estop;

always @(do_estop) begin
    if (ulen > 0) uart_flush;
    tb_event("ESTOP", "prompt STP? seen - waiting until the core sleeps");
    @(posedge clk);
    while (!sleeping) @(posedge clk);
    repeat (20) @(posedge clk);
    while (!sleeping) @(posedge clk);
    mode_before_estop = mode;
    #1 gpio_in[15] = 1'b0;
    t_pin = `NOW;
    $sformat(msg, "gpio_in[15] (e-stop) pulled LOW while the core sleeps, mode %0s", mode_name(mode));
    tb_event("ESTOP", msg);
    repeat (60) @(posedge clk);
    gpio_in[15] = 1'b1;
    tb_event("ESTOP", "gpio_in[15] released (high)");
end

always @(posedge clk) begin
    if (t_pin >= 0 && t_crit < 0 && mode == 2'd2) begin
        t_crit = `NOW;
        $sformat(msg, "SAPMU reached CRITICAL %0d cycles after the e-stop pin", t_crit - t_pin);
        tb_event("ESTOP", msg);
    end
    if (t_pin >= 0 && t_relay < 0 && !gpio_out[0]) begin
        t_relay = `NOW;
        $sformat(msg, "relay output gpio_out[0] opened %0d cycles after the e-stop pin", t_relay - t_pin);
        tb_event("ESTOP", msg);
    end
end

// ============================================================
// timer intervals
// ============================================================
integer last_exp = -1;
reg [1:0] mode_at_start;
integer   esc_time = -1;
integer   n_norm = 0, n_warn = 0, n_esc = 0, n_bad = 0, n_iv = 0;
integer   iv;

always @(posedge clk) begin
    if (!reset && escalate && last_exp >= 0) esc_time = `NOW;
    if (!reset && expiry) begin
        if (last_exp >= 0) begin
            iv   = `NOW - last_exp;
            n_iv = n_iv + 1;
            if (esc_time > last_exp) begin
                n_esc = n_esc + 1;
                if (`NOW - esc_time > WPER_CLK) begin
                    n_bad = n_bad + 1;
                    $sformat(msg, "escalated interval ended %0d clocks after the escalation (max %0d)", `NOW - esc_time, WPER_CLK);
                    tb_event("ERROR", msg);
                end
                else if (n_esc <= LOG_MAX) begin
                    $sformat(msg, "timer interval %0d clocks, escalated: expired %0d clocks after the escalation", iv, `NOW - esc_time);
                    tb_event("TIMER", msg);
                end
            end
            else if (mode_at_start == 2'd0) begin
                n_norm = n_norm + 1;
                if (iv != NPER_CLK) begin
                    n_bad = n_bad + 1;
                    $sformat(msg, "NORMAL interval %0d (expected %0d)", iv, NPER_CLK);
                    tb_event("ERROR", msg);
                end
                else if (n_norm <= LOG_IV) begin
                    $sformat(msg, "timer interval %0d clocks, started in NORMAL (expected %0d)%0s", iv, NPER_CLK,
                             (n_norm == LOG_IV) ? " - further NORMAL intervals only counted" : "");
                    tb_event("TIMER", msg);
                end
            end
            else begin
                n_warn = n_warn + 1;
                if (iv != WPER_CLK) begin
                    n_bad = n_bad + 1;
                    $sformat(msg, "WARNING interval %0d (expected %0d)", iv, WPER_CLK);
                    tb_event("ERROR", msg);
                end
                else if (n_warn <= LOG_IV) begin
                    $sformat(msg, "timer interval %0d clocks, started in %0s (expected %0d)%0s", iv, mode_name(mode_at_start), WPER_CLK,
                             (n_warn == LOG_IV) ? " - further WARNING/CRITICAL intervals only counted" : "");
                    tb_event("TIMER", msg);
                end
            end
        end
        last_exp      = `NOW;
        mode_at_start = mode;          // the reload on this tick uses this mode
    end
end

// ============================================================
// interrupt latency: irq_external rise -> interrupt trap taken
// ============================================================
integer lat_n [0:2], lat_sum [0:2], lat_max [0:2];
integer t_irq = -1;
reg [1:0] mode_at_irq;
reg irq_q = 0;
initial for (i = 0; i < 3; i = i + 1) begin lat_n[i] = 0; lat_sum[i] = 0; lat_max[i] = 0; end

always @(posedge clk) begin
    if (!reset) begin
        if (irq_ext && !irq_q) begin t_irq = `NOW; mode_at_irq = mode; end
        if (irq_taken && t_irq >= 0) begin
            lat_n[mode_at_irq]   = lat_n[mode_at_irq] + 1;
            lat_sum[mode_at_irq] = lat_sum[mode_at_irq] + (`NOW - t_irq);
            if (`NOW - t_irq > lat_max[mode_at_irq]) lat_max[mode_at_irq] = `NOW - t_irq;
            t_irq = -1;
        end
        irq_q <= irq_ext;
    end
end

// ============================================================
// main
// ============================================================
reg [8*200-1:0] s1, s2;

initial begin
    tb_begin("sapmu_soc_tb", "soc_top (programs/sapmu_soc.s)",
             "SAPMU SoC integration: firmware self-check plus independent checks of the timer intervals per mode, UART interrupt vs mode, e-stop to CRITICAL / relay timing and interrupt latency");
    tb_watchdog((TIMEOUT + 2000) * CLK_NS);

    tb_section("WHAT THIS TESTBENCH DOES, STEP BY STEP");
    tb_story("Resets the SoC. The firmware (programs/sapmu_soc.s) then runs five stages by itself and prints each result on the UART: A NORMAL, B WARNING, C UART, D ESTOP, E NORMAL.");
    tb_story("While it runs, this testbench prints every SAPMU mode change (NORMAL / WARNING / CRITICAL) as a time-stamped '>>' event.");
    tb_story("It measures every timer interval: 1000 clocks in NORMAL mode, 250 clocks in WARNING / CRITICAL mode.");
    tb_story("At the 'KEY?' prompt it types 'Z' into the UART: an ordinary interrupt must NOT change the SAPMU mode.");
    tb_story("At the 'STP?' prompt it pulls the e-stop pin low while the core sleeps, then measures pin -> CRITICAL and pin -> relay open and compares them with the limits.");
    tb_story("At the end it prints interrupt latency per mode, the SAPMU mode counters and the power counters, then the verdict.");

    $sformat(s1, "reset for 5 cycles, then sapmu_soc.mem runs; KEY? is answered with 'Z', STP? starts the e-stop (max %0d cycles)", TIMEOUT);
    tb_test("Firmware run", s1, "firmware prints PASS (never FAIL), no timeout, no bus error at the end");

    reset = 1'b1;
    tb_event("RESET", "reset asserted");
    repeat (5) @(posedge clk);
    #1 reset = 1'b0;
    tb_event("RESET", "reset released - firmware starts");

    while (!saw_pass && !saw_fail && cycles < TIMEOUT) @(posedge clk);
    repeat (20) @(posedge clk);
    if (ulen > 0) uart_flush;
    if (cycles >= TIMEOUT) tb_event("TIMEOUT", "firmware did not print PASS or FAIL in time");

    tb_check(saw_pass && !saw_fail, "firmware reported PASS (and never FAIL)");
    tb_check(cycles < TIMEOUT,      "firmware finished before the timeout");
    tb_check(!bus_error,            "no bus error at the end of the run");

    $sformat(s1, "all timer expiries during the run (%0d intervals)", n_iv);
    $sformat(s2, "NORMAL = %0d clocks, WARNING/CRITICAL = %0d clocks, escalated <= %0d after the escalation; >= 2 / 3 / 1 of each",
             NPER_CLK, WPER_CLK, WPER_CLK);
    tb_test("Timer interval per SAPMU mode", s1, s2);
    $fdisplay(tb_out, "  intervals : %0d NORMAL, %0d WARNING/CRITICAL, %0d escalated, %0d wrong", n_norm, n_warn, n_esc, n_bad);
    tb_check_eq("intervals with a wrong length", n_bad, 0);
    tb_check(n_norm >= 2, "at least 2 NORMAL intervals observed");
    tb_check(n_warn >= 3, "at least 3 WARNING/CRITICAL intervals observed");
    tb_check(n_esc  >= 1, "at least 1 escalated interval observed");

    tb_test("UART interrupt does not change the mode", "the 'Z' frame sent into uart_rx raises the UART RX interrupt",
            "interrupt observed and handled, SAPMU mode constant while it is pending");
    tb_check(rx_checked, "UART RX interrupt observed and cleared");
    tb_check_eq("clocks with a mode change during the UART interrupt", rx_mode_err, 0);

    $sformat(s2, "mode before = WARNING, pin -> CRITICAL <= %0d cycles, pin -> relay open <= %0d cycles", ESTOP_MODE_MAX, ESTOP_RELAY_MAX);
    tb_test("E-stop while the core sleeps", "gpio_in[15] pulled low for 60 cycles while the core is in WFI sleep", s2);
    $fdisplay(tb_out, "  measured  : pin -> CRITICAL %0d cycles, pin -> relay open %0d cycles (mode before: %0s)",
              t_crit - t_pin, t_relay - t_pin, mode_name(mode_before_estop));
    tb_check(t_pin >= 0 && t_crit >= 0 && t_crit - t_pin <= ESTOP_MODE_MAX,
             "e-stop -> CRITICAL within ESTOP_MODE_MAX cycles");
    tb_check(t_relay >= 0 && t_relay - t_pin <= ESTOP_RELAY_MAX,
             "e-stop -> relay open within ESTOP_RELAY_MAX cycles");
    tb_check_eq("mode before the e-stop (1 = WARNING)", mode_before_estop, 2'd1);

    tb_section("Measurements");
    for (i = 0; i < 3; i = i + 1)
        if (lat_n[i] > 0)
            $fdisplay(tb_out, "  irq latency     : mode %8s  n=%0d  avg=%0d.%0d  max=%0d cycles", mode_name(i), lat_n[i],
                      lat_sum[i] / lat_n[i], (lat_sum[i] * 10 / lat_n[i]) % 10, lat_max[i]);
    $fdisplay(tb_out, "  SAPMU counters  : N %0d  W %0d  C %0d  transitions %0d",
              dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.cyc_n, dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.cyc_w,
              dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.cyc_c, dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.trans);
    $fdisplay(tb_out, "  power counters  : sleep %0d  wake %0d  gated %0d  of %0d cycles",
              dut.cpu.power_ctrl_inst.sleep_cycles, dut.cpu.power_ctrl_inst.wake_count,
              dut.cpu.power_ctrl_inst.gated_cycles, cycles);
    $fdisplay(tb_out, "  mode changes    : %0d", n_mode_chg);
    // machine-readable metrics (scripts/sapmu_eval.py) - column 0
    $fdisplay(tb_out, "METRIC estop_to_critical_cycles %0d", t_crit - t_pin);
    $fdisplay(tb_out, "METRIC estop_to_relay_cycles %0d", t_relay - t_pin);
    for (i = 0; i < 3; i = i + 1)
        if (lat_n[i] > 0) begin
            $fdisplay(tb_out, "METRIC irq_latency_mode%0d_avg_x10 %0d", i, lat_sum[i] * 10 / lat_n[i]);
            $fdisplay(tb_out, "METRIC irq_latency_mode%0d_max %0d", i, lat_max[i]);
        end
    $fdisplay(tb_out, "METRIC sleep_cycles %0d", dut.cpu.power_ctrl_inst.sleep_cycles);
    $fdisplay(tb_out, "METRIC wake_count %0d", dut.cpu.power_ctrl_inst.wake_count);
    $fdisplay(tb_out, "METRIC gated_cycles %0d", dut.cpu.power_ctrl_inst.gated_cycles);
    $fdisplay(tb_out, "METRIC total_cycles %0d", cycles);

    tb_finish;
end

endmodule
