`timescale 1ns / 1ps

// ============================================================
// Evaluation wrappers around the ORIGINAL application benches.
// Compiles against the original project RTL (config A) and against the
// enhanced RTL (configs B / C ...): only ports and long-standing internal
// names (core_en, sleeping, timer tick) are observed.
// ============================================================

module eval_motor_tb;
app_motor_tb t ();
`define EV_NAME  "motor"
`define EV_ESTOP 1
`include "eval_monitor.vh"
`undef EV_NAME
`undef EV_ESTOP
endmodule

module eval_bms_tb;
app_bms_tb t ();
`define EV_NAME  "bms"
`define EV_ESTOP 0
`include "eval_monitor.vh"
`undef EV_NAME
`undef EV_ESTOP
endmodule
