`timescale 1ns / 1ps

// ============================================================
// APPLICATION 1 with the SAPMU: app_motor_tb running motor_node_sapmu.s
// (all original checks + the SAPMU checks, see app_motor_tb.v)
// ============================================================

module app_motor_sapmu_tb;

app_motor_tb #(.SAPMU_FW(1)) t ();

endmodule
