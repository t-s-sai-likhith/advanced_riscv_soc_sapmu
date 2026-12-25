`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: sync_fifo
//  order preserved, full/empty flags, count, writes when full
//  and reads when empty ignored, simultaneous read + write.
// Every push / pop and every change of the full / empty flags is
// logged with its time.
// ============================================================

module sync_fifo_tb;

`include "tb_report.vh"

reg        clk = 0;
reg        rst_n;
reg        wr_en, rd_en;
reg  [7:0] wr_data;
wire [7:0] rd_data;
wire       full, empty;
wire [3:0] count;

sync_fifo #(.WIDTH(8), .DEPTH(8)) dut (
    .clk(clk), .rst_n(rst_n), .wr_en(wr_en), .wr_data(wr_data),
    .rd_en(rd_en), .rd_data(rd_data), .full(full), .empty(empty), .count(count)
);

always #5 clk = ~clk;

integer i;
reg     quiet = 0;
reg [8*120-1:0] msg;

// ---- signal logging ----
always @(rst_n)
    tb_event("RESET", !rst_n ? "rst_n = 0 (FIFO emptied)" : "rst_n = 1 (reset released)");
always @(posedge clk) if (rst_n && !quiet) begin
    if (wr_en)
        $fdisplay(tb_out, "  [%t] PUSH 0x%02h%0s   (count before = %0d)", $time, wr_data,
                  (full && !rd_en) ? "  -> IGNORED, FIFO full" : "", count);
    if (rd_en)
        $fdisplay(tb_out, "  [%t] POP  0x%02h%0s   (count before = %0d)", $time, rd_data,
                  empty ? "  -> IGNORED, FIFO empty" : "", count);
end
always @(full)  if (rst_n && !quiet) $fdisplay(tb_out, "  [%t] >> FLAG : full  = %b (count = %0d)", $time, full, count);
always @(empty) if (rst_n && !quiet) $fdisplay(tb_out, "  [%t] >> FLAG : empty = %b (count = %0d)", $time, empty, count);

task check;
    input [31:0] got, expected;
    input [8*40-1:0] what;
    begin
        tb_check_eq(what, got, expected);
    end
endtask

task push;
    input [7:0] d;
    begin
        @(negedge clk); wr_en = 1; wr_data = d;
        @(negedge clk); wr_en = 0;
    end
endtask

task pop;
    output [7:0] d;
    begin
        @(negedge clk); d = rd_data; rd_en = 1;
        @(negedge clk); rd_en = 0;
    end
endtask

reg [7:0] v;

initial begin
    tb_begin("sync_fifo_tb", "sync_fifo (8 bits x 8 entries)",
             "synchronous FIFO: data order, full / empty flags and count, write when full and read when empty ignored, simultaneous read + write, wrap-around of the pointers");
    tb_watchdog(100000);

    wr_en = 0; rd_en = 0; wr_data = 0;
    rst_n = 0; #22 rst_n = 1;

    tb_test("Reset state",
            "rst_n low for 22 ns",
            "empty = 1, full = 0");
    check(empty, 1, "empty after reset");
    check(full,  0, "not full after reset");

    // Fill completely
    tb_test("Fill to full, write when full",
            "push 0x10..0x17, then push 0xEE",
            "full = 1 and count = 8 after 8 pushes; the 9th push is ignored");
    for (i = 0; i < 8; i = i + 1) push(8'h10 + i);
    check(full,  1, "full after 8 writes");
    check(count, 8, "count = 8");

    push(8'hEE);                                  // must be ignored
    check(count, 8, "write when full ignored");

    // Drain in order
    tb_test("Drain in order, read when empty",
            "pop 8 times, then pop once more",
            "0x10..0x17 in write order, empty afterwards; the extra pop changes nothing");
    for (i = 0; i < 8; i = i + 1) begin
        pop(v);
        $sformat(msg, "FIFO order: pop %0d", i);
        check(v, 8'h10 + i, msg);
    end
    check(empty, 1, "empty after 8 reads");

    pop(v);                                       // read when empty: no change
    check(count, 0, "read when empty ignored");

    // Simultaneous read + write keeps count constant
    tb_test("Simultaneous read and write",
            "push 0xA1, 0xA2; then wr_en (0xA3) and rd_en in the same cycle",
            "count stays 2; remaining data 0xA2 then 0xA3");
    push(8'hA1);
    push(8'hA2);
    @(negedge clk); wr_en = 1; wr_data = 8'hA3; rd_en = 1;
    @(negedge clk); wr_en = 0; rd_en = 0;
    check(count, 2, "count after simultaneous rd+wr");
    pop(v); check(v, 8'hA2, "data after simultaneous rd+wr (1)");
    pop(v); check(v, 8'hA3, "data after simultaneous rd+wr (2)");

    // Wrap-around: push/pop 20 values through
    tb_test("Pointer wrap-around",
            "20 x (push i, pop) - the pointers wrap 2.5 times around the 8 entries",
            "every value comes out unchanged");
    quiet = 1;
    for (i = 0; i < 20; i = i + 1) begin
        push(i);
        pop(v);
        $sformat(msg, "wrap-around data %0d", i);
        tb_count(v === i);
        if (v !== i) $fdisplay(tb_out, "  [FAIL] %0s : expected 0x%02h, actual 0x%02h", msg, i[7:0], v);
    end
    quiet = 0;
    $fdisplay(tb_out, "  20 values passed through the FIFO (push / pop log suppressed) -> %0d failures", tb_t_fail);

    tb_finish;
end

endmodule
