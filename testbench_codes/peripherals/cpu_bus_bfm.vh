// ============================================================
// cpu_bus_bfm.vh  -  drives the bus exactly like the RV32I core
//
// `include INSIDE a testbench module that declares:
//   reg clk;  reg [31:0] cpu_addr, cpu_wdata; reg [3:0] cpu_wstrb;
//   reg cpu_we, cpu_re;  wire [31:0] cpu_rdata;
//   wire cpu_ready, cpu_error;
// and a function giving a readable name of an address:
//   function [8*12-1:0] addr_name; input [31:0] a; ...
//
// The core puts a request on the bus and HOLDS it (stalled)
// until cpu_ready = 1 at a rising clock edge; the next
// instruction can start a new request right after that edge.
// Call these tasks 1 ns after a rising edge.
//
// This file also includes the common reporting library
// (tb_report.vh): every access is logged with time, address
// name, data, the number of clock cycles it took and the error
// flag (set bus_verbose = 0 to silence long loops).
// ============================================================

`include "tb_report.vh"

reg     last_error;
integer last_cycles;          // clock cycles the access took
reg     bus_verbose = 1'b1;
integer bus_accesses = 0;

task cpu_write;
    input [31:0] addr;
    input [31:0] data;
    begin
        cpu_addr = addr; cpu_wdata = data; cpu_wstrb = 4'hF;
        cpu_we = 1'b1;   cpu_re = 1'b0;
        last_cycles = 1;
        @(posedge clk);
        while (cpu_ready !== 1'b1) begin
            @(posedge clk);
            last_cycles = last_cycles + 1;
        end
        last_error = cpu_error;
        bus_accesses = bus_accesses + 1;
        if (bus_verbose)
            $fdisplay(tb_out, "  [%t] CPU WRITE 0x%08h %s <= 0x%08h   (%0d cycles%0s)",
                      $time, addr, addr_name(addr), data, last_cycles, cpu_error ? ", BUS ERROR" : "");
        #1 cpu_we = 1'b0;
    end
endtask

task cpu_read;
    input  [31:0] addr;
    output [31:0] data;
    begin
        cpu_addr = addr; cpu_we = 1'b0; cpu_re = 1'b1; cpu_wstrb = 4'h0;
        last_cycles = 1;
        @(posedge clk);
        while (cpu_ready !== 1'b1) begin
            @(posedge clk);
            last_cycles = last_cycles + 1;
        end
        data       = cpu_rdata;
        last_error = cpu_error;
        bus_accesses = bus_accesses + 1;
        if (bus_verbose)
            $fdisplay(tb_out, "  [%t] CPU READ  0x%08h %s => 0x%08h   (%0d cycles%0s)",
                      $time, addr, addr_name(addr), cpu_rdata, last_cycles, cpu_error ? ", BUS ERROR" : "");
        #1 cpu_re = 1'b0;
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
        $fdisplay(tb_out, "  bus accesses performed: %0d", bus_accesses);
        tb_finish;
    end
endtask
