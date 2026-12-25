`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// UNIT TEST: apb_bus (CPU-to-APB bridge + decoder)
//
// 5 test slaves; slave n inserts n wait states (PREADY low),
// slave 4 answers PSLVERR at offset 0xFFC.
//
// A protocol checker watches every clock edge for APB rule
// violations:
//   * PENABLE only together with a PSEL
//   * at most one PSEL active
//   * SETUP is always followed by ACCESS with the same
//     PSEL / PADDR / PWRITE / PWDATA
//   * signals stay stable while the slave inserts wait states
// ============================================================

module apb_bus_tb;

localparam CLK_NS = 10;
localparam N      = 5;

reg         clk = 0;
reg         rst_n;

reg  [31:0] cpu_addr, cpu_wdata;
reg  [3:0]  cpu_wstrb;
reg         cpu_we, cpu_re;
wire [31:0] cpu_rdata;
wire        cpu_ready, cpu_error;

wire [31:0]   PADDR, PWDATA;
wire [3:0]    PSTRB;
wire          PWRITE, PENABLE;
wire [N-1:0]  PSEL, PREADY, PSLVERR;
wire [32*N-1:0] PRDATA;

apb_bus #(.NUM_SLAVES(N)) dut (
    .PCLK(clk), .PRESETn(rst_n),
    .cpu_addr(cpu_addr), .cpu_wdata(cpu_wdata), .cpu_wstrb(cpu_wstrb),
    .cpu_we(cpu_we), .cpu_re(cpu_re),
    .cpu_rdata(cpu_rdata), .cpu_ready(cpu_ready), .cpu_error(cpu_error),
    .PADDR(PADDR), .PWDATA(PWDATA), .PSTRB(PSTRB), .PWRITE(PWRITE), .PENABLE(PENABLE),
    .PSEL(PSEL), .PRDATA(PRDATA), .PREADY(PREADY), .PSLVERR(PSLVERR)
);

genvar g;
generate
    for (g = 0; g < N; g = g + 1) begin : slaves
        apb_test_slave #(.ID(g), .WAIT(g)) s (
            .PCLK(clk), .PRESETn(rst_n), .PSEL(PSEL[g]), .PENABLE(PENABLE),
            .PWRITE(PWRITE), .PADDR(PADDR[11:0]), .PWDATA(PWDATA),
            .PRDATA(PRDATA[32*g +: 32]), .PREADY(PREADY[g]), .PSLVERR(PSLVERR[g])
        );
    end
endgenerate

always #(CLK_NS/2) clk = ~clk;

function [8*12-1:0] addr_name;
    input [31:0] a;
    begin
        if (a[31:16] == 16'h4000 && a[15:12] < N)
            case (a[15:12])
                4'd0: addr_name = "(slave 0)   ";
                4'd1: addr_name = "(slave 1)   ";
                4'd2: addr_name = "(slave 2)   ";
                4'd3: addr_name = "(slave 3)   ";
                default: addr_name = "(slave 4)   ";
            endcase
        else
            addr_name = "(UNMAPPED)  ";
    end
endfunction

`include "cpu_bus_bfm.vh"

// ============================================================
// APB PROTOCOL CHECKER
// ============================================================

integer    violations = 0;
reg        prev_setup, prev_wait;
reg [N-1:0]  prev_psel;
reg [31:0] prev_addr, prev_wdata;
reg        prev_write;
integer    psel_cycles = 0;

