`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// UNIT TEST: uart_apb  (driven through real APB transfers)
//
// The testbench has its own serial-line models:
//   * a TX MONITOR that decodes every frame on uart_tx
//   * an RX DRIVER that sends frames into uart_rx with any
//     bit time (to test baud tolerance) and any stop bit
//
// BAUD_DIV = 16 clocks per bit to keep the simulation short.
//
// Console: every frame seen on the TX line (decoded, with start /
// stop bit status), every frame the RX driver sends, irq changes,
// APB transfers (the STATUS polling loop is summarised).
// ============================================================

module uart_apb_tb;

localparam BAUD = 16;
localparam CLK_NS = 10;

reg         PCLK = 0;
reg         PRESETn;
reg         PSEL, PENABLE, PWRITE;
reg  [11:0] PADDR;
reg  [31:0] PWDATA;
wire [31:0] PRDATA;
wire        PREADY, PSLVERR;

wire        uart_tx;
reg         rx_drive;
reg         loopback;
wire        uart_rx = loopback ? uart_tx : rx_drive;
wire        irq;

uart_apb #(.FIFO_DEPTH(8), .DEFAULT_BAUD_DIV(BAUD)) dut (
    .PCLK(PCLK), .PRESETn(PRESETn), .PSEL(PSEL), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR), .PWDATA(PWDATA), .PRDATA(PRDATA), .PREADY(PREADY), .PSLVERR(PSLVERR),
    .uart_tx(uart_tx), .uart_rx(uart_rx), .irq(irq)
);

always #(CLK_NS/2) PCLK = ~PCLK;

function [8*8-1:0] reg_name;
    input [11:0] a;
    case (a)
        `UART_TX_DATA:  reg_name = "TX_DATA ";
        `UART_RX_DATA:  reg_name = "RX_DATA ";
        `UART_STATUS:   reg_name = "STATUS  ";
        `UART_CTRL:     reg_name = "CTRL    ";
        `UART_BAUD_DIV: reg_name = "BAUD_DIV";
        default:        reg_name = "(other) ";
    endcase
endfunction

`include "apb_master_bfm.vh"

// printable character for the log
function [7:0] pc;
    input [7:0] c;
    pc = (c >= 8'h20 && c < 8'h7F) ? c : ".";
endfunction

// ============================================================
// TX MONITOR: decodes frames on uart_tx into mon_q[]
// ============================================================

integer    tx_bit_ns = BAUD * CLK_NS;
reg  [7:0] mon_q [0:63];
integer    mon_count = 0;
integer    mon_errors = 0;
reg  [7:0] mon_byte;
integer    b;
reg        mon_start_ok, mon_stop_ok;

always begin
    @(negedge uart_tx);
    #(tx_bit_ns / 2);
    mon_start_ok = (uart_tx === 1'b0);
    if (uart_tx !== 1'b0) mon_errors = mon_errors + 1;        // start bit
    for (b = 0; b < 8; b = b + 1) begin
        #(tx_bit_ns);
        mon_byte[b] = uart_tx;
    end
    #(tx_bit_ns);
    mon_stop_ok = (uart_tx === 1'b1);
    if (uart_tx !== 1'b1) mon_errors = mon_errors + 1;        // stop bit
    mon_q[mon_count] = mon_byte;
    mon_count = mon_count + 1;
    $fdisplay(tb_out, "  [%t] TX LINE : frame #%0d decoded = 0x%02h '%c'  (start bit %0s, stop bit %0s)",
              $time, mon_count, mon_byte, pc(mon_byte), mon_start_ok ? "ok" : "BAD", mon_stop_ok ? "ok" : "BAD");
end

// ============================================================
// RX DRIVER
// ============================================================

task uart_send;
    input [7:0] data;
    input integer bit_ns;
    input stop_bit;
    integer i;
    begin
        $fdisplay(tb_out, "  [%t] RX LINE : testbench sends 0x%02h '%c' (bit time %0d ns = %0d clocks%0s)",
                  $time, data, pc(data), bit_ns, bit_ns / CLK_NS, stop_bit ? "" : ", STOP BIT = 0 (framing error)");
        rx_drive = 1'b0;  #(bit_ns);
        for (i = 0; i < 8; i = i + 1) begin
            rx_drive = data[i]; #(bit_ns);
        end
        rx_drive = stop_bit; #(bit_ns);
        rx_drive = 1'b1;  #(bit_ns);                         // idle gap
    end
endtask

task wait_tx_idle;      // wait until FIFO empty and shifter idle
    reg [31:0] s;
    reg        v;
    integer    n;
    begin
        s = 0;
        v = apb_verbose; apb_verbose = 1'b0; n = 0;
        while (!(s[`UART_ST_TX_EMPTY] && !s[`UART_ST_TX_BUSY])) begin apb_read(`UART_STATUS, s); n = n + 1; end
        apb_verbose = v;
        $fdisplay(tb_out, "  [%t] transmitter idle (STATUS polled %0d times)", $time, n);
        #(2 * tx_bit_ns);
    end
endtask

