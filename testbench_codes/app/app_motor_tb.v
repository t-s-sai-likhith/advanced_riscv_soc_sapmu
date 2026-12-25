`timescale 1ns / 1ps

// ============================================================
// APPLICATION 1 TESTBENCH  -  predictive-maintenance motor node
//
// soc_top (full secure / low-power / custom-ISA / ECC / PMP CPU) running
// programs/motor_node.s, with:
//   * motor_sensor_model on the SPI pins (temperature + 32 vibration samples)
//   * app_gateway on the UART (checks every CRC, decodes the telemetry,
//     and sends commands back)
//   * an emergency-stop button on gpio_in[15]
//   * the gateway injects a malicious "diagnostic" command (buffer overflow)
//
// Checks every $VIB frame against the independently computed scenario
// (health state, RMS, peak, crest, temperature, rate, flags), the blocked
// attack ($SEC), the e-stop ($ESTOP) and the summary ($SUM).
// ============================================================

//
// SAPMU_FW = 1 (wrapper app_motor_sapmu_tb): runs motor_node_sapmu.s and adds
//   * $PMU after every $VIB: SAPMU mode = health level from THIS bench's own
//     health model (CRITICAL with the ESTOP flag only in the e-stop period)
//   * every sampling interval measured on the timer: 9000 clocks in NORMAL,
//     4500 in WARNING / CRITICAL (by the expected health level), an interval
//     with an escalation ends <= 4500 clocks after it
//   * $PMS: at least as many transitions as the expected level changes + the
//     e-stop excursion, time spent in every mode
//
// Console output (including the gateway's NODE> / GATEWAY> lines) also goes
// to <app_motor_tb | app_motor_sapmu_tb>_console.log (tb_report.vh).
// The METRIC lines start in column 0 (parsed by scripts/sapmu_eval.py).
// ============================================================

module app_motor_tb #(

    parameter SAPMU_FW = 0

);

`include "motor_scenario.vh"
`include "tb_report.vh"

localparam BAUD   = 16;                  // short for simulation
localparam BIT_NS = BAUD * 10;

reg clk = 1'b0;
reg reset;
always #5 clk = ~clk;

wire        uart_tx, spi_sclk, spi_mosi, spi_miso, spi_cs_n;
wire [15:0] gpio_out, gpio_oe;
reg  [15:0] gpio_in;
wire        gw_tx;

soc_top #(
    .IMEM_FILE(SAPMU_FW ? "motor_node_sapmu.mem" : "motor_node.mem"), .UART_BAUD_DIV(BAUD),
    .LOW_POWER(1), .CUSTOM_EXT(1), .ECC(1), .PMP(1)
) dut (
    .clk(clk), .reset(reset),
    .uart_tx(uart_tx), .uart_rx(gw_tx),
    .spi_sclk(spi_sclk), .spi_mosi(spi_mosi), .spi_miso(spi_miso), .spi_cs_n(spi_cs_n),
    .gpio_out(gpio_out), .gpio_oe(gpio_oe), .gpio_in(gpio_in),
    .debug_pc(), .debug_retired(), .debug_trap(), .debug_sec_fault(), .bus_error()
);

motor_sensor_model sensor (.sclk(spi_sclk), .cs_n(spi_cs_n), .mosi(spi_mosi), .miso(spi_miso));
app_gateway #(.BIT_NS(BIT_NS)) gw (.rx(uart_tx), .tx(gw_tx));

// ------------------------------------------------------------
// expected per-period results (computed with the firmware's integer math)
// ------------------------------------------------------------
integer exp_state [0:15];
integer exp_rms   [0:15];
integer exp_peak  [0:15];
integer exp_crest [0:15];
integer exp_temp  [0:15];
integer exp_rate  [0:15];
integer exp_flags [0:15];

integer p, k, ss, pk, v, rms, prev, i;

function integer isqrt_f;
    input integer x;
    integer op, res, one, c;
    begin
        op = x; res = 0;
        for (c = 0; c < 16; c = c + 1) begin
            one = 32'h40000000 >> (2 * c);
            if (op >= res + one) begin op = op - (res + one); res = (res >> 1) + one; end
            else res = res >> 1;
        end
        isqrt_f = res;
    end
endfunction

task compute_expected;
    begin
        prev = 650;
        for (p = 0; p < 16; p = p + 1) begin
            ss = 0; pk = 0;
            for (k = 0; k < 32; k = k + 1) begin
                v = scn_sample(p, k);
                ss = ss + v * v;
                if (v < 0) v = -v;
                if (v > pk) pk = v;
            end
            rms = isqrt_f(ss / 32);
            exp_rms[p]   = rms;
            exp_peak[p]  = pk;
            exp_crest[p] = (rms != 0) ? (pk * 100) / rms : 0;
            exp_temp[p]  = scn_temp(p);
            exp_rate[p]  = scn_temp(p) - prev;
            prev = scn_temp(p);
            exp_flags[p] = 0;
            if (exp_crest[p] >= 300) exp_flags[p] = exp_flags[p] | 1;
            if (exp_rate[p]  >= 50)  exp_flags[p] = exp_flags[p] | 2;
        end
        // health FSM (same rules as the firmware)
        begin : fsm
            integer lvl, bw, bc, good;
            lvl = 0; bw = 0; bc = 0; good = 0;
            for (p = 0; p < 16; p = p + 1) begin
                bw   = (exp_rms[p] >= 400) ? bw + 1 : 0;
                bc   = (exp_rms[p] >= 700) ? bc + 1 : 0;
                good = (exp_rms[p] <  350) ? good + 1 : 0;
                if (lvl == 0 && bw >= 3) lvl = 1;
                else if (lvl == 1 && bc >= 3) lvl = 2;
                else if (lvl > 0 && good >= 3) begin lvl = lvl - 1; good = 0; end
                exp_state[p] = lvl;
            end
        end
    end
endtask

function [8*8-1:0] level_name(input integer l);
    case (l)
        0:       level_name = "NORMAL";
        1:       level_name = "WARNING";
        2:       level_name = "CRITICAL";
        default: level_name = "?";
    endcase
endfunction

// one quiet check (only a failure is printed); row = period / -1
integer row_fail;
task chk;
    input integer got, exp;
    input [8*32-1:0] what;
    input integer row;
    begin
        tb_count(got === exp);
        if (got !== exp) begin
            row_fail = row_fail + 1;
            if (row >= 0)
                $fdisplay(tb_out, "  [FAIL] period %0d %0s : expected %0d, actual %0d", row, what, exp, got);
            else
                $fdisplay(tb_out, "  [FAIL] %0s : expected %0d, actual %0d", what, exp, got);
        end
    end
endtask

reg [8*160-1:0] msg;

// ------------------------------------------------------------
// stimulus: e-stop + gateway commands, timed by frames received
// ------------------------------------------------------------
integer cmd_phase = 0;

initial begin
    gpio_in = 16'h8000;                  // e-stop idle high
    reset   = 1'b1;
    #1 tb_event("RESET", "reset asserted (8 cycles), e-stop input gpio_in[15] idle high");
    repeat (8) @(posedge clk);
    #1 reset = 1'b0;
    tb_event("RESET", "reset released - the motor node firmware starts");
end

// drive stimulus from the number of frames the gateway has decoded
always @(gw.n_vib) begin
    if (gw.n_vib == 3 && cmd_phase == 0) begin
        cmd_phase = 1;
        tb_event("CMD", "after $VIB #3: gateway sends the status request 'S'");
        gw.send_line("S");                              // status request
    end
    if (gw.n_vib == 5 && cmd_phase == 1) begin
        cmd_phase = 2;
        // emergency stop: pulse pin 15 low
        @(posedge clk) gpio_in[15] = 1'b0;
        tb_event("ESTOP", "after $VIB #5: e-stop button pressed (gpio_in[15] low for 40 cycles)");
        repeat (40) @(posedge clk);
        gpio_in[15] = 1'b1;
        tb_event("ESTOP", "e-stop button released (gpio_in[15] high)");
    end
    if (gw.n_vib == 8 && cmd_phase == 2) begin
        cmd_phase = 3;
        tb_event("ATTACK", "after $VIB #8: gateway injects a 20-byte 'D' command (stack buffer overflow)");
        gw.send_line("DAAAAAAAAAAAAAAAAAAAA");          // overflow attack (20 bytes)
    end
end

// relay output (gpio_out[0]) and SAPMU mode changes
reg       relay_q = 1'b0;
reg [1:0] mode_q  = 2'd0;
integer   n_relay = 0, n_mode = 0;
always @(posedge clk) begin
    if (!reset) begin
        if (gpio_out[0] != relay_q && n_relay < 20) begin
            n_relay = n_relay + 1;
            $sformat(msg, "motor relay gpio_out[0] -> %0s", gpio_out[0] ? "CLOSED (motor on)" : "OPEN (motor off)");
            tb_event("RELAY", msg);
        end
        if (SAPMU_FW && dut.cpu.sapmu_mode != mode_q && n_mode < 30) begin
            n_mode = n_mode + 1;
            $sformat(msg, "SAPMU mode %0s -> %0s", level_name(mode_q), level_name(dut.cpu.sapmu_mode));
            tb_event("STATE", msg);
        end
        relay_q <= gpio_out[0];
        mode_q  <= dut.cpu.sapmu_mode;
    end
end

// ------------------------------------------------------------
// SAPMU variant: sampling intervals measured on the timer
//   start = timer enable (rising), end = expiry (tick with VALUE 0)
// ------------------------------------------------------------
integer iv_n = 0, iv_bad = 0, iv_esc = 0;
integer iv_start [0:31], iv_len [0:31];
integer esc_at = -1, t_start = -1;
reg     en_q = 0;
wire    t_en  = dut.periph.timer.ctrl_reg[0];
wire    t_exp = dut.periph.timer.tick && dut.periph.timer.value_reg == 0;
reg     iv_escalated [0:31];
integer now_c = 0;

always @(posedge clk) begin
    now_c = $time / 10;
    if (SAPMU_FW && !reset) begin
        if (dut.cpu.sapmu_escalate) esc_at = now_c;
        if (t_en && !en_q) t_start = now_c - 1;    // enable took effect on the previous edge
        if (t_exp && t_start >= 0 && iv_n < 32) begin
            iv_len[iv_n]       = now_c - t_start;
            iv_escalated[iv_n] = (esc_at > t_start);
            iv_start[iv_n]     = now_c - esc_at;      // escalation -> expiry
            iv_n = iv_n + 1;
            t_start = -1;
        end
        en_q <= t_en;
    end
end

// ------------------------------------------------------------
// main
// ------------------------------------------------------------
integer timeout;
integer beat;
initial begin
    compute_expected;
    timeout = 4000000;
end

// heartbeat + timeout
initial begin
    tb_begin(SAPMU_FW ? "app_motor_sapmu_tb" : "app_motor_tb",
             "soc_top + motor_sensor_model + app_gateway",
             SAPMU_FW ? "Application 1 with SAPMU firmware (motor_node_sapmu.s): telemetry, commands, e-stop, attack, plus SAPMU mode per period, sampling intervals per mode and the $PMS summary"
                      : "Application 1, predictive-maintenance motor node (motor_node.s): every $VIB frame vs the scenario model, status request, e-stop, blocked buffer-overflow attack, summary");
    gw.out = tb_out;                     // gateway lines go to the console and the log file
    tb_watchdog((SAPMU_FW ? 6000000 : 4000000) + 500000);

    tb_section("WHAT THIS TESTBENCH DOES, STEP BY STEP");
    tb_story("Runs the motor-node firmware on the SoC. A sensor model on the SPI pins supplies the temperature and 32 vibration samples of each of 16 periods.");
    tb_story("A gateway on the UART checks the CRC of every frame, decodes it and prints it here as 'NODE> ...' (the $VIB frames carry the measurements).");
    tb_story("After frame 3 the gateway sends a status request 'S'. After frame 5 the e-stop button is pressed. After frame 8 a 20-byte overflow command attacks the node.");
    tb_story("Every $VIB frame is compared with values this testbench computed itself: state, RMS, peak, crest factor, temperature, rate and flags.");
    tb_story("Relay changes are printed as '>> RELAY' events. The attack must be blocked by the shadow stack ($SEC) and the node must report $ESTOP.");
    if (SAPMU_FW)
        tb_story("SAPMU firmware: also checks the SAPMU mode of every period ($PMU), the timer interval per mode (9000 / 4500 clocks) and the final $PMS summary.");
    tb_test("Motor node run with the gateway",
            "reset, 16 sensor periods; 'S' after frame 3, e-stop after frame 5, 20-byte overflow command after frame 8",
            "node sends $BOOT, 16 $VIB, $STAT, $ESTOP, $SEC (attack blocked), $SUM and DONE before the time limit");
    #1;
    // the SAPMU firmware always waits the full sampling period (and samples a
    // CRITICAL machine every 4500 instead of 1500 clocks): longer run
    beat = 0;
    while (!gw.done && $realtime < (SAPMU_FW ? 6000000 : 4000000)) begin
        #100000;
        beat = beat + 1;
        if (beat % 5 == 0)
            $fdisplay(tb_out, "  [%t] .. progress: vib=%0d lines=%0d sec=%0d estop=%0d",
                      $time, gw.n_vib, gw.n_lines, gw.sec_count, gw.got_estop);
    end
    report;
    tb_finish;
end

task report;
begin
    if (gw.done) tb_event("DONE", "node sent DONE - the run is complete");
    else         tb_event("TIMEOUT", "node did not send DONE before the time limit");
    tb_check(gw.done, "node finished (DONE received) before the time limit");
    tb_check(gw.got_boot, "boot frame $BOOT received");

    tb_test("Telemetry of every period ($VIB) vs the scenario model",
            "16 sensor periods from motor_sensor_model (temperature + 32 vibration samples each)",
            "16 frames, seq 0..15, no CRC error; state/rms/peak/crest/temp/rate/flags equal to the model");
    $fdisplay(tb_out, "  %4s %9s %11s %11s %11s %9s %9s %7s %s", "per", "state", "rms", "peak",
              "crest", "temp", "rate", "flags", "result");
    $fdisplay(tb_out, "  %4s %9s %11s %11s %11s %9s %9s %7s", "", "(exp)", "got/exp", "got/exp",
              "got/exp", "got/exp", "got/exp", "got/exp");
    for (i = 0; i < gw.n_vib && i < 16; i = i + 1)
        $fdisplay(tb_out, "  %4d %9s %5d/%5d %5d/%5d %5d/%5d %4d/%4d %4d/%4d %2d/%4d %0s",
                  i, level_name(exp_state[i]), gw.v_rms[i], exp_rms[i], gw.v_peak[i], exp_peak[i],
                  gw.v_crest[i], exp_crest[i], gw.v_temp[i], exp_temp[i], gw.v_rate[i], exp_rate[i],
                  gw.v_flags[i], exp_flags[i],
                  (gw.v_seq[i] === i && gw.v_state[i] === exp_state[i] && gw.v_rms[i] === exp_rms[i] &&
                   gw.v_peak[i] === exp_peak[i] && gw.v_crest[i] === exp_crest[i] && gw.v_temp[i] === exp_temp[i] &&
                   gw.v_rate[i] === exp_rate[i] && gw.v_flags[i] === exp_flags[i]) ? "ok" : "MISMATCH");
    row_fail = 0;
    tb_check_eq("VIB frame count", gw.n_vib, 16);
    tb_check_eq("frames with a CRC error", gw.n_bad_crc, 0);
    for (i = 0; i < gw.n_vib && i < 16; i = i + 1) begin
        chk(gw.v_seq[i],   i,            "seq",   i);
        chk(gw.v_state[i], exp_state[i], "state", i);
        chk(gw.v_rms[i],   exp_rms[i],   "rms",   i);
        chk(gw.v_peak[i],  exp_peak[i],  "peak",  i);
        chk(gw.v_crest[i], exp_crest[i], "crest", i);
        chk(gw.v_temp[i],  exp_temp[i],  "temp",  i);
        chk(gw.v_rate[i],  exp_rate[i],  "rate",  i);
        chk(gw.v_flags[i], exp_flags[i], "flags", i);
    end
    $sformat(msg, "%0d field checks over %0d frames: %0d mismatches", 8 * ((gw.n_vib < 16) ? gw.n_vib : 16), gw.n_vib, row_fail);
    tb_note(msg);
    $fdisplay(tb_out, "  CRC on all frames : %0d checked, %0d bad", gw.n_frames, gw.n_bad_crc);

    tb_test("Commands, emergency stop and attack",
            "'S' status request, e-stop pulse, 20-byte overflow command",
            "$STAT reply, $ESTOP report, attack trapped by the shadow stack ($SEC, >= 1 fault), $SUM summary");
    tb_check(gw.got_stat,  "status reply $STAT received");
    tb_check(gw.got_estop, "emergency stop reported ($ESTOP)");
    tb_check(gw.got_sec && gw.sec_count >= 1, "overflow attack blocked ($SEC, security faults >= 1)");
    $sformat(msg, "security faults reported by the node: %0d", gw.sec_count);
    tb_note(msg);
    tb_check(gw.got_sum,   "summary $SUM received");

    if (SAPMU_FW) sapmu_checks;
end
endtask

task sapmu_checks;
    integer j, em, changes, nflag;
    begin
        tb_test("SAPMU mode of every period ($PMU) and sampling intervals",
                "$PMU frame after every $VIB; timer enable -> expiry measured for every period",
                "mode = health level (CRITICAL + only the ESTOP flag in the e-stop period); 9000 clocks NORMAL, 4500 WARNING/CRITICAL, escalated <= 4500");
        row_fail = 0;
        tb_check_eq("PMU frame count", gw.n_pmu, 16);
        nflag = 0;
        $fdisplay(tb_out, "  %4s %9s %9s %6s %9s %9s %s", "per", "mode", "expected", "flags", "interval", "expected", "");
        for (j = 0; j < gw.n_pmu && j < 16; j = j + 1)
            $fdisplay(tb_out, "  %4d %9s %9s %6d %9d %9d %0s", j, level_name(gw.p_mode[j]),
                      (gw.p_flags[j] != 0) ? "CRITICAL" : level_name(exp_state[j]), gw.p_flags[j],
                      (j < iv_n) ? iv_len[j] : -1, (exp_state[j] == 0) ? 9000 : 4500,
                      (j < iv_n && iv_escalated[j]) ? "(escalated)" : "");
        for (j = 0; j < gw.n_pmu && j < 16; j = j + 1) begin
            chk(gw.p_seq[j], j, "PMU seq", j);
            if (gw.p_flags[j] != 0) begin
                nflag = nflag + 1;
                chk(gw.p_flags[j], 8, "PMU flags (only ESTOP)", j);
                chk(gw.p_seq[j], gw.estop_seq, "ESTOP flag in the e-stop period", j);
                chk(gw.p_mode[j], 2, "PMU mode with ESTOP flag", j);
            end
            else
                chk(gw.p_mode[j], exp_state[j], "PMU mode = health level", j);
        end
        $sformat(msg, "PMU frames: %0d, %0d with the ESTOP flag", gw.n_pmu, nflag);
        tb_note(msg);
        // sampling intervals
        tb_check_eq("sampling intervals measured", iv_n, 16);
        for (j = 0; j < iv_n && j < 16; j = j + 1) begin
            em = (exp_state[j] == 0) ? 9000 : 4500;
            if (iv_escalated[j]) begin
                iv_esc = iv_esc + 1;
                if (iv_start[j] > 4500) begin
                    iv_bad = iv_bad + 1;
                    $sformat(msg, "interval %0d ended %0d clocks after an escalation (max 4500)", j, iv_start[j]);
                    tb_fail_msg(msg);
                end
            end
            else if (iv_len[j] != em) begin
                iv_bad = iv_bad + 1;
                $sformat(msg, "interval %0d: expected %0d clocks, actual %0d", j, em, iv_len[j]);
                tb_fail_msg(msg);
            end
        end
        $sformat(msg, "sampling intervals: %0d measured, %0d escalated, %0d wrong", iv_n, iv_esc, iv_bad);
        tb_note(msg);
        tb_check_eq("sampling intervals with a wrong length", iv_bad, 0);

        // summary
        changes = 0;
        for (j = 1; j < 16; j = j + 1) if (exp_state[j] != exp_state[j-1]) changes = changes + 1;
        if (exp_state[0] != 0) changes = changes + 1;
        $sformat(msg, "$PMS: %0d transitions, %0d expected at least (level changes + e-stop excursion)", gw.pms_trans, changes + 2);
        tb_test("SAPMU summary ($PMS)", "the node's $PMS frame at the end of the run", msg);
        $fdisplay(tb_out, "  $PMS : transitions %0d (>= %0d expected), kcycles N/W/C = %0d/%0d/%0d",
                  gw.pms_trans, changes + 2, gw.pms_kn, gw.pms_kw, gw.pms_kc);
        tb_check(gw.got_pms, "$PMS summary received");
        tb_check(gw.pms_trans >= changes + 2, "enough SAPMU transitions");
        tb_check(gw.pms_kn > 0 && gw.pms_kw > 0 && gw.pms_kc > 0, "every SAPMU mode was used (N, W and C kcycles > 0)");
        $fdisplay(tb_out, "  slept (kcycles) : %0d", gw.sum_sleep);
        $fdisplay(tb_out, "METRIC motor_sleep_kcycles %0d", gw.sum_sleep);
        $fdisplay(tb_out, "METRIC motor_end_ns %0d", $time);
        $fdisplay(tb_out, "METRIC motor_kcyc_normal %0d", gw.pms_kn);
        $fdisplay(tb_out, "METRIC motor_kcyc_warning %0d", gw.pms_kw);
        $fdisplay(tb_out, "METRIC motor_kcyc_critical %0d", gw.pms_kc);
        $fdisplay(tb_out, "METRIC motor_transitions %0d", gw.pms_trans);
    end
endtask

endmodule
