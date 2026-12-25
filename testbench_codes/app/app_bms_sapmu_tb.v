`timescale 1ns / 1ps

// ============================================================
// APPLICATION 2 with the SAPMU: app_bms_tb running bms_node_sapmu.s
// (all original checks + the SAPMU checks, see app_bms_tb.v)
// ============================================================

module app_bms_sapmu_tb;

app_bms_tb #(.SAPMU_FW(1)) t ();

endmodule
