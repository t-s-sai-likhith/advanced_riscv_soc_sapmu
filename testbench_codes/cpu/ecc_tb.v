`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: SEC-DED ECC of reg_file and data_mem  (ECC = 1)
//
// Register file
//   * every one of the 39 bit positions (32 data + 7 check bits) of a
//     register flipped in turn: read data corrected, no 'unc'
//   * the error is scrubbed (written back corrected) when the write
//     port is free, and NOT while a normal write uses the port
//   * 300 random double-bit errors: 'unc' raised on that port
// Data memory
//   * every one of the 39 bit positions flipped: load data corrected,
//     'corrected' pulse, word scrubbed after the load
//   * byte store into a word with a single-bit error: old bytes
//     corrected, new byte merged, valid check bits
//   * random double-bit errors: chk_unc raised
//   * error injection (inject = 01 / 10) creates a correctable /
//     uncorrectable word
// ============================================================

module ecc_tb;

`include "tb_report.vh"

reg clk = 1'b0;
always #5 clk = ~clk;

integer grp_fail;

// counted check; printed on failure only (loops would flood the log)
task expect;
    input cond;
    input [8*48-1:0] what;
    begin
        tb_count(cond);
        if (!cond) begin
            grp_fail = grp_fail + 1;
            $fdisplay(tb_out, "  [FAIL] %0s   <-- at %t", what, $time);
        end
    end
endtask

// ------------------------------------------------------------
// Register file
// ------------------------------------------------------------
reg         rf_reset;
reg  [4:0]  rs1, rs2, rd;
reg  [31:0] wdata;
reg         regwrite;
wire [31:0] rd1, rd2, rd3;
wire        unc1, unc2, unc3, scrub;

