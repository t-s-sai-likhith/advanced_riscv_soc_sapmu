`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: load_store_unit
//  - byte lane placement + strobes for SB / SH / SW
//  - extraction + sign/zero extension for LB/LH/LW/LBU/LHU
//  - misaligned detection for halfword / word accesses
// ============================================================

module load_store_unit_tb;

`include "tb_report.vh"

reg  [31:0] addr;
reg  [2:0]  funct3;
reg  [31:0] store_data;
reg         MemRead, MemWrite;
reg  [31:0] bus_rdata;
wire [31:0] bus_wdata;
wire [3:0]  bus_wstrb;
wire [31:0] load_data;
wire        misaligned_load, misaligned_store;

load_store_unit dut (
    .addr(addr), .funct3(funct3), .store_data(store_data),
    .MemRead(MemRead), .MemWrite(MemWrite), .bus_rdata(bus_rdata),
    .bus_wdata(bus_wdata), .bus_wstrb(bus_wstrb), .load_data(load_data),
    .misaligned_load(misaligned_load), .misaligned_store(misaligned_store)
);

localparam LB = 3'b000, LH = 3'b001, LW = 3'b010, LBU = 3'b100, LHU = 3'b101;
localparam SB = 3'b000, SH = 3'b001, SW = 3'b010;

function [8*3-1:0] ld_name;
    input [2:0] f;
    case (f)
        LB: ld_name = "LB "; LH: ld_name = "LH "; LW: ld_name = "LW ";
        LBU: ld_name = "LBU"; LHU: ld_name = "LHU"; default: ld_name = "?? ";
    endcase
endfunction

function [8*2-1:0] st_name;
    input [2:0] f;
    case (f)
        SB: st_name = "SB"; SH: st_name = "SH"; SW: st_name = "SW"; default: st_name = "??";
    endcase
endfunction

task check_load;
    input [2:0]  f3;
    input [1:0]  offset;
    input [31:0] expected;
    input        exp_misaligned;
    reg ok;
    begin
        MemRead = 1; MemWrite = 0; funct3 = f3;
        addr = 32'h20000100 | offset;
        #1;
        ok = (misaligned_load === exp_misaligned && misaligned_store === 1'b0 &&
              (exp_misaligned || load_data === expected));
        tb_count(ok);
        if (exp_misaligned)
            $fdisplay(tb_out, "  [%s] %s offset %0d : misaligned_load=%b (expected 1 -> exception, data ignored)",
                      ok ? "PASS" : "FAIL", ld_name(f3), offset, misaligned_load);
        else
            $fdisplay(tb_out, "  [%s] %s offset %0d : load_data=0x%08h | expected 0x%08h, misaligned=%b",
                      ok ? "PASS" : "FAIL", ld_name(f3), offset, load_data, expected, misaligned_load);
    end
endtask

task check_store;
    input [2:0]  f3;
    input [1:0]  offset;
    input [31:0] exp_wdata;
    input [3:0]  exp_wstrb;
    input        exp_misaligned;
    reg ok;
    begin
        MemRead = 0; MemWrite = 1; funct3 = f3;
        addr = 32'h20000100 | offset;
        #1;
        ok = (misaligned_store === exp_misaligned && misaligned_load === 1'b0 &&
              (exp_misaligned || (bus_wdata === exp_wdata && bus_wstrb === exp_wstrb)));
        tb_count(ok);
        if (exp_misaligned)
            $fdisplay(tb_out, "  [%s] %s offset %0d : misaligned_store=%b (expected 1 -> exception)",
                      ok ? "PASS" : "FAIL", st_name(f3), offset, misaligned_store);
        else
            $fdisplay(tb_out, "  [%s] %s offset %0d : wdata=0x%08h wstrb=%b | expected 0x%08h / %b",
                      ok ? "PASS" : "FAIL", st_name(f3), offset, bus_wdata, bus_wstrb, exp_wdata, exp_wstrb);
    end
endtask

initial begin
    tb_begin("load_store_unit_tb", "load_store_unit",
             "byte-lane handling of loads and stores: sign / zero extension of LB LH LW LBU LHU, data replication and byte strobes of SB SH SW, misaligned half-word / word detection, and no misaligned flag without an access");
    tb_watchdog(100000);

    bus_rdata  = 32'h80FF7F01;
    store_data = 32'hAABBCCDD;
    tb_section("Memory word read = 0x80FF7F01 (bytes 3..0 = 80 FF 7F 01); store data = 0xAABBCCDD; base address 0x20000100");

    // ---------------- loads ----------------
    tb_test("Loads: lane extraction and sign / zero extension",
            "LB at offsets 0..3, LBU 2..3, LH 0 / 2, LHU 2, LW 0",
            "selected byte / half-word, sign-extended for LB / LH, zero-extended for LBU / LHU");
    check_load(LB,  0, 32'h00000001, 0);
    check_load(LB,  1, 32'h0000007F, 0);
    check_load(LB,  2, 32'hFFFFFFFF, 0);
    check_load(LB,  3, 32'hFFFFFF80, 0);
    check_load(LBU, 2, 32'h000000FF, 0);
    check_load(LBU, 3, 32'h00000080, 0);
    check_load(LH,  0, 32'h00007F01, 0);
    check_load(LH,  2, 32'hFFFF80FF, 0);
    check_load(LHU, 2, 32'h000080FF, 0);
    check_load(LW,  0, 32'h80FF7F01, 0);

    tb_test("Misaligned loads",
            "LH at offset 1, LHU at 3, LW at 1 / 2 / 3",
            "misaligned_load = 1 (the CPU raises a load-address-misaligned exception)");
    check_load(LH,  1, 0, 1);              // misaligned
    check_load(LHU, 3, 0, 1);
    check_load(LW,  1, 0, 1);
    check_load(LW,  2, 0, 1);
    check_load(LW,  3, 0, 1);

    // ---------------- stores ---------------
    tb_test("Stores: data replication and byte strobes",
            "SB at offsets 0..3, SH at 0 / 2, SW at 0",
            "byte / half-word replicated on all lanes, wstrb selects the written lanes");
    check_store(SB, 0, 32'hDDDDDDDD, 4'b0001, 0);
    check_store(SB, 1, 32'hDDDDDDDD, 4'b0010, 0);
    check_store(SB, 2, 32'hDDDDDDDD, 4'b0100, 0);
    check_store(SB, 3, 32'hDDDDDDDD, 4'b1000, 0);
    check_store(SH, 0, 32'hCCDDCCDD, 4'b0011, 0);
    check_store(SH, 2, 32'hCCDDCCDD, 4'b1100, 0);
    check_store(SW, 0, 32'hAABBCCDD, 4'b1111, 0);

    tb_test("Misaligned stores",
            "SH at offset 1 / 3, SW at offset 2",
            "misaligned_store = 1");
    check_store(SH, 1, 0, 0, 1);           // misaligned
    check_store(SH, 3, 0, 0, 1);
    check_store(SW, 2, 0, 0, 1);

    // No access -> never misaligned
    tb_test("No access, no misaligned flag",
            "MemRead = MemWrite = 0, LW, address 0x3",
            "misaligned_load = misaligned_store = 0");
    MemRead = 0; MemWrite = 0; funct3 = LW; addr = 32'h3; #1;
    tb_check(!misaligned_load && !misaligned_store, "no misaligned flag without an access");

    tb_finish;
end

endmodule
