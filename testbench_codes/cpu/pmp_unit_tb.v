`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: pmp_unit
//
//  * NAPOT: every region size from 8 bytes to 4 GB (k = 0..29 trailing
//    ones): first / last word inside, words just outside
//  * TOR: lower bound included, upper bound excluded, entry 0 from 0
//  * NA4: exactly one word
//  * an unlocked entry never denies; a locked entry applies its R/W/X
//  * priority: the lowest-numbered matching entry decides
//  * lock rules + WARL
// Entries are written through the CSR port like the CPU does.
// ============================================================

module pmp_unit_tb;

`include "tb_report.vh"

reg clk = 1'b0;
always #5 clk = ~clk;

reg         reset;
reg  [11:0] csr_addr;
reg         csr_we;
reg  [31:0] csr_wdata;
wire        csr_hit;
wire [31:0] csr_rdata;
reg  [31:0] faddr, daddr;
wire        xf, rf, wf;

pmp_unit #(.PMP(1)) dut (
    .clk(clk), .reset(reset),
    .csr_addr(csr_addr), .csr_we(csr_we), .csr_wdata(csr_wdata),
    .csr_hit(csr_hit), .csr_rdata(csr_rdata),
    .fetch_addr(faddr), .data_addr(daddr),
    .x_fault(xf), .r_fault(rf), .w_fault(wf)
);

integer k, grp_fail;
reg     verbose;

