// ============================================================
// eval_monitor.vh  -  activity / latency monitor for the evaluation flow
//
// `include inside a wrapper module that instantiates an application bench
// as "t" (t.dut = soc_top, t.gw = app_gateway) and defines:
//   `define EV_NAME  "motor"           label of the run
//   `define EV_ESTOP 1 / 0             measure gpio_in[15] fall -> gpio_out[0] fall
//
// Everything is observed from outside the DUT (ports + the always-on power
// controller counters); nothing in the design or the bench is changed.
// Prints EVAL <name> <metric> <value> lines when the application has sent DONE.
// ============================================================

integer ev_cyc = 0, ev_core = 0, ev_sleep = 0, ev_irq = 0;
integer ev_lat_sum = 0, ev_lat_max = 0, ev_t_irq = -1;
integer ev_t_pin = -1, ev_t_relay = -1;
integer ev_n_exp = 0;
integer ev_exp10 = -1, ev_t_contact = -1;
reg     ev_irq_q = 0, ev_pin_q = 1, ev_contact_seen = 0, ev_done = 0;

always @(posedge t.clk) begin
    if (!t.reset && !ev_done) begin
        ev_cyc = ev_cyc + 1;
        if (t.dut.cpu.core_en)  ev_core  = ev_core + 1;
        if (t.dut.cpu.sleeping) ev_sleep = ev_sleep + 1;
        // interrupt latency: external interrupt line rise -> trap on a core edge
        if (t.dut.irq_external && !ev_irq_q) ev_t_irq = ev_cyc;
        if (t.dut.debug_trap && t.dut.cpu.core_en &&
            t.dut.cpu.core_inst.datapath_inst.csr_inst.interrupt_taken && ev_t_irq >= 0) begin
            ev_irq = ev_irq + 1;
            ev_lat_sum = ev_lat_sum + (ev_cyc - ev_t_irq);
            if (ev_cyc - ev_t_irq > ev_lat_max) ev_lat_max = ev_cyc - ev_t_irq;
            ev_t_irq = -1;
        end
        ev_irq_q <= t.dut.irq_external;
        // e-stop pin -> relay open
        if (`EV_ESTOP) begin
            if (!t.gpio_in[15] && ev_pin_q && ev_t_pin < 0) ev_t_pin = ev_cyc;
            if (ev_t_pin >= 0 && ev_t_relay < 0 && !t.gpio_out[0]) ev_t_relay = ev_cyc;
            ev_pin_q <= t.gpio_in[15];
        end
        // timer expiries (round starts) and the contactor (BMS)
        if (t.dut.periph.timer.tick && t.dut.periph.timer.value_reg == 0) begin
            ev_n_exp = ev_n_exp + 1;
            if (ev_n_exp == 10) ev_exp10 = ev_cyc;
        end
        if (t.gpio_out[0]) ev_contact_seen = 1;
        else if (ev_contact_seen && ev_t_contact < 0) ev_t_contact = ev_cyc;
    end
end

always @(posedge t.gw.done) begin
    ev_done = 1;
    $display("EVAL %0s cycles %0d", `EV_NAME, ev_cyc);
    $display("EVAL %0s core_edges %0d", `EV_NAME, ev_core);
    $display("EVAL %0s sleep_cycles %0d", `EV_NAME, ev_sleep);
    $display("EVAL %0s gated_cycles %0d", `EV_NAME, t.dut.cpu.power_ctrl_inst.gated_cycles);
    $display("EVAL %0s wake_count %0d", `EV_NAME, t.dut.cpu.power_ctrl_inst.wake_count);
    $display("EVAL %0s instructions %0d", `EV_NAME, t.dut.cpu.core_inst.datapath_inst.csr_inst.minstret);
    $display("EVAL %0s interrupts %0d", `EV_NAME, ev_irq);
    if (ev_irq > 0) begin
        $display("EVAL %0s irq_latency_avg_x10 %0d", `EV_NAME, ev_lat_sum * 10 / ev_irq);
        $display("EVAL %0s irq_latency_max %0d", `EV_NAME, ev_lat_max);
    end
    if (`EV_ESTOP && ev_t_relay >= 0)
        $display("EVAL %0s estop_to_relay_cycles %0d", `EV_NAME, ev_t_relay - ev_t_pin);
    if (!`EV_ESTOP && ev_t_contact >= 0 && ev_exp10 >= 0)
        $display("EVAL %0s round_to_contactor_cycles %0d", `EV_NAME, ev_t_contact - ev_exp10);
    $display("EVAL %0s crc_errors %0d", `EV_NAME, t.gw.n_bad_crc);
    $display("EVAL %0s frames %0d", `EV_NAME, t.gw.n_frames);
end
