`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// UNIT TEST: spi_apb
//
// The testbench contains an independent SPI SLAVE model that
// follows the SPI mode rules (CPOL/CPHA) on its own:
//   - captures MOSI on its sampling edges  -> slave_rx
//   - drives MISO from slave_tx            -> master's RX_DATA
// It also counts SCLK edges and checks the SCLK idle level.
//
// All 4 modes x 2 clock dividers x 4 random bytes are checked in
// both directions (full duplex), plus busy, done/irq, PSLVERR,
// manual chip select and SCLK frequency.
//
// Console: one summary line per byte transferred (both directions,
// SCLK edges), chip-select / irq events; the STATUS polling loop
// is not logged transfer by transfer (it would flood the log).
// ============================================================

module spi_apb_tb;

localparam CLK_NS = 10;

reg         PCLK = 0;
reg         PRESETn;
reg         PSEL, PENABLE, PWRITE;
reg  [11:0] PADDR;
reg  [31:0] PWDATA;
wire [31:0] PRDATA;
wire        PREADY, PSLVERR;

wire spi_sclk, spi_mosi, spi_cs_n, irq;
reg  spi_miso;

spi_apb dut (
    .PCLK(PCLK), .PRESETn(PRESETn), .PSEL(PSEL), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR), .PWDATA(PWDATA), .PRDATA(PRDATA), .PREADY(PREADY), .PSLVERR(PSLVERR),
    .spi_sclk(spi_sclk), .spi_mosi(spi_mosi), .spi_miso(spi_miso), .spi_cs_n(spi_cs_n),
    .irq(irq)
);

always #(CLK_NS/2) PCLK = ~PCLK;

function [8*8-1:0] reg_name;
    input [11:0] a;
    case (a)
        `SPI_TX_DATA: reg_name = "TX_DATA ";
        `SPI_RX_DATA: reg_name = "RX_DATA ";
        `SPI_CTRL:    reg_name = "CTRL    ";
        `SPI_STATUS:  reg_name = "STATUS  ";
        default:      reg_name = "(other) ";
    endcase
endfunction

`include "apb_master_bfm.vh"

// ============================================================
// SPI SLAVE MODEL
// ============================================================

reg        m_cpol, m_cpha;            // mode the slave expects
reg  [7:0] slave_tx;                  // byte the slave will send
reg  [7:0] slave_rx;                  // byte the slave received
integer    s_bit;
integer    sclk_edges;

always @(negedge spi_cs_n) begin
    s_bit      = 7;
    sclk_edges = 0;
    slave_rx   = 8'h00;
    if (!m_cpha) spi_miso = slave_tx[7];        // CPHA 0: first bit before 1st edge
end

always @(spi_sclk) begin
    if (!spi_cs_n && PRESETn) begin
        sclk_edges = sclk_edges + 1;
        if (spi_sclk != m_cpol) begin            // LEADING edge
            if (!m_cpha) slave_rx[s_bit] = spi_mosi;              // sample
            else         spi_miso = slave_tx[s_bit];              // shift out
        end
        else begin                               // TRAILING edge
            if (!m_cpha) begin
                s_bit = s_bit - 1;
                if (s_bit >= 0) spi_miso = slave_tx[s_bit];      // shift out
            end
            else begin
                slave_rx[s_bit] = spi_mosi;                      // sample
                s_bit = s_bit - 1;
            end
        end
    end
end

// ---- console monitors ----
reg pin_log = 1'b1;
always @(PRESETn) tb_event("RESET", !PRESETn ? "PRESETn = 0" : "PRESETn = 1 (reset released)");
always @(spi_cs_n) if (pin_log && PRESETn)
    $fdisplay(tb_out, "  [%t] pins  : CS_N = %b (%0s)", $time, spi_cs_n, spi_cs_n ? "slave deselected" : "slave selected");
always @(irq) if (PRESETn) $fdisplay(tb_out, "  [%t] >> IRQ : irq = %b", $time, irq);

// ============================================================
// Helpers
// ============================================================

