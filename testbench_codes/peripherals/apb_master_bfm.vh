// ============================================================
// apb_master_bfm.vh  -  APB master tasks + check helpers
//
// `include this INSIDE a testbench module that declares:
//   reg         PCLK, PSEL, PENABLE, PWRITE;
//   reg  [11:0] PADDR;   reg [31:0] PWDATA;
//   wire [31:0] PRDATA;  wire PREADY, PSLVERR;
// and a function giving the register name of an address:
//   function [8*8-1:0] reg_name; input [11:0] a; ...
//
// Every transfer follows the APB protocol exactly:
//   SETUP  : PSEL = 1, PENABLE = 0   (1 cycle)
//   ACCESS : PSEL = 1, PENABLE = 1   (until PREADY = 1)
// Inputs change 1 ns after the rising clock edge; PREADY,
// PRDATA and PSLVERR are sampled exactly at the rising edge
// that completes the transfer (as a real APB master does).
//
// This file also includes the common reporting library
// (tb_report.vh): every transfer is logged with time, register
// name, data, wait states and PSLVERR (set apb_verbose = 0 to
// silence long loops); check() / finish_test() report through it.
// ============================================================

`include "tb_report.vh"

reg     last_slverr;
reg     apb_verbose = 1'b1;
integer apb_waits;
integer apb_transfers = 0;

task apb_idle;
    begin
        PSEL = 1'b0; PENABLE = 1'b0; PWRITE = 1'b0; PADDR = 12'h0; PWDATA = 32'h0;
    end
endtask

task apb_write;
    input [11:0] addr;
    input [31:0] data;
    begin
        @(posedge PCLK); #1;
        PSEL = 1'b1; PENABLE = 1'b0; PWRITE = 1'b1; PADDR = addr; PWDATA = data;
        @(posedge PCLK); #1;
        PENABLE = 1'b1;
        apb_waits = 0;
        @(posedge PCLK);                          // response sampled at the edge
        while (PREADY !== 1'b1) begin @(posedge PCLK); apb_waits = apb_waits + 1; end
        last_slverr = PSLVERR;
        apb_transfers = apb_transfers + 1;
        if (apb_verbose)
            $fdisplay(tb_out, "  [%t] APB WRITE %s (0x%03h) <= 0x%08h   [%0d wait state%0s%0s]",
                      $time, reg_name(addr), addr, data, apb_waits, (apb_waits == 1) ? "" : "s",
                      PSLVERR ? ", PSLVERR = 1 (slave error)" : "");
        #1;
        PSEL = 1'b0; PENABLE = 1'b0; PWRITE = 1'b0;
    end
endtask

task apb_read;
    input  [11:0] addr;
    output [31:0] data;
    begin
        @(posedge PCLK); #1;
        PSEL = 1'b1; PENABLE = 1'b0; PWRITE = 1'b0; PADDR = addr;
        @(posedge PCLK); #1;
        PENABLE = 1'b1;
        apb_waits = 0;
        @(posedge PCLK);                          // response sampled at the edge
        while (PREADY !== 1'b1) begin @(posedge PCLK); apb_waits = apb_waits + 1; end
        data        = PRDATA;
        last_slverr = PSLVERR;
        apb_transfers = apb_transfers + 1;
        if (apb_verbose)
            $fdisplay(tb_out, "  [%t] APB READ  %s (0x%03h) => 0x%08h   [%0d wait state%0s%0s]",
                      $time, reg_name(addr), addr, PRDATA, apb_waits, (apb_waits == 1) ? "" : "s",
                      PSLVERR ? ", PSLVERR = 1 (slave error)" : "");
        #1;
        PSEL = 1'b0; PENABLE = 1'b0;
    end
endtask

task check;
    input [31:0] got;
    input [31:0] expected;
    input [8*60-1:0] what;
    begin
        tb_check_eq(what, got, expected);
    end
endtask

task finish_test;
    begin
        $fdisplay(tb_out, "");
        $fdisplay(tb_out, "  APB transfers performed: %0d", apb_transfers);
        tb_finish;
    end
endtask
