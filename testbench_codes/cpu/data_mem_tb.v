`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: data_mem
//  - word write / read back
//  - byte strobes write only the selected lanes (SB / SH)
//  - we = 0 never writes
//  - read is combinational, write happens on the clock edge
//  - different addresses hold different data
// Every write cycle is logged (address, data, byte strobes).
// ============================================================

module data_mem_tb;

`include "tb_report.vh"

reg         clk = 0;
reg         we;
reg  [3:0]  wstrb;
reg  [31:0] addr, write_data;
wire [31:0] read_data;

data_mem dut (.clk(clk), .we(we), .wstrb(wstrb), .addr(addr),
              .write_data(write_data), .read_data(read_data));

always #5 clk = ~clk;

// log every clock edge that writes
always @(posedge clk)
    if (we)
        $fdisplay(tb_out, "  [%t] WRITE addr=0x%08h data=0x%08h wstrb=%b (bytes written: %0s%0s%0s%0s)",
                  $time, addr, write_data, wstrb,
                  wstrb[3] ? "3 " : "", wstrb[2] ? "2 " : "", wstrb[1] ? "1 " : "", wstrb[0] ? "0" : "");

reg [8*120-1:0] msg;

task write_word;
    input [31:0] a, d;
    input [3:0]  s;
    begin
        @(negedge clk);
        addr = a; write_data = d; wstrb = s; we = 1;
        @(negedge clk);
        we = 0;
    end
endtask

task expect_read;
    input [31:0] a, expected;
    input [8*28-1:0] what;
    begin
        addr = a;
        #1;
        $sformat(msg, "%0s : read 0x%08h", what, a);
        tb_check_eq(msg, read_data, expected);
    end
endtask

initial begin
    tb_begin("data_mem_tb", "data_mem",
             "data memory: word write / read, byte and half-word strobes, no write when we = 0, write takes effect only at the clock edge, first and last word of the 4 KB array");
    tb_watchdog(100000);

    we = 0; wstrb = 0; addr = 0; write_data = 0;

    tb_test("Initial content and word write",
            "read 0x20000000, then SW 0xDEADBEEF there",
            "0 before the write, 0xDEADBEEF after");
    expect_read(32'h20000000, 32'h0, "initial zero");
    write_word(32'h20000000, 32'hDEADBEEF, 4'b1111);
    expect_read(32'h20000000, 32'hDEADBEEF, "SW / LW");

    tb_test("Byte and half-word strobes",
            "clear word 0x20000004; SB 0xAB to lane 2 (wstrb 0100); SH 0x1234 to lanes 1:0 (wstrb 0011)",
            "only the strobed lanes change: 0x00AB0000, then 0x00AB1234");
    write_word(32'h20000004, 32'h00000000, 4'b1111);
    write_word(32'h20000004, 32'hABABABAB, 4'b0100);           // SB to byte 2
    expect_read(32'h20000004, 32'h00AB0000, "byte lane 2 only");
    write_word(32'h20000004, 32'h12341234, 4'b0011);           // SH to low half
    expect_read(32'h20000004, 32'h00AB1234, "half lane 0 only");

    tb_test("No write when we = 0",
            "addr 0x20000000, data 0, wstrb 1111, we = 0 over a clock edge",
            "word keeps 0xDEADBEEF");
    @(negedge clk);                                            // we = 0
    addr = 32'h20000000; write_data = 32'h0; wstrb = 4'b1111; we = 0;
    @(negedge clk);
    expect_read(32'h20000000, 32'hDEADBEEF, "no write when we=0");

    tb_test("Write happens at the clock edge (synchronous write, asynchronous read)",
            "we = 1 with 0x55AA55AA to 0x20000008, read before and after the rising edge",
            "old value 0 before the edge, 0x55AA55AA after");
    @(negedge clk);                                            // sync write
    addr = 32'h20000008; write_data = 32'h55AA55AA; wstrb = 4'b1111; we = 1;
    #1 expect_read(32'h20000008, 32'h0, "old data before edge");
    @(posedge clk); #1;
    we = 0;
    expect_read(32'h20000008, 32'h55AA55AA, "new data after edge");

    tb_test("Last word and address independence",
            "SW 0xCAFEF00D to 0x20000FFC (last word of 4 KB)",
            "last word holds its value, first word is unchanged");
    write_word(32'h20000FFC, 32'hCAFEF00D, 4'b1111);           // last word
    expect_read(32'h20000FFC, 32'hCAFEF00D, "last word");
    expect_read(32'h20000000, 32'hDEADBEEF, "first word unchanged");

    tb_finish;
end

endmodule
