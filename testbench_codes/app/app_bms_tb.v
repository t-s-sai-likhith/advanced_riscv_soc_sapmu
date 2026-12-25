`timescale 1ns / 1ps

// ============================================================
// APPLICATION 2 TESTBENCH  -  EV battery management system
//
// soc_top (full CPU) running programs/bms_node.s, with:
//   * bms_sensor_model on SPI (8 cells, current, temperature)
//   * app_gateway on the UART (checks every CRC, decodes telemetry, commands)
//
// Checks every $BMS frame against the independently computed scenario
// (state, SoC, vmin, vmax, imbalance, current, temp, balancing mask, flags),
// measures the fault-to-contactor-open response time, and checks the blocked
// attack ($SEC), the rejected limit change ($NAK) and the ECC self-test ($ECC).
//
// SAPMU_FW = 1 (wrapper app_bms_sapmu_tb): runs bms_node_sapmu.s, additionally
//   sends 'U' (uncorrectable ECC test) and 'R' (strict shadow-stack overflow
//   test) and checks, against THIS bench's own scenario model:
//   * $PMU after every $BMS: mode = 2 once the fault is latched, 1 in a round
//     with a single over-voltage reading, else 0; no flag left pending
//   * every sampling interval: 4000 clocks (NORMAL) / 1000 (WARNING, CRITICAL)
//   * $UNC: exception 26 taken (mcause 26) and the SAPMU in CRITICAL
//   * $OVF: exactly one precise strict-overflow trap, application continues
//   * all original checks (telemetry, CRC, contactor timing, $NAK, $ECC, $SEC)
//
// Console output (including the gateway's NODE> / GATEWAY> lines) also goes
// to <app_bms_tb | app_bms_sapmu_tb>_console.log (tb_report.vh).
// The METRIC lines start in column 0 (parsed by scripts/sapmu_eval.py).
// ============================================================

module app_bms_tb #(

    parameter SAPMU_FW = 0

);

`include "bms_scenario.vh"
`include "tb_report.vh"

localparam BAUD   = 16;
localparam BIT_NS = BAUD * 10;

reg clk = 1'b0;
reg reset;
always #5 clk = ~clk;

wire        uart_tx, spi_sclk, spi_mosi, spi_miso, spi_cs_n;
wire [15:0] gpio_out, gpio_oe;
reg  [15:0] gpio_in = 16'h0000;
wire        gw_tx;

soc_top #(
    .IMEM_FILE(SAPMU_FW ? "bms_node_sapmu.mem" : "bms_node.mem"), .UART_BAUD_DIV(BAUD),
    .LOW_POWER(1), .CUSTOM_EXT(1), .ECC(1), .PMP(1)
) dut (
    .clk(clk), .reset(reset),
    .uart_tx(uart_tx), .uart_rx(gw_tx),
    .spi_sclk(spi_sclk), .spi_mosi(spi_mosi), .spi_miso(spi_miso), .spi_cs_n(spi_cs_n),
    .gpio_out(gpio_out), .gpio_oe(gpio_oe), .gpio_in(gpio_in),
    .debug_pc(), .debug_retired(), .debug_trap(), .debug_sec_fault(), .bus_error()
);

bms_sensor_model sensor (.sclk(spi_sclk), .cs_n(spi_cs_n), .mosi(spi_mosi), .miso(spi_miso));
app_gateway #(.BIT_NS(BIT_NS)) gw (.rx(uart_tx), .tx(gw_tx));

// ------------------------------------------------------------
// expected results (same integer math as the firmware)
// ------------------------------------------------------------
integer e_soc [0:13], e_vmin [0:13], e_vmax [0:13], e_imbal [0:13];
integer e_curr [0:13], e_temp [0:13], e_bal [0:13], e_flags [0:13];
reg [7:0] e_state [0:13];
integer e_mode [0:13];                   // SAPMU variant: expected mode per round

integer s, i, soc, vmin, vmax, c, t, bal, fl, ovc, fault, vv;

task compute_expected;
    begin
        soc = 5000; ovc = 0; fault = 0;
        for (s = 0; s < 14; s = s + 1) begin
            vmin = 32'h7FFFFFFF; vmax = 0;
            for (i = 0; i < 8; i = i + 1) begin
                vv = bms_cell(s, i);
                if (vv < vmin) vmin = vv;
                if (vv > vmax) vmax = vv;
            end
            c = bms_curr(s); t = bms_temp(s);
            soc = soc + (c >>> 7);
            if (soc < 0) soc = 0;
            if (soc > 10000) soc = 10000;
            bal = 0;
            for (i = 0; i < 8; i = i + 1)
                if (bms_cell(s, i) > vmin + 20) bal = bal | (1 << i);
            fl = 0;
            if (vmax > 4200) begin fl = fl | 1; ovc = ovc + 1; end
            else ovc = 0;
            if (ovc >= 2) fault = 1;
            if (vmin < 2800) fl = fl | 2;
            if (t > 600)     fl = fl | 4;
            if ((c < 0 ? -c : c) > 8000) fl = fl | 8;
            if (fault)       fl = fl | 16;
            e_soc[s] = soc; e_vmin[s] = vmin; e_vmax[s] = vmax;
            e_imbal[s] = vmax - vmin; e_curr[s] = c; e_temp[s] = t;
            e_bal[s] = bal; e_flags[s] = fl;
            e_state[s] = fault ? "F" : (c == 0 ? "S" : "A");
            e_mode[s]  = fault ? 2 : (vmax > 4200 ? 1 : 0);
        end
    end
endtask

function [8*8-1:0] mode_name(input integer m);
    case (m)
        0:       mode_name = "NORMAL";
        1:       mode_name = "WARNING";
        2:       mode_name = "CRITICAL";
        default: mode_name = "?";
    endcase
endfunction

// one quiet check (only a failure is printed) for round s
integer row_fail;
task chk;
    input integer got, exp;
    input [8*24-1:0] what;
    begin
        tb_count(got === exp);
        if (got !== exp) begin
            row_fail = row_fail + 1;
            $fdisplay(tb_out, "  [FAIL] step %0d %0s : expected %0d, actual %0d", s, what, exp, got);
        end
    end
endtask

reg [8*160-1:0] msg;

// ------------------------------------------------------------
// contactor-open response time
// ------------------------------------------------------------
time t_fault_frame, t_contact_open;
reg  contact_was;

// (fixed in the SAPMU project: the original monitor started with
//  contact_was = 1, so the contactor output being 0 during / right after
//  reset - before the firmware closes it - was already taken as "opened" and
//  the timing check below could never fail. The monitor now arms only after
//  the contactor has really been closed.)
initial begin
    contact_was = 1'b0;
    t_contact_open = 0;
    @(negedge reset);
    forever begin
        @(posedge clk);
        if (gpio_out[0] && t_contact_open == 0) begin
            if (!contact_was) tb_event("CONTACT", "main contactor gpio_out[0] CLOSED by the firmware");
            contact_was = 1'b1;              // closed by the firmware
        end
        else if (contact_was && !gpio_out[0] && t_contact_open == 0) begin
            t_contact_open = $time;          // contactor opened
            contact_was = 1'b0;
            tb_event("CONTACT", "main contactor gpio_out[0] OPENED (battery disconnected)");
        end
    end
end

// start of every measurement round = timer expiry (the node wakes for the round)
time exp_ns [0:31];
integer n_expiry = 0;
always @(posedge clk)
    if (!reset && dut.periph.timer.tick && dut.periph.timer.value_reg == 0 && n_expiry < 32) begin
        exp_ns[n_expiry] = $time;
        n_expiry = n_expiry + 1;
    end

// SAPMU mode changes (SAPMU firmware only)
reg [1:0] mode_q = 2'd0;
integer   n_mode = 0;
always @(posedge clk)
    if (!reset) begin
        if (SAPMU_FW && dut.cpu.sapmu_mode != mode_q && n_mode < 30) begin
            n_mode = n_mode + 1;
            $sformat(msg, "SAPMU mode %0s -> %0s", mode_name(mode_q), mode_name(dut.cpu.sapmu_mode));
            tb_event("STATE", msg);
        end
        mode_q <= dut.cpu.sapmu_mode;
    end

// ------------------------------------------------------------
// gateway commands, timed by frames decoded
// ------------------------------------------------------------
integer phase = 0;
always @(gw.n_bms) begin
    if (gw.n_bms == 2 && phase == 0) begin phase = 1;
        tb_event("CMD", "after $BMS #2: status request 'S'");                         gw.send_line("S"); end
    if (gw.n_bms == 3 && phase == 1) begin phase = 2;
        tb_event("CMD", "after $BMS #3: try to raise the locked over-voltage limit 'W5000'"); gw.send_line("W5000"); end
    if (gw.n_bms == 4 && phase == 2) begin phase = 3;
        tb_event("CMD", "after $BMS #4: ECC self-test 'E'");                          gw.send_line("E"); end
    if (gw.n_bms == 6 && phase == 3) begin phase = 4;
        tb_event("ATTACK", "after $BMS #6: 20-byte 'D' command (stack buffer overflow)"); gw.send_line("DAAAAAAAAAAAAAAAAAAAA"); end
    if (SAPMU_FW && gw.n_bms == 7 && phase == 4) begin phase = 5;
        tb_event("CMD", "after $BMS #7: uncorrectable ECC test 'U'");                 gw.send_line("U"); end
    if (SAPMU_FW && gw.n_bms == 8 && phase == 5) begin phase = 6;
        tb_event("CMD", "after $BMS #8: strict shadow-stack overflow test 'R'");      gw.send_line("R"); end
end

// ------------------------------------------------------------
// SAPMU variant: sampling intervals on the timer (enable -> expiry)
// ------------------------------------------------------------
integer iv_n = 0, iv_bad = 0, iv_esc = 0, esc_at = -1, t_start = -1, now_c = 0;
integer iv_len [0:31], iv_after [0:31];
reg     iv_escalated [0:31];
reg     en_q = 0;
wire    t_en  = dut.periph.timer.ctrl_reg[0];
wire    t_exp = dut.periph.timer.tick && dut.periph.timer.value_reg == 0;

always @(posedge clk) begin
    now_c = $time / 10;
    if (SAPMU_FW && !reset) begin
        if (dut.cpu.sapmu_escalate) esc_at = now_c;
        if (t_en && !en_q) t_start = now_c - 1;    // enable took effect on the previous edge
        if (t_exp && t_start >= 0 && iv_n < 32) begin
            iv_len[iv_n]       = now_c - t_start;
            iv_escalated[iv_n] = (esc_at > t_start);
            iv_after[iv_n]     = now_c - esc_at;
            iv_n = iv_n + 1;
            t_start = -1;
        end
        en_q <= t_en;
    end
end

task sapmu_checks;
    integer j, em, changes;
    begin
        tb_test("SAPMU mode of every round ($PMU) and sampling intervals",
                "$PMU frame after every $BMS; timer enable -> expiry measured for every round",
                "mode = 2 after the fault, 1 with one over-voltage reading, else 0, no pending flag; 4000 clocks NORMAL, 1000 WARNING/CRITICAL");
        row_fail = 0;
        tb_check_eq("PMU frame count", gw.n_pmu, 14);
        $fdisplay(tb_out, "  %4s %9s %9s %6s %9s %9s %s", "step", "mode", "expected", "flags", "interval", "expected", "");
        for (j = 0; j < gw.n_pmu && j < 14; j = j + 1)
            $fdisplay(tb_out, "  %4d %9s %9s %6d %9d %9d %0s", j, mode_name(gw.p_mode[j]), mode_name(e_mode[j]),
                      gw.p_flags[j], (j < iv_n) ? iv_len[j] : -1, (e_mode[j] == 0) ? 4000 : 1000,
                      (j < iv_n && iv_escalated[j]) ? "(escalated)" : "");
        for (j = 0; j < gw.n_pmu && j < 14; j = j + 1) begin
            s = j;
            chk(gw.p_seq[j], j, "PMU step");
            chk(gw.p_mode[j], e_mode[j], "PMU mode");
            chk(gw.p_flags[j], 0, "PMU no pending flag");
        end
        tb_check_eq("sampling intervals measured", iv_n, 14);
        for (j = 0; j < iv_n && j < 14; j = j + 1) begin
            em = (e_mode[j] == 0) ? 4000 : 1000;
            if (iv_escalated[j]) begin
                iv_esc = iv_esc + 1;
                if (iv_after[j] > 1000) begin
                    iv_bad = iv_bad + 1;
                    $sformat(msg, "interval %0d ended %0d clocks after an escalation (max 1000)", j, iv_after[j]);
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

        tb_test("Uncorrectable ECC error and strict shadow-stack overflow",
                "'U' (uncorrectable ECC test) and 'R' (strict overflow test) from the gateway",
                "$UNC with mcause 26 in SAPMU mode CRITICAL; $OVF with exactly 1 precise trap, the application continues");
        $fdisplay(tb_out, "  uncorrectable ECC : %0s (mcause %0d, SAPMU mode %0d)", gw.got_unc ? "$UNC" : "MISSING",
                  gw.unc_cause, gw.unc_mode);
        tb_check(gw.got_unc && gw.unc_cause == 26 && gw.unc_mode == 2,
                 "$UNC received: mcause 26, SAPMU mode 2 (CRITICAL)");
        $fdisplay(tb_out, "  strict overflow   : %0s (traps %0d)", gw.got_ovf ? "$OVF" : "MISSING", gw.ovf_val);
        tb_check(gw.got_ovf && gw.ovf_val == 1, "$OVF received: exactly 1 strict-overflow trap");

        changes = 0;
        for (j = 1; j < 14; j = j + 1) if (e_mode[j] != e_mode[j-1]) changes = changes + 1;
        $sformat(msg, "at least %0d transitions (mode changes of the model), N and C kcycles > 0", changes);
        tb_test("SAPMU summary ($PMS)", "the node's $PMS frame at the end of the run", msg);
        $fdisplay(tb_out, "  $PMS : transitions %0d (>= %0d expected), kcycles N/W/C = %0d/%0d/%0d",
                  gw.pms_trans, changes, gw.pms_kn, gw.pms_kw, gw.pms_kc);
        tb_check(gw.got_pms && gw.pms_trans >= changes, "$PMS received with enough transitions");
        tb_check(gw.pms_kn > 0 && gw.pms_kc > 0, "NORMAL and CRITICAL modes were used");
        $fdisplay(tb_out, "METRIC bms_sleep_kcycles %0d", gw.sum_sleep);
        $fdisplay(tb_out, "METRIC bms_end_ns %0d", $time);
        $fdisplay(tb_out, "METRIC bms_kcyc_normal %0d", gw.pms_kn);
        $fdisplay(tb_out, "METRIC bms_kcyc_warning %0d", gw.pms_kw);
        $fdisplay(tb_out, "METRIC bms_kcyc_critical %0d", gw.pms_kc);
        $fdisplay(tb_out, "METRIC bms_transitions %0d", gw.pms_trans);
    end
endtask

// ------------------------------------------------------------
// main
// ------------------------------------------------------------
integer timeout;
integer beat;
initial begin
    reset = 1'b1;
    #1 tb_event("RESET", "reset asserted (8 cycles)");
    repeat (8) @(posedge clk);
    #1 reset = 1'b0;
    tb_event("RESET", "reset released - the BMS node firmware starts");
end

initial begin
    tb_begin(SAPMU_FW ? "app_bms_sapmu_tb" : "app_bms_tb",
             "soc_top + bms_sensor_model + app_gateway",
             SAPMU_FW ? "Application 2 with SAPMU firmware (bms_node_sapmu.s): telemetry, contactor timing, $NAK/$ECC/$SEC, plus SAPMU mode per round, sampling intervals, uncorrectable ECC and strict overflow"
                      : "Application 2, EV battery management system (bms_node.s, 8 cells): every $BMS frame vs the scenario model, fault -> contactor open timing, $NAK, $ECC, blocked attack");
    gw.out = tb_out;                     // gateway lines go to the console and the log file
    compute_expected;
    timeout = 5000000;
    tb_watchdog(timeout + 500000);

    tb_section("WHAT THIS TESTBENCH DOES, STEP BY STEP");
    tb_story("Runs the EV battery-management firmware on the SoC. A sensor model on the SPI pins supplies 8 cell voltages, the current and the temperature for 14 rounds.");
    tb_story("A gateway on the UART checks the CRC of every frame and prints it here as 'NODE> ...'. It also sends commands: S status, W5000 limit change, E ECC self-test, an overflow attack.");
    tb_story("Every $BMS frame is compared with values this testbench computed itself: state, SoC, vmin, vmax, imbalance, current, temperature, balancing mask and flags.");
    tb_story("It checks that the over-voltage fault in round 10 opens the contactor BEFORE the frame that reports the fault is sent.");
    tb_story("The limit change must be rejected ($NAK), the ECC self-test must correct one error ($ECC) and the attack must be blocked ($SEC).");
    if (SAPMU_FW)
        tb_story("SAPMU firmware: also checks the SAPMU mode of every round ($PMU), the timer interval per mode (4000 / 1000 clocks), uncorrectable ECC (U) and strict overflow (R).");
    tb_test("BMS node run with the gateway",
            "reset, 14 measurement rounds; S after frame 2, W5000 after 3, E after 4, overflow after 6 (SAPMU: U after 7, R after 8)",
            "node sends $BOOT, 14 $BMS, $STAT, $NAK, $ECC, $SEC, $SUM and DONE before the time limit");
    #1;
    beat = 0;
    while (!gw.done && $realtime < timeout) begin
        #150000;
        beat = beat + 1;
        if (beat % 4 == 0)
            $fdisplay(tb_out, "  [%t] .. progress: bms=%0d sec=%0d nak=%0d ecc=%0d",
                      $time, gw.n_bms, gw.sec_count, gw.got_nak, gw.got_ecc);
    end
    if (gw.done) tb_event("DONE", "node sent DONE - the run is complete");
    else         tb_event("TIMEOUT", "node did not send DONE before the time limit");
    tb_check(gw.done,     "node finished (DONE received) before the time limit");
    tb_check(gw.got_boot, "boot frame $BOOT received");

    tb_test("Telemetry of every round ($BMS) vs the scenario model",
            "14 rounds from bms_sensor_model (8 cell voltages, current, temperature)",
            "14 frames, step 0..13, no CRC error; state/soc/vmin/vmax/imbalance/current/temp/balance/flags equal to the model");
    $fdisplay(tb_out, "  %3s %2s %5s %5s %5s %5s %6s %4s %5s %5s %s",
              "st", "S", "soc", "vmin", "vmax", "imbl", "curr", "tmp", "bal", "flg", "vs model");
    for (i = 0; i < gw.n_bms && i < 14; i = i + 1)
        $fdisplay(tb_out, "  %3d %c  %5d %5d %5d %5d %6d %4d  0x%02h  0x%02h %0s",
                  gw.b_step[i], gw.b_state[i], gw.b_soc[i], gw.b_vmin[i], gw.b_vmax[i],
                  gw.b_imbal[i], gw.b_curr[i], gw.b_temp[i], gw.b_bal[i], gw.b_flags[i],
                  (gw.b_step[i] === i && gw.b_state[i] === e_state[i] && gw.b_soc[i] === e_soc[i] &&
                   gw.b_vmin[i] === e_vmin[i] && gw.b_vmax[i] === e_vmax[i] && gw.b_imbal[i] === e_imbal[i] &&
                   gw.b_curr[i] === e_curr[i] && gw.b_temp[i] === e_temp[i] && gw.b_bal[i] === e_bal[i] &&
                   gw.b_flags[i] === e_flags[i]) ? "ok" : "MISMATCH");

    row_fail = 0;
    tb_check_eq("BMS frame count", gw.n_bms, 14);
    tb_check_eq("frames with a CRC error", gw.n_bad_crc, 0);
    for (i = 0; i < gw.n_bms && i < 14; i = i + 1) begin
        s = i;
        chk(gw.b_step[i],  i,          "step");
        tb_count(gw.b_state[i] === e_state[i]);
        if (gw.b_state[i] !== e_state[i]) begin
            row_fail = row_fail + 1;
            $fdisplay(tb_out, "  [FAIL] step %0d state : expected %c, actual %c", i, e_state[i], gw.b_state[i]);
        end
        chk(gw.b_soc[i],   e_soc[i],   "soc");
        chk(gw.b_vmin[i],  e_vmin[i],  "vmin");
        chk(gw.b_vmax[i],  e_vmax[i],  "vmax");
        chk(gw.b_imbal[i], e_imbal[i], "imbalance");
        chk(gw.b_curr[i],  e_curr[i],  "current");
        chk(gw.b_temp[i],  e_temp[i],  "temp");
        chk(gw.b_bal[i],   e_bal[i],   "balmask");
        chk(gw.b_flags[i], e_flags[i], "flags");
    end
    $sformat(msg, "%0d field checks over %0d frames: %0d mismatches", 10 * ((gw.n_bms < 14) ? gw.n_bms : 14), gw.n_bms, row_fail);
    tb_note(msg);
    $fdisplay(tb_out, "  CRC on all frames : %0d checked, %0d bad", gw.n_frames, gw.n_bad_crc);

    // the step-10 frame (index 10) is the first with the fault flag -> contactor must be open
    tb_test("Over-voltage fault -> contactor open",
            "cell over-voltage in two consecutive rounds latches the fault in round 10",
            "contactor opened inside round 10, before the $BMS frame that reports the fault");
    if (gw.n_bms > 10) begin
        t_fault_frame = gw.b_time[10];
        $fdisplay(tb_out, "  contactor opened : %0s", (t_contact_open != 0) ? "YES" : "NO");
        $fdisplay(tb_out, "  round 10 start %0t, contactor open %0t, fault frame %0t", exp_ns[9], t_contact_open, t_fault_frame);
        tb_check(t_contact_open != 0 && t_contact_open <= t_fault_frame && n_expiry > 9 &&
                 t_contact_open > exp_ns[9],
                 "contactor opened in round 10 before the fault telemetry was sent (safe)");
        $fdisplay(tb_out, "  round 10 start -> contactor open : %0d ns, contactor open -> fault frame : %0d ns",
                  t_contact_open - exp_ns[9], t_fault_frame - t_contact_open);
        $fdisplay(tb_out, "METRIC bms_round_to_contactor_ns %0d", t_contact_open - exp_ns[9]);
    end
    else
        tb_note("fewer than 11 frames received - the contactor timing could not be measured");

    tb_test("Commands, ECC self-test and attack",
            "'S' status, 'W5000' limit change, 'E' ECC self-test, 20-byte overflow command",
            "$STAT, $NAK (locked limit protected), $ECC with 1 correction, $SEC (>= 1 fault), $SUM");
    tb_check(gw.got_stat, "status reply $STAT received");
    tb_check(gw.got_nak,  "limit change rejected ($NAK) - locked over-voltage limit protected");
    $sformat(msg, "ECC self-test reported ($ECC) with exactly 1 correction (reported %0d)", gw.ecc_val);
    tb_check(gw.got_ecc && gw.ecc_val == 1, msg);
    $sformat(msg, "overflow attack blocked ($SEC, security faults >= 1, reported %0d)", gw.sec_count);
    tb_check(gw.got_sec && gw.sec_count >= 1, msg);
    tb_check(gw.got_sum,  "summary $SUM received");

    if (SAPMU_FW) sapmu_checks;
    tb_finish;
end

endmodule