reg_file #(.LOW_POWER(1), .ECC(1)) rf (
    .clk(clk), .reset(rf_reset), .cg_en(1'b1),
    .rs1(rs1), .rs2(rs2), .rd(rd), .write_data(wdata), .RegWrite(regwrite),
    .read_data1(rd1), .read_data2(rd2), .rs3(5'd0), .read_data3(rd3),
    .unc1(unc1), .unc2(unc2), .unc3(unc3), .scrub(scrub)
);

// flip one stored bit: 0..31 data, 32..38 check bits
task rf_flip;
    input [4:0] r;
    input integer b;
    begin
        if (b < 32) rf.registers[r][b]  = ~rf.registers[r][b];
        else        rf.checks[r][b-32]  = ~rf.checks[r][b-32];
    end
endtask

// ------------------------------------------------------------
// Data memory
// ------------------------------------------------------------
reg         dm_we, dm_load;
reg  [3:0]  dm_wstrb;
reg  [31:0] dm_addr, dm_wdata;
reg  [1:0]  dm_inject;
wire [31:0] dm_rdata;
wire        dm_unc, dm_corr;

data_mem #(.DEPTH(64), .GATE_READ(0), .ECC(1)) dm (
    .clk(clk), .we(dm_we), .re(1'b1), .load(dm_load), .wstrb(dm_wstrb),
    .addr(dm_addr), .write_data(dm_wdata), .read_data(dm_rdata),
    .chk_addr(dm_addr), .chk_unc(dm_unc), .inject(dm_inject), .corrected(dm_corr)
);

task dm_flip;
    input integer w;
    input integer b;
    begin
        if (b < 32) dm.memory[w][b]   = ~dm.memory[w][b];
        else        dm.checks[w][b-32] = ~dm.checks[w][b-32];
    end
endtask

task dm_store;
    input [31:0] a, d;
    input [3:0]  s;
    input [1:0]  inj;
    begin
        @(negedge clk);
        dm_addr = a; dm_wdata = d; dm_wstrb = s; dm_inject = inj; dm_we = 1'b1;
        @(negedge clk);
        dm_we = 1'b0; dm_inject = 2'b00;
    end
endtask

integer b, b2, n, f0;
reg [31:0] val;
reg [31:0] seen;

always @(rf_reset)
    tb_event("RESET", rf_reset ? "register file reset asserted" : "register file reset released");

initial begin
    tb_begin("ecc_tb", "reg_file + data_mem with SEC-DED ECC (Hsiao 39,32)",
             "single-bit errors in every one of the 39 stored bits are corrected and scrubbed (register file and data memory), scrub waits for a free write port, double-bit errors are detected, byte stores merge into a corrected word, error injection creates 1- and 2-bit errors");
    tb_watchdog(2000000);

    // ---------------- register file ----------------
    rf_reset = 1; regwrite = 0; rs1 = 0; rs2 = 0; rd = 0; wdata = 0;
    dm_we = 0; dm_load = 0; dm_wstrb = 0; dm_addr = 0; dm_wdata = 0; dm_inject = 0;
    repeat (2) @(posedge clk);
    @(negedge clk) rf_reset = 0;

    tb_test("Register file: single-bit error in each of the 39 stored bits",
            "write x5, flip stored bit b (0..31 data, 32..38 check), read x5 on port 1, then on port 2 after one clock",
            "read data corrected, unc1 = 0, scrub = 1 (port free), x5 rewritten with correct data and check bits");
    grp_fail = 0;
    $fdisplay(tb_out, "   bit | kind  | written    | read (corr.) | unc | scrub | after scrub");
    for (b = 0; b < 39; b = b + 1) begin
        val = 32'hA5C3_0F96 ^ (b * 32'h0101_0101);
        @(negedge clk) begin rd = 5; wdata = val; regwrite = 1; end      // write x5
        @(negedge clk) regwrite = 0;
        rf_flip(5, b);
        rs1 = 5; rs2 = 0;
        #1;
        f0 = grp_fail;
        seen = rd1;
        expect(rd1 === val, "register: single-bit error not corrected");
        expect(!unc1,       "register: single-bit error reported as unc");
        expect(scrub,       "register: no scrub with a free write port");
        $fdisplay(tb_out, "   %3d | %s | 0x%08h | 0x%08h   |  %b  |   %b   | (next line)", b,
                  (b < 32) ? "data " : "check", val, seen, unc1, scrub);
        @(negedge clk);                                                  // scrub edge
        rs1 = 0; rs2 = 5;
        #1;
        expect(rd2 === val && rf.checks[5] === rf.ecc_check(val) && rf.registers[5] === val,
               "register: not scrubbed");
        $fdisplay(tb_out, "         stored word after the scrub edge = 0x%08h, check bits %s -> %s",
                  rf.registers[5], (rf.checks[5] === rf.ecc_check(val)) ? "valid" : "WRONG",
                  (grp_fail == f0) ? "PASS" : "FAIL");
    end
    $fdisplay(tb_out, "  register file: 39 single-bit positions -> %0d failed checks", grp_fail);

    // scrub must wait while the write port is busy
    tb_test("Register file: scrub waits while the write port is busy",
            "x7 = 0x12345678 with bit 3 flipped; read x7 while x9 is being written",
            "corrected data on the read port, no scrub that cycle; x9 written; x7 scrubbed one cycle later");
    grp_fail = 0;
    @(negedge clk) begin rd = 7; wdata = 32'h1234_5678; regwrite = 1; end
    @(negedge clk) regwrite = 0;
    rf_flip(7, 3);
    rs1 = 7; rd = 9; wdata = 32'h0000_0009; regwrite = 1;              // write x9 meanwhile
    #1 expect(!scrub && rd1 === 32'h1234_5678, "register: scrub while the port is busy");
    $fdisplay(tb_out, "  [%t] port busy: scrub=%b (expected 0), read x7 = 0x%08h", $time, scrub, rd1);
    @(negedge clk) regwrite = 0;
    #1 expect(rf.registers[9] === 32'h9 && scrub, "register: write lost / scrub not retried");
    $fdisplay(tb_out, "  [%t] port free: x9 = 0x%08h, scrub=%b (expected 1)", $time, rf.registers[9], scrub);
    @(negedge clk);
    #1 expect(rf.registers[7] === 32'h1234_5678, "register: delayed scrub failed");
    $fdisplay(tb_out, "  [%t] x7 stored word = 0x%08h (expected 0x12345678)", $time, rf.registers[7]);
    tb_check(grp_fail == 0, "delayed scrub sequence");

    // double-bit errors
    tb_test("Register file: 300 random double-bit errors",
            "x12 written with a random value, two different stored bits flipped, read on port 2",
            "unc2 = 1 (detected, not correctable) and no scrub of a word that cannot be corrected");
    grp_fail = 0;
    for (n = 0; n < 300; n = n + 1) begin
        val = $random;
        @(negedge clk) begin rd = 12; wdata = val; regwrite = 1; end
        @(negedge clk) regwrite = 0;
        b  = {$random} % 39;
        b2 = (b + 1 + {$random} % 38) % 39;
        rf_flip(12, b);
        rf_flip(12, b2);
        rs1 = 0; rs2 = 12;
        #1 expect(unc2 && !scrub, "register: double-bit error not detected");
        if (n < 3)
            $fdisplay(tb_out, "  sample %0d: value 0x%08h, bits %0d and %0d flipped -> unc2=%b scrub=%b", n, val, b, b2, unc2, scrub);
    end
    rs2 = 0;
    $fdisplay(tb_out, "  register file: 300 double-bit errors -> %0d not detected", grp_fail);

    // ---------------- data memory ----------------
    tb_test("Data memory: single-bit error in each of the 39 stored bits",
            "store a word at 0x20000010, flip stored bit b, load it",
            "load data corrected, 'corrected' pulse, no chk_unc, word scrubbed after the load");
    grp_fail = 0;
    for (b = 0; b < 39; b = b + 1) begin
        val = 32'h5A3C_F00F ^ (b * 32'h1111_1111);
        dm_store(32'h2000_0010, val, 4'b1111, 2'b00);
        dm_flip(4, b);
        dm_addr = 32'h2000_0010; dm_load = 1;
        f0 = grp_fail;
        #1 expect(dm_rdata === val && dm_corr && !dm_unc, "dmem: single-bit error not corrected");
        seen = dm_rdata;
        @(negedge clk) dm_load = 0;
        #1 expect(dm.memory[4] === val && dm.checks[4] === dm.ecc_check(val), "dmem: not scrubbed");
        $fdisplay(tb_out, "   bit %2d (%s): written 0x%08h, loaded 0x%08h, scrubbed word 0x%08h -> %s",
                  b, (b < 32) ? "data " : "check", val, seen, dm.memory[4], (grp_fail == f0) ? "PASS" : "FAIL");
    end
    $fdisplay(tb_out, "  data memory: 39 single-bit positions -> %0d failed checks", grp_fail);

    // byte store into a word with a single-bit error (read-modify-write)
    tb_test("Data memory: byte store into a word with a single-bit error",
            "word 0x11223344 with bit 30 flipped; SB 0xAB to byte 1",
            "no 'corrected' pulse without an access; stored word 0x1122AB44 with valid check bits");
    grp_fail = 0;
    dm_store(32'h2000_0020, 32'h1122_3344, 4'b1111, 2'b00);
    dm_flip(8, 30);
    dm_addr = 32'h2000_0020;
    #1 expect(dm_corr == 1'b0, "dmem: corrected pulse without access");
    dm_store(32'h2000_0021, 32'h0000_AB00, 4'b0010, 2'b00);           // SB to byte 1
    #1 expect(dm.memory[8] === 32'h1122_AB44 && dm.checks[8] === dm.ecc_check(32'h1122_AB44),
              "dmem: read-modify-write merge");
    $fdisplay(tb_out, "  stored word after SB = 0x%08h (expected 0x1122AB44), check bits %s",
              dm.memory[8], (dm.checks[8] === dm.ecc_check(32'h1122_AB44)) ? "valid" : "WRONG");
    tb_check(grp_fail == 0, "read-modify-write corrects the old bytes and merges the new byte");

    // double-bit errors
    tb_test("Data memory: 200 random double-bit errors",
            "random word at 0x20000030, two different stored bits flipped",
            "chk_unc = 1 for every case");
    grp_fail = 0;
    for (n = 0; n < 200; n = n + 1) begin
        dm_store(32'h2000_0030, $random, 4'b1111, 2'b00);
        b  = {$random} % 39;
        b2 = (b + 1 + {$random} % 38) % 39;
        dm_flip(12, b);
        dm_flip(12, b2);
        dm_addr = 32'h2000_0030;
        #1 expect(dm_unc, "dmem: double-bit error not detected");
    end
    $fdisplay(tb_out, "  data memory: 200 double-bit errors -> %0d not detected", grp_fail);

    // error injection
    tb_test("Data memory: error injection",
            "store 0xCAFEF00D with inject = 01 (1 bit) and inject = 10 (2 bits); then a full store over the bad word",
            "1-bit: corrected on load; 2-bit: chk_unc; a full-word store repairs the word");
    grp_fail = 0;
    dm_store(32'h2000_0040, 32'hCAFE_F00D, 4'b1111, 2'b01);
    dm_addr = 32'h2000_0040; dm_load = 1;
    #1 expect(dm_corr && !dm_unc && dm_rdata === 32'hCAFE_F00D, "dmem: inject 1 bit");
    $fdisplay(tb_out, "  inject 01: load data 0x%08h, corrected=%b, unc=%b", dm_rdata, dm_corr, dm_unc);
    @(negedge clk) dm_load = 0;
    dm_store(32'h2000_0044, 32'hCAFE_F00D, 4'b1111, 2'b10);
    dm_addr = 32'h2000_0044;
    #1 expect(dm_unc, "dmem: inject 2 bits");
    $fdisplay(tb_out, "  inject 10: chk_unc=%b (expected 1)", dm_unc);
    dm_store(32'h2000_0044, 32'h0000_0001, 4'b1111, 2'b00);            // full store repairs
    #1 expect(!dm_unc && dm_rdata === 32'h1, "dmem: full store over a bad word");
    $fdisplay(tb_out, "  full store over the bad word: data 0x%08h, chk_unc=%b", dm_rdata, dm_unc);
    tb_check(grp_fail == 0, "error injection 1-bit / 2-bit and repair");

    tb_finish;
end

endmodule
