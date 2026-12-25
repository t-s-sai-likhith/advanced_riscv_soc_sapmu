`timescale 1ns / 1ps

// ============================================================
// Evaluation wrappers around the SAPMU application benches (enhanced RTL
// only). Same monitor as eval_apps_tb.v, plus the SAPMU mode-cycle counters.
// ============================================================

// configuration B: enhanced RTL built WITHOUT the SAPMU, original firmware
module eval_motor_sap0_tb;
app_motor_tb t ();
defparam t.dut.SAPMU = 0;
`define EV_NAME  "motor_sap0"
`define EV_ESTOP 1
`include "eval_monitor.vh"
`undef EV_NAME
`undef EV_ESTOP
endmodule

module eval_bms_sap0_tb;
app_bms_tb t ();
defparam t.dut.SAPMU = 0;
`define EV_NAME  "bms_sap0"
`define EV_ESTOP 0
`include "eval_monitor.vh"
`undef EV_NAME
`undef EV_ESTOP
endmodule

module eval_motor_sapmu_tb;
app_motor_tb #(.SAPMU_FW(1)) t ();
`define EV_NAME  "motor_sapmu"
`define EV_ESTOP 1
`include "eval_monitor.vh"
always @(posedge t.gw.done) begin
    $display("EVAL motor_sapmu mode_cycles_n %0d", t.dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.cyc_n);
    $display("EVAL motor_sapmu mode_cycles_w %0d", t.dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.cyc_w);
    $display("EVAL motor_sapmu mode_cycles_c %0d", t.dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.cyc_c);
    $display("EVAL motor_sapmu transitions %0d", t.dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.trans);
end
`undef EV_NAME
`undef EV_ESTOP
endmodule

module eval_bms_sapmu_tb;
app_bms_tb #(.SAPMU_FW(1)) t ();
`define EV_NAME  "bms_sapmu"
`define EV_ESTOP 0
`include "eval_monitor.vh"
always @(posedge t.gw.done) begin
    $display("EVAL bms_sapmu mode_cycles_n %0d", t.dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.cyc_n);
    $display("EVAL bms_sapmu mode_cycles_w %0d", t.dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.cyc_w);
    $display("EVAL bms_sapmu mode_cycles_c %0d", t.dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.cyc_c);
    $display("EVAL bms_sapmu transitions %0d", t.dut.cpu.power_ctrl_inst.sapmu_inst.sapmu.trans);
end
`undef EV_NAME
`undef EV_ESTOP
endmodule
