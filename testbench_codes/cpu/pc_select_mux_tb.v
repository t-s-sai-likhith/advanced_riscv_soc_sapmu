`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// UNIT TEST: pc_select_mux
// Every PCSelect value, branch taken / not taken, and the
// pc_redirect flag used for the misaligned-target check.
// ============================================================

module pc_select_mux_tb;

`include "tb_report.vh"

reg  [1:0]  PCSelect;
reg         branch_taken;
reg  [31:0] pc_plus4, branch_target, jal_target, jalr_target;
wire [31:0] next_pc;
wire        pc_redirect;

pc_select_mux dut (
    .PCSelect(PCSelect), .branch_taken(branch_taken),
    .pc_plus4(pc_plus4), .branch_target(branch_target),
    .jal_target(jal_target), .jalr_target(jalr_target),
    .next_pc(next_pc), .pc_redirect(pc_redirect)
);

reg [8*120-1:0] msg;

task check;
    input [1:0]  sel;
    input        taken;
    input [31:0] exp_pc;
    input        exp_redirect;
    input [8*24-1:0] name;
    begin
        PCSelect = sel; branch_taken = taken;
        #1;
        $fdisplay(tb_out, "  case %0s : PCSelect=%b branch_taken=%b", name, sel, taken);
        tb_check_eq("    next_pc", next_pc, exp_pc);
        tb_check_eq("    pc_redirect", pc_redirect, exp_redirect);
    end
endtask

initial begin
    tb_begin("pc_select_mux_tb", "pc_select_mux",
             "next-PC selection: PC+4, branch target (only if taken), JAL target, JALR target, and the pc_redirect flag that marks a control transfer");
    tb_watchdog(100000);

    pc_plus4      = 32'h00000104;
    branch_target = 32'h00000200;
    jal_target    = 32'h00000300;
    jalr_target   = 32'h00000400;
    tb_section("Fixed inputs: PC+4 = 0x104, branch = 0x200, JAL = 0x300, JALR = 0x400");

    tb_test("Every PCSelect value",
            "PCSelect = PLUS4 / BRANCH / JAL / JALR with branch_taken = 0 / 1",
            "PC+4 unless a taken branch or a jump; pc_redirect = 1 only for a transfer");
    check(`PC_PLUS4,  0, 32'h104, 0, "PC+4");
    check(`PC_PLUS4,  1, 32'h104, 0, "PC+4 (taken ign.)");
    check(`PC_BRANCH, 0, 32'h104, 0, "branch not taken");
    check(`PC_BRANCH, 1, 32'h200, 1, "branch taken");
    check(`PC_JAL,    0, 32'h300, 1, "JAL");
    check(`PC_JALR,   0, 32'h400, 1, "JALR");

    tb_finish;
end

endmodule
