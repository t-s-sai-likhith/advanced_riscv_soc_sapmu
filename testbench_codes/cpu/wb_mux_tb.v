`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// UNIT TEST: wb_mux  (all 5 write-back sources + default)
// ============================================================

module wb_mux_tb;

`include "tb_report.vh"

reg  [2:0]  WBSelect;
reg  [31:0] alu_result, mem_data, pc_plus4, immediate, csr_data;
wire [31:0] write_back_data;

wb_mux dut (
    .WBSelect(WBSelect), .alu_result(alu_result), .mem_data(mem_data),
    .pc_plus4(pc_plus4), .immediate(immediate), .csr_data(csr_data),
    .write_back_data(write_back_data)
);

reg [8*120-1:0] msg;

task check;
    input [2:0]  sel;
    input [31:0] expected;
    input [8*8-1:0] name;
    begin
        WBSelect = sel;
        #1;
        $sformat(msg, "WBSelect=%b (%0s) -> write_back_data", sel, name);
        tb_check_eq(msg, write_back_data, expected);
    end
endtask

initial begin
    tb_begin("wb_mux_tb", "wb_mux",
             "register write-back source selection: ALU result, memory data, PC+4 (JAL/JALR link), immediate (LUI), CSR read data; an unused select code gives 0");
    tb_watchdog(100000);

    alu_result = 32'hAAAA0001;
    mem_data   = 32'hBBBB0002;
    pc_plus4   = 32'hCCCC0003;
    immediate  = 32'hDDDD0004;
    csr_data   = 32'hEEEE0005;
    tb_section("Inputs carry distinct patterns: ALU=0xAAAA0001 MEM=0xBBBB0002 PC+4=0xCCCC0003 IMM=0xDDDD0004 CSR=0xEEEE0005");

    tb_test("Every write-back source",
            "WBSelect = ALU, MEM, PC4, IMM, CSR, 111",
            "the selected input appears on write_back_data; 111 gives 0");
    check(`WB_ALU, 32'hAAAA0001, "ALU");
    check(`WB_MEM, 32'hBBBB0002, "MEM");
    check(`WB_PC4, 32'hCCCC0003, "PC+4");
    check(`WB_IMM, 32'hDDDD0004, "IMM");
    check(`WB_CSR, 32'hEEEE0005, "CSR");
    check(3'b111,  32'h00000000, "unused");

    tb_finish;
end

endmodule