integer polls;
task wait_not_busy;
    reg [31:0] s;
    reg        v;
    begin
        s = 1;
        v = apb_verbose;
        apb_verbose = 1'b0;                     // polling loop is not logged
        polls = 0;
        while (s[`SPI_ST_BUSY]) begin apb_read(`SPI_STATUS, s); polls = polls + 1; end
        apb_verbose = v;
        if (v) $fdisplay(tb_out, "  [%t] STATUS polled %0d times until busy = 0", $time, polls);
    end
endtask

task transfer_check;
    input [7:0] master_byte;
    input [7:0] slave_byte;
    reg   [31:0] r;
    begin
        slave_tx = slave_byte;
        apb_write(`SPI_TX_DATA, master_byte);
        wait_not_busy;
        apb_read(`SPI_RX_DATA, r);
        $fdisplay(tb_out, "  [%t] byte: master sent 0x%02h -> slave got 0x%02h | slave sent 0x%02h -> master got 0x%02h | %0d SCLK edges, SCLK idle %b",
                  $time, master_byte, slave_rx, slave_byte, r[7:0], sclk_edges, spi_sclk);
        check(r, slave_byte,  "master received (MISO)");
        check(slave_rx, master_byte, "slave received  (MOSI)");
        check(sclk_edges, 16, "SCLK edges per byte");
        check(spi_sclk, m_cpol, "SCLK idle level = CPOL");
    end
endtask

reg [31:0] r;
integer    mode, div, n;
reg [7:0]  mb, sb;
time       t0, t1;
reg [8*100-1:0] title;

initial begin
    tb_begin("spi_apb_tb", "spi_apb (SPI master on APB)",
             "SPI master against an independent slave model: all 4 modes (CPOL/CPHA) x CLK_DIV 2 and 5 with random bytes in both directions, SCLK half period = CLK_DIV clocks, busy flag, PSLVERR on a write while busy, done W1C, irq, manual chip select");
    tb_watchdog(2000000);
    apb_idle;
    spi_miso = 1'b0; m_cpol = 0; m_cpha = 0; slave_tx = 0;
    PRESETn = 0; #45 PRESETn = 1;

    // --------------------------------------------------------
    tb_test("Reset state",
            "read CTRL and STATUS",
            "CTRL = 0x0410 (CLK_DIV 4, mode 0, CS level 1), STATUS idle, CS_N high, SCLK low");
    apb_read(`SPI_CTRL, r);   check(r, 32'h0410, "CTRL (div 4, mode 0)");
    apb_read(`SPI_STATUS, r); check(r, 32'h0, "STATUS idle");
    check(spi_cs_n, 1, "CS_N idle high");
    check(spi_sclk, 0, "SCLK idle low");

    // --------------------------------------------------------
    for (mode = 0; mode < 4; mode = mode + 1)
        for (div = 2; div <= 5; div = div + 3) begin
            m_cpol = mode[1]; m_cpha = mode[0];
            $sformat(title, "Mode %0d (CPOL=%0d CPHA=%0d), CLK_DIV=%0d, 4 random bytes", mode, m_cpol, m_cpha, div);
            tb_test(title, "4 random bytes from the master and 4 random bytes from the slave model, full duplex",
                    "both bytes arrive unchanged, 16 SCLK edges per byte, SCLK idles at CPOL");
            apb_write(`SPI_CTRL, (div << 8) | (mode[0] << `SPI_CTRL_CPHA) | (mode[1] << `SPI_CTRL_CPOL));
            #(4 * CLK_NS);
            apb_verbose = 0; pin_log = 0;
            for (n = 0; n < 4; n = n + 1) begin
                mb = $random; sb = $random;
                transfer_check(mb, sb);
            end
            apb_verbose = 1; pin_log = 1;
        end

    // --------------------------------------------------------
    tb_test("SCLK frequency",
            "CTRL = 0x0610 (CLK_DIV 6, mode 0), one byte",
            "SCLK high time = 6 clocks");
    m_cpol = 0; m_cpha = 0;
    apb_write(`SPI_CTRL, 32'h0610);                     // div 6, mode 0
    slave_tx = 8'h00;
    apb_write(`SPI_TX_DATA, 8'hFF);
    @(posedge spi_sclk); t0 = $time;
    @(negedge spi_sclk); t1 = $time;
    $fdisplay(tb_out, "  SCLK rose at %t, fell at %t", t0, t1);
    check((t1 - t0) / CLK_NS, 6, "SCLK high time (clocks)");
    wait_not_busy;

    // --------------------------------------------------------
    tb_test("Busy, PSLVERR, done W1C, irq",
            "IE on; send 0xC5 (slave 0x5C); a second TX write while busy; clear done",
            "busy and CS_N low during the transfer; the write while busy gets PSLVERR and is ignored; done + irq at the end; W1C clears both");
    apb_write(`SPI_CTRL, 32'h0410 | (1 << `SPI_CTRL_IE));
    apb_write(`SPI_STATUS, 32'h2);                      // clear old done
    check(irq, 0, "irq low before transfer");
    slave_tx = 8'h5C;
    apb_write(`SPI_TX_DATA, 8'hC5);
    apb_read(`SPI_STATUS, r);  check(r[`SPI_ST_BUSY], 1, "busy during transfer");
    check(spi_cs_n, 0, "CS_N low during transfer");
    apb_write(`SPI_TX_DATA, 8'h99);                     // must be rejected
    check(last_slverr, 1, "PSLVERR for TX write while busy");
    wait_not_busy;
    apb_read(`SPI_RX_DATA, r); check(r, 8'h5C, "RX not disturbed by rejected write");
    check(slave_rx, 8'hC5, "slave got first byte only");
    check(spi_cs_n, 1, "CS_N high after transfer");
    apb_read(`SPI_STATUS, r);  check(r[`SPI_ST_DONE], 1, "done flag");
    check(irq, 1, "irq on done");
    apb_write(`SPI_STATUS, 32'h2);
    apb_read(`SPI_STATUS, r);  check(r[`SPI_ST_DONE], 0, "done cleared (W1C)");
    check(irq, 0, "irq cleared");
    apb_write(`SPI_TX_DATA, 8'h01);                     // normal write: no error
    check(last_slverr, 0, "no PSLVERR when idle");
    wait_not_busy;

    // --------------------------------------------------------
    tb_test("Manual chip select",
            "CS_MANUAL with level 0, two bytes, then CS level 1",
            "CS_N low before, between and after the two bytes until software releases it");
    apb_write(`SPI_CTRL, 32'h0400 | (1 << `SPI_CTRL_CS_MANUAL));      // CS level 0
    check(spi_cs_n, 0, "CS_N forced low");
    slave_tx = 8'hAB;
    apb_write(`SPI_TX_DATA, 8'h12);
    wait_not_busy;
    check(spi_cs_n, 0, "CS_N still low between bytes");
    apb_write(`SPI_TX_DATA, 8'h34);
    wait_not_busy;
    apb_write(`SPI_CTRL, 32'h0400 | (1 << `SPI_CTRL_CS_MANUAL) | (1 << `SPI_CTRL_CS_LEVEL));
    check(spi_cs_n, 1, "CS_N released by software");

    finish_test;
end

endmodule