// ---- console monitors ----
always @(PRESETn) tb_event("RESET", !PRESETn ? "PRESETn = 0" : "PRESETn = 1 (reset released)");
always @(irq) if (PRESETn) $fdisplay(tb_out, "  [%t] >> IRQ : irq = %b", $time, irq);

reg [31:0] r;
integer    i, start_cnt;
time       t0, t1;
reg [8*60-1:0] msg;

initial begin
    tb_begin("uart_apb_tb", "uart_apb (8N1, 8-entry FIFOs, BAUD_DIV = 16)",
             "UART through real APB transfers: transmit decoded by a line monitor, bit time, TX FIFO full, receive, RX FIFO order and overrun, framing error, glitch rejection, +/-3 % baud tolerance, loopback, baud change, RX / TX interrupts");
    tb_watchdog(5000000);
    apb_idle;
    rx_drive = 1'b1; loopback = 1'b0;
    PRESETn = 0; #45 PRESETn = 1;

    // --------------------------------------------------------
    tb_test("Reset values",
            "read STATUS, CTRL, BAUD_DIV",
            "STATUS = 0x02 (TX empty), CTRL = 0x03 (TX + RX enabled), BAUD_DIV = 16, zero-wait APB, TX idles high");
    apb_read(`UART_STATUS, r);   check(r, 32'h02, "STATUS (tx_empty)");
    apb_read(`UART_CTRL, r);     check(r, 32'h03, "CTRL (tx_en|rx_en)");
    apb_read(`UART_BAUD_DIV, r); check(r, BAUD,   "BAUD_DIV");
    check(PREADY, 1, "PREADY (zero wait)");
    check(uart_tx, 1, "tx idles high");

    // --------------------------------------------------------
    tb_test("Transmit three characters",
            "TX_DATA <- 'H', 'i', '!'",
            "the line monitor decodes 'H', 'i', '!' with valid start and stop bits");
    apb_write(`UART_TX_DATA, "H");
    apb_write(`UART_TX_DATA, "i");
    apb_write(`UART_TX_DATA, "!");
    wait_tx_idle;
    check(mon_count, 3, "frames seen on tx");
    check(mon_q[0], "H", "frame 0");
    check(mon_q[1], "i", "frame 1");
    check(mon_q[2], "!", "frame 2");
    check(mon_errors, 0, "start/stop bit errors");

    // --------------------------------------------------------
    tb_test("Bit time = BAUD_DIV clocks",
            "send 0x55 (bits alternate), measure the start bit",
            "start bit lasts 16 clocks");
    apb_write(`UART_TX_DATA, 8'h55);
    @(negedge uart_tx); t0 = $time;          // start bit begins
    @(posedge uart_tx); t1 = $time;          // D0 = 1 begins
    $fdisplay(tb_out, "  start bit from %t to %t", t0, t1);
    check((t1 - t0) / CLK_NS, BAUD, "start bit length (clocks)");
    wait_tx_idle;

    // --------------------------------------------------------
    tb_test("TX FIFO full",
            "TX disabled, 9 writes 0xA0..0xA8, then TX enabled",
            "tx_full after 8 writes, the 9th is dropped; 8 bytes 0xA0..0xA7 are sent in order");
    apb_write(`UART_CTRL, 32'h2);                        // rx only
    for (i = 0; i < 9; i = i + 1) apb_write(`UART_TX_DATA, 8'hA0 + i);
    apb_read(`UART_STATUS, r);
    check(r[`UART_ST_TX_FULL], 1, "tx_full");
    start_cnt = mon_count;
    apb_write(`UART_CTRL, 32'h3);                        // enable TX
    wait_tx_idle;
    check(mon_count - start_cnt, 8, "bytes sent (9th dropped)");
    check(mon_q[start_cnt],     8'hA0, "first queued byte");
    check(mon_q[start_cnt + 7], 8'hA7, "last queued byte");

    // --------------------------------------------------------
    tb_test("Receive one byte",
            "the RX driver sends 0x5A",
            "rx_valid set, RX_DATA = 0x5A, rx_valid cleared by the read");
    uart_send(8'h5A, BAUD * CLK_NS, 1'b1);
    apb_read(`UART_STATUS, r);  check(r[`UART_ST_RX_VALID], 1, "rx_valid");
    apb_read(`UART_RX_DATA, r); check(r, 8'h5A, "RX_DATA");
    apb_read(`UART_STATUS, r);  check(r[`UART_ST_RX_VALID], 0, "rx_valid cleared by read");

    // --------------------------------------------------------
    tb_test("RX FIFO order and overrun",
            "9 bytes 0x30..0x38 received without reading",
            "rx_full and rx_overrun; the 8 stored bytes read back in order; overrun cleared by W1C");
    for (i = 0; i < 9; i = i + 1) uart_send(8'h30 + i, BAUD * CLK_NS, 1'b1);
    apb_read(`UART_STATUS, r);
    check(r[`UART_ST_RX_FULL], 1, "rx_full");
    check(r[`UART_ST_RX_OVERRUN], 1, "rx_overrun");
    for (i = 0; i < 8; i = i + 1) begin
        apb_read(`UART_RX_DATA, r);
        $sformat(msg, "RX FIFO data in order (%0d)", i);
        check(r, 8'h30 + i, msg);
    end
    apb_write(`UART_STATUS, 32'h1 << `UART_ST_RX_OVERRUN);   // W1C
    apb_read(`UART_STATUS, r);  check(r[`UART_ST_RX_OVERRUN], 0, "overrun cleared (W1C)");

    // --------------------------------------------------------
    tb_test("Framing error",
            "0xC3 sent with stop bit = 0",
            "frame_error flag, the bad byte is discarded, W1C clears the flag");
    uart_send(8'hC3, BAUD * CLK_NS, 1'b0);
    apb_read(`UART_STATUS, r);
    check(r[`UART_ST_FRAME_ERR], 1, "frame_error flag");
    check(r[`UART_ST_RX_VALID], 0, "bad byte discarded");
    apb_write(`UART_STATUS, 32'h1 << `UART_ST_FRAME_ERR);
    apb_read(`UART_STATUS, r);  check(r[`UART_ST_FRAME_ERR], 0, "frame_error cleared (W1C)");

    // --------------------------------------------------------
    tb_test("Glitch rejection",
            "3-clock low pulse on the RX line",
            "no byte and no framing error");
    tb_event("STIM", "RX line pulled low for 3 clocks (glitch)");
    rx_drive = 0; #(3 * CLK_NS); rx_drive = 1; #(20 * BAUD * CLK_NS);
    apb_read(`UART_STATUS, r);  check(r[`UART_ST_RX_VALID], 0, "no byte from glitch");
    check(r[`UART_ST_FRAME_ERR], 0, "no frame error from glitch");

    // --------------------------------------------------------
    tb_test("Baud tolerance +/- 3 %",
            "0x96 sent 3 % fast, 0x69 sent 3 % slow",
            "both bytes received correctly");
    uart_send(8'h96, BAUD * CLK_NS * 97 / 100, 1'b1);
    apb_read(`UART_RX_DATA, r); check(r, 8'h96, "byte at -3% baud");
    uart_send(8'h69, BAUD * CLK_NS * 103 / 100, 1'b1);
    apb_read(`UART_RX_DATA, r); check(r, 8'h69, "byte at +3% baud");

    // --------------------------------------------------------
    tb_test("Loopback TX -> RX",
            "RX connected to TX, 8 bytes 0xF0 ^ (i x 37)",
            "the 8 bytes are received in order");
    loopback = 1'b1;
    tb_event("STIM", "loopback on (uart_rx = uart_tx)");
    for (i = 0; i < 8; i = i + 1) apb_write(`UART_TX_DATA, 8'hF0 ^ (i * 37));
    wait_tx_idle;
    for (i = 0; i < 8; i = i + 1) begin
        apb_read(`UART_RX_DATA, r);
        $sformat(msg, "loopback byte %0d", i);
        check(r, (8'hF0 ^ (i * 37)) & 8'hFF, msg);
    end
    loopback = 1'b0;

    // --------------------------------------------------------
    tb_test("Baud rate change",
            "BAUD_DIV = 40; transmit 0xB7 and receive 0x4E at the new rate",
            "both directions work at 40 clocks per bit");
    apb_write(`UART_BAUD_DIV, 40);
    tx_bit_ns = 40 * CLK_NS;
    start_cnt = mon_count;
    apb_write(`UART_TX_DATA, 8'hB7);
    wait_tx_idle;
    check(mon_q[start_cnt], 8'hB7, "TX at new baud");
    uart_send(8'h4E, 40 * CLK_NS, 1'b1);
    apb_read(`UART_RX_DATA, r); check(r, 8'h4E, "RX at new baud");
    apb_write(`UART_BAUD_DIV, BAUD);
    tx_bit_ns = BAUD * CLK_NS;

    // --------------------------------------------------------
    tb_test("Interrupts",
            "RX_IE: receive 0x11, read it; TX_IE: transmit 0x22",
            "RX irq while data is waiting; TX irq while the transmitter is empty, low while sending");
    check(irq, 0, "irq low with irq enables off");
    apb_write(`UART_CTRL, 32'h3 | (1 << `UART_CTRL_RX_IE));
    check(irq, 0, "RX irq: no data yet");
    uart_send(8'h11, BAUD * CLK_NS, 1'b1);
    check(irq, 1, "RX irq when data arrives");
    apb_read(`UART_RX_DATA, r);
    #1 check(irq, 0, "RX irq drops after reading");
    apb_write(`UART_CTRL, 32'h3 | (1 << `UART_CTRL_TX_IE));
    #1 check(irq, 1, "TX irq while TX idle/empty");
    apb_write(`UART_TX_DATA, 8'h22);
    #1 check(irq, 0, "TX irq low while sending");
    wait_tx_idle;
    check(irq, 1, "TX irq back after sending");
    apb_write(`UART_CTRL, 32'h3);

    finish_test;
end

endmodule