task csr_write;
    input [11:0] a;
    input [31:0] v;
    begin
        @(negedge clk);
        csr_addr = a; csr_wdata = v; csr_we = 1'b1;
        if (verbose)
            $fdisplay(tb_out, "  [%t] CSR write %s = 0x%08h", $time,
                      (a == 12'h3A0) ? "pmpcfg0  " : (a == 12'h3B0) ? "pmpaddr0 " : (a == 12'h3B1) ? "pmpaddr1 " :
                      (a == 12'h3B2) ? "pmpaddr2 " : (a == 12'h3B3) ? "pmpaddr3 " : "(csr)    ", v);
        @(negedge clk);
        csr_we = 1'b0;
    end
endtask

task csr_read;
    input  [11:0] a;
    output [31:0] v;
    begin
        csr_addr = a;
        #1 v = csr_rdata;
    end
endtask

// expected faults at address a: {x, r, w}
task expect_at;
    input [31:0] a;
    input [2:0]  exp;
    input [8*44-1:0] what;
    begin
        faddr = a; daddr = a;
        #1;
        tb_count({xf, rf, wf} === exp);
        if ({xf, rf, wf} !== exp) grp_fail = grp_fail + 1;
        if (verbose || {xf, rf, wf} !== exp)
            $fdisplay(tb_out, "  [%s] %0s : addr 0x%08h -> fetch %s, read %s, write %s   (fault bits xrw = %b, expected %b)",
                      ({xf, rf, wf} === exp) ? "PASS" : "FAIL", what, a,
                      xf ? "DENIED " : "allowed", rf ? "DENIED " : "allowed", wf ? "DENIED " : "allowed",
                      {xf, rf, wf}, exp);
    end
endtask

reg [31:0] v, base, size, pa;

always @(reset)
    if (verbose) tb_event("RESET", reset ? "reset asserted (all PMP entries OFF, unlocked)" : "reset released");

initial begin
    tb_begin("pmp_unit_tb", "pmp_unit (4 entries)",
             "RISC-V physical memory protection subset: NAPOT regions of every size 8 B .. 4 GB, TOR and NA4 matching, lowest-numbered entry wins, locked entries apply R/W/X, lock rules (locked entry and the lower bound of a locked TOR entry frozen) and WARL fields");
    tb_watchdog(1000000);
    verbose = 1;

    reset = 1'b1; csr_we = 0; csr_addr = 0; csr_wdata = 0; faddr = 0; daddr = 0;
    repeat (2) @(posedge clk);
    @(negedge clk) reset = 1'b0;

    // nothing configured: everything allowed
    tb_test("Reset: no entry configured",
            "addresses 0x00000000 and 0xFFFFFFFC",
            "every fetch / read / write allowed");
    grp_fail = 0;
    expect_at(32'h0000_0000, 3'b000, "reset");
    expect_at(32'hFFFF_FFFC, 3'b000, "reset");

    // ---------------- NAPOT sizes (entry 3, locked, no permission) ----------------
    // a locked entry cannot be re-programmed: reset before every size
    tb_test("NAPOT regions of every size (8 B .. 4 GB)",
            "entry 3 = locked NAPOT with no permission; k = 0..29 trailing ones in pmpaddr3 (reset before each size)",
            "first and last word of the region denied for X/R/W, the words just outside allowed");
    grp_fail = 0;
    $fdisplay(tb_out, "   k | region size  | base       | pmpaddr3   | result");
    for (k = 0; k < 30; k = k + 1) begin
        verbose = 0;
        reset = 1'b1;
        @(negedge clk) reset = 1'b0;
        size = 32'd8 << k;                                  // bytes
        base = (k < 28) ? (32'h4000_0000 & ~(size - 1)) : 32'h0;
        pa   = (base >> 2) | ((32'd1 << k) - 1);            // k trailing ones
        csr_write(12'h3B3, pa);
        csr_write(12'h3A0, 32'h9800_0000);                  // entry 3: L | NAPOT, no perm
        begin : one_size
            integer f0;
            f0 = grp_fail;
            expect_at(base,              3'b111, "NAPOT first word");
            expect_at(base + size - 4,   3'b111, "NAPOT last word");
            if (base != 0)
                expect_at(base - 4,      3'b000, "NAPOT word before");
            if (base + size != 0)
                expect_at(base + size,   3'b000, "NAPOT word after");
            if (k < 28)
                $fdisplay(tb_out, "  %2d | %10d B | 0x%08h | 0x%08h | %s", k, size, base, pa, (grp_fail == f0) ? "PASS" : "FAIL");
            else
                $fdisplay(tb_out, "  %2d | %s | 0x%08h | 0x%08h | %s", k, (k == 28) ? "      2 GB  " : "      4 GB  ",
                          base, pa, (grp_fail == f0) ? "PASS" : "FAIL");
        end
    end
    verbose = 1;
    $fdisplay(tb_out, "  NAPOT: 30 region sizes (8 B .. 4 GB) -> %0d boundary failures", grp_fail);

    // ---------------- TOR + NA4 + priority ----------------
    tb_test("TOR, NA4 and priority",
            "entry 0 TOR [0, 0x20000100) X; entry 1 TOR [0x20000100, 0x20000200) R; entry 2 NA4 0x20000300 RW; entry 3 NAPOT 512 B at 0x20000200 (none); all locked",
            "TOR lower bound included, upper bound excluded; NA4 = one word; lowest-numbered matching entry decides");
    grp_fail = 0;
    reset = 1'b1;
    @(negedge clk) reset = 1'b0;
    csr_write(12'h3B0, 32'h2000_0100 >> 2);                 // entry 0 TOR: [0, 0x2000_0100)
    csr_write(12'h3B1, 32'h2000_0200 >> 2);                 // entry 1 TOR: [0x2000_0100, 0x2000_0200)
    csr_write(12'h3B2, 32'h2000_0300 >> 2);                 // entry 2 NA4 at 0x2000_0300
    csr_write(12'h3B3, (32'h2000_0200 >> 2) | 32'h3F);      // entry 3 NAPOT 512 B at 0x2000_0200
    // entry 0: L|TOR|X   entry 1: L|TOR|R   entry 2: L|NA4|W|R   entry 3: L|NAPOT (none)
    csr_write(12'h3A0, 32'h9893_898C);
    expect_at(32'h0000_0000, 3'b011, "TOR entry 0 from 0 (X only)");
    expect_at(32'h2000_00FC, 3'b011, "TOR entry 0 last word");
    expect_at(32'h2000_0100, 3'b101, "TOR entry 1 lower bound included (R only)");
    expect_at(32'h2000_01FC, 3'b101, "TOR entry 1 last word");
    expect_at(32'h2000_0200, 3'b111, "TOR upper bound excluded -> entry 3");
    expect_at(32'h2000_0300, 3'b100, "NA4 entry 2 wins over entry 3 (RW)");
    expect_at(32'h2000_0304, 3'b111, "word after NA4 -> entry 3");
    expect_at(32'h2000_0400, 3'b000, "outside all entries");

    // ---------------- lock rules ----------------
    tb_test("Lock rules",
            "write 0xFFFFFFFF to locked pmpaddr0 and 0 to the locked pmpcfg0",
            "locked registers keep their values");
    csr_read(12'h3B0, v);
    csr_write(12'h3B0, 32'hFFFF_FFFF);
    csr_read(12'h3B0, pa);
    tb_check_eq("locked pmpaddr0 unchanged", pa, v);
    csr_write(12'h3A0, 32'h0);
    csr_read(12'h3A0, pa);
    tb_check_eq("locked pmpcfg0 unchanged", pa, 32'h9893_898C);

    // lower bound of a locked TOR entry is frozen even if its own entry is unlocked
    tb_test("Lower bound of a locked TOR entry",
            "entry 2 = locked TOR, entry 1 unlocked/OFF; write pmpaddr1 and the entry-1 byte of pmpcfg0",
            "pmpaddr1 (the TOR lower bound) frozen at 0x100; the unlocked entry-1 cfg byte still writable");
    reset = 1'b1;
    @(negedge clk) reset = 1'b0;
    csr_write(12'h3B1, 32'h100);
    csr_write(12'h3B2, 32'h200);
    csr_write(12'h3A0, 32'h0088_0000);                      // entry 2: L | TOR, entry 1 unlocked OFF
    csr_write(12'h3B1, 32'h555);
    csr_read(12'h3B1, pa);
    tb_check_eq("TOR lower bound (pmpaddr1) frozen", pa, 32'h100);
    csr_write(12'h3A0, 32'h0088_0300);                      // entry 1 byte still writable (R W -> 0x03)
    csr_read(12'h3A0, pa);
    tb_check_eq("unlocked entry-1 cfg byte written", pa, 32'h0088_0300);

    // WARL
    tb_test("WARL fields of pmpcfg0",
            "write 0x02627F02 (reserved bits, W without R, ...)",
            "pmpcfg0 reads 0x00001F00");
    reset = 1'b1;
    @(negedge clk) reset = 1'b0;
    csr_write(12'h3A0, 32'h0262_7F02);
    csr_read(12'h3A0, pa);
    tb_check_eq("WARL pmpcfg0", pa, 32'h0000_1F00);

    tb_finish;
end

endmodule