always @(posedge clk) begin
    if (rst_n) begin
        if (PSEL != 0) psel_cycles = psel_cycles + 1;
        if (PENABLE && PSEL == 0) begin
            violations = violations + 1; $fdisplay(tb_out, "  [%t] >> APB VIOLATION: PENABLE without PSEL", $time);
        end
        if ((PSEL & (PSEL - 1)) != 0) begin
            violations = violations + 1; $fdisplay(tb_out, "  [%t] >> APB VIOLATION: two PSELs", $time);
        end
        if (prev_setup && !(PENABLE && PSEL == prev_psel)) begin
            violations = violations + 1; $fdisplay(tb_out, "  [%t] >> APB VIOLATION: SETUP not followed by ACCESS", $time);
        end
        if ((prev_setup || prev_wait) &&
            (PADDR !== prev_addr || PWRITE !== prev_write || (PWRITE && PWDATA !== prev_wdata))) begin
            violations = violations + 1; $fdisplay(tb_out, "  [%t] >> APB VIOLATION: signals changed during transfer", $time);
        end
        prev_setup = (PSEL != 0) && !PENABLE;
        prev_wait  = (PSEL != 0) &&  PENABLE && !(|(PREADY & PSEL));
        prev_psel  = PSEL;
        prev_addr  = PADDR;
        prev_write = PWRITE;
        prev_wdata = PWDATA;
    end
    else begin
        prev_setup = 0; prev_wait = 0;
    end
end

// ---- APB phase trace for the first transfers (shows SETUP / ACCESS / wait states) ----
integer phase_lines = 0;
always @(posedge clk)
    if (rst_n && PSEL != 0 && phase_lines < 40) begin
        phase_lines = phase_lines + 1;
        $fdisplay(tb_out, "  [%t]   apb phase: PSEL=%b %s PADDR=0x%03h PWRITE=%b PREADY=%b%0s", $time, PSEL,
                  PENABLE ? (|(PREADY & PSEL) ? "ACCESS (completes)" : "ACCESS (wait)     ") : "SETUP             ",
                  PADDR[11:0], PWRITE, |(PREADY & PSEL), (phase_lines == 40) ? "  ... (phase trace ends here)" : "");
    end
always @(rst_n) tb_event("RESET", !rst_n ? "rst_n = 0" : "rst_n = 1 (reset released)");

reg [31:0] r;
integer    s, n_bad;
reg [8*60-1:0] msg;

initial begin
    tb_begin("apb_bus_tb", "apb_bus (CPU-side bridge + APB decoder, 5 slaves)",
             "the CPU-to-APB bridge: correct slave selection, access time = 2 + wait states, independent slaves, byte strobes, 1-cycle error for unmapped addresses, PSLVERR forwarded as cpu_error, back-to-back accesses, and an APB protocol checker on every clock edge");
    tb_watchdog(1000000);
    cpu_addr = 0; cpu_wdata = 0; cpu_wstrb = 0; cpu_we = 0; cpu_re = 0;
    rst_n = 0; #45 rst_n = 1;
    @(posedge clk); #1;

    // --------------------------------------------------------
    tb_test("Write and read every slave",
            "write 0xC0DE000s to offset 8 of slave s (s inserts s wait states), read it back",
            "data back from the right slave; every access takes 2 + s cycles, no error");
    for (s = 0; s < N; s = s + 1) begin
        cpu_write(32'h4000_0000 + (s << 12) + 8, 32'hC0DE_0000 + s);
        $sformat(msg, "slave %0d write cycles", s);
        check(last_cycles, 2 + s, msg);
        check(last_error, 0, "no error");
        cpu_read(32'h4000_0000 + (s << 12) + 8, r);
        check(r, 32'hC0DE_0000 + s, "read back from the right slave");
        $sformat(msg, "slave %0d read cycles", s);
        check(last_cycles, 2 + s, msg);
    end

    // --------------------------------------------------------
    tb_test("Slaves are independent",
            "read offset 4 of every slave",
            "each slave returns its own reset pattern 0x5A00_0s01");
    for (s = 0; s < N; s = s + 1) begin
        cpu_read(32'h4000_0000 + (s << 12) + 4, r);
        $sformat(msg, "reset pattern of slave %0d (offset 4)", s);
        check(r, 32'h5A00_0001 | (s << 8), msg);
    end

    // --------------------------------------------------------
    tb_test("Byte strobes on PSTRB",
            "byte write (wstrb = 0001) to slave 0, then a read",
            "PSTRB = 0001 during the write, 0000 on reads");
    cpu_addr = 32'h4000_000C; cpu_wdata = 32'h0000_00AB; cpu_wstrb = 4'b0001;
    cpu_we = 1; cpu_re = 0;
    @(posedge clk); check(PSTRB, 4'b0001, "PSTRB during write");
    while (!cpu_ready) @(posedge clk);
    #1 cpu_we = 0;
    cpu_read(32'h4000_000C, r);
    check(PSTRB, 0, "PSTRB = 0 on reads");

    // --------------------------------------------------------
    tb_test("Unmapped addresses",
            "read 0x40005000 and write 0x50000000",
            "cpu_error in 1 cycle, read data 0, no PSEL ever asserted");
    psel_cycles = 0;
    cpu_read(32'h4000_5000, r);
    check(last_error, 1, "error for 0x4000_5000");
    check(last_cycles, 1, "completes immediately");
    check(r, 0, "read data 0");
    cpu_write(32'h5000_0000, 32'h1);
    check(last_error, 1, "error for 0x5000_0000");
    check(psel_cycles, 0, "no slave was selected");

    // --------------------------------------------------------
    tb_test("PSLVERR reaches the CPU",
            "read slave 4 at offset 0xFFC (error) and at offset 0",
            "cpu_error = 1 only for the erroring transfer");
    cpu_read(32'h4000_4FFC, r);
    check(last_error, 1, "cpu_error from PSLVERR");
    cpu_read(32'h4000_4000, r);
    check(last_error, 0, "no error at other offsets");

    // --------------------------------------------------------
    tb_test("20 back-to-back accesses",
            "write then read offset 0x10 of slave (s mod 5), 20 times without idle cycles",
            "every read returns the value just written");
    bus_verbose = 0;
    n_bad = 0;
    for (s = 0; s < 20; s = s + 1) begin
        cpu_write(32'h4000_0000 + ((s % N) << 12) + 32'h10, s * 32'h01010101);
        cpu_read (32'h4000_0000 + ((s % N) << 12) + 32'h10, r);
        tb_count(r === s * 32'h01010101);
        if (r !== s * 32'h01010101) begin
            n_bad = n_bad + 1;
            $fdisplay(tb_out, "  [FAIL] back-to-back data %0d: read 0x%08h, expected 0x%08h", s, r, s * 32'h01010101);
        end
    end
    bus_verbose = 1;
    $fdisplay(tb_out, "  20 write/read pairs done (access log suppressed) -> %0d wrong", n_bad);

    // --------------------------------------------------------
    tb_test("APB protocol checker",
            "all transfers of this test, watched on every clock edge",
            "no protocol violation");
    check(violations, 0, "protocol violations");

    finish_test;
end

endmodule


// ============================================================
// Test slave: 16 registers, WAIT wait states, PSLVERR at 0xFFC
// ============================================================

module apb_test_slave #(

    parameter ID   = 0,
    parameter WAIT = 0

) (

    input  wire        PCLK,
    input  wire        PRESETn,
    input  wire        PSEL,
    input  wire        PENABLE,
    input  wire        PWRITE,
    input  wire [11:0] PADDR,
    input  wire [31:0] PWDATA,
    output wire [31:0] PRDATA,
    output wire        PREADY,
    output wire        PSLVERR

);

reg [31:0] regs [0:15];
reg [3:0]  cnt;
integer    i;

assign PREADY  = (cnt == WAIT);
assign PSLVERR = PSEL && PENABLE && PREADY && (PADDR == 12'hFFC);
assign PRDATA  = regs[PADDR[5:2]];

always @(posedge PCLK or negedge PRESETn) begin
    if (!PRESETn) begin
        cnt <= 0;
        for (i = 0; i < 16; i = i + 1)
            regs[i] <= 32'h5A00_0000 | (ID << 8) | i;
    end
    else begin
        if (PSEL && PENABLE && !PREADY) cnt <= cnt + 1'b1;
        else                            cnt <= 0;
        if (PSEL && PENABLE && PREADY && PWRITE)
            regs[PADDR[5:2]] <= PWDATA;
    end
end

endmodule
