`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// UNIT TEST: gpio_apb  (16 pins)
//  direction / output / input, 2-flop synchronizer latency,
//  output read-back, rising and falling edge interrupts,
//  per-pin enable, W1C, edges on output pins ignored.
// Console: every APB transfer (register name, data), every change
// of the pins (input driven by the bench, output / direction from
// the DUT) and of the interrupt line, with time stamps.
// ============================================================

module gpio_apb_tb;

localparam CLK_NS = 10;

reg         PCLK = 0;
reg         PRESETn;
reg         PSEL, PENABLE, PWRITE;
reg  [11:0] PADDR;
reg  [31:0] PWDATA;
wire [31:0] PRDATA;
wire        PREADY, PSLVERR;

wire [15:0] gpio_out, gpio_oe;
reg  [15:0] gpio_in;
wire        irq;

gpio_apb #(.WIDTH(16)) dut (
    .PCLK(PCLK), .PRESETn(PRESETn), .PSEL(PSEL), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR), .PWDATA(PWDATA), .PRDATA(PRDATA), .PREADY(PREADY), .PSLVERR(PSLVERR),
    .gpio_out(gpio_out), .gpio_oe(gpio_oe), .gpio_in(gpio_in), .irq(irq)
);

always #(CLK_NS/2) PCLK = ~PCLK;

function [8*8-1:0] reg_name;
    input [11:0] a;
    case (a)
        `GPIO_DIR:  reg_name = "DIR     ";
        `GPIO_OUT:  reg_name = "OUT     ";
        `GPIO_IN:   reg_name = "IN      ";
        `GPIO_IE:   reg_name = "IE      ";
        `GPIO_IP:   reg_name = "IP      ";
        `GPIO_TRIG: reg_name = "TRIG    ";
        `GPIO_SAFE: reg_name = "SAFE    ";
        default:    reg_name = "(other) ";
    endcase
endfunction

`include "apb_master_bfm.vh"

// ---- pin / interrupt logging ----
always @(PRESETn) tb_event("RESET", !PRESETn ? "PRESETn = 0" : "PRESETn = 1 (reset released)");
always @(gpio_in)  $fdisplay(tb_out, "  [%t] pins  : gpio_in  = %b (driven by the testbench)", $time, gpio_in);
always @(gpio_oe)  $fdisplay(tb_out, "  [%t] pins  : gpio_oe  = %b (1 = output)", $time, gpio_oe);
always @(gpio_out) $fdisplay(tb_out, "  [%t] pins  : gpio_out = %b", $time, gpio_out);
always @(irq)      $fdisplay(tb_out, "  [%t] >> IRQ : irq = %b", $time, irq);

task settle;            // let the synchronizer + edge detector catch up
    begin
        repeat (4) @(posedge PCLK);
        #1;
    end
endtask

reg [31:0] r;

initial begin
    tb_begin("gpio_apb_tb", "gpio_apb (16 pins)",
             "GPIO on APB: direction and output registers, synchronized inputs (2-flop latency), output read-back, rising / falling edge interrupts, per-pin enable, W1C pending bits, no interrupts from output pins");
    tb_watchdog(100000);
    apb_idle;
    gpio_in = 16'h0000;
    PRESETn = 0; #45 PRESETn = 1;

    // --------------------------------------------------------
    tb_test("Reset values",
            "read DIR, OUT, IE after reset",
            "all 0: every pin an input, no interrupt");
    apb_read(`GPIO_DIR, r); check(r, 0, "DIR");
    apb_read(`GPIO_OUT, r); check(r, 0, "OUT");
    apb_read(`GPIO_IE,  r); check(r, 0, "IE");
    check(gpio_oe, 16'h0000, "all pins are inputs");
    check(irq, 0, "irq");

    // --------------------------------------------------------
    tb_test("Outputs",
            "DIR = 0x00FF (pins 0-7 output), OUT = 0xA5A5",
            "gpio_oe = 0x00FF, gpio_out = 0xA5A5, OUT reads back 0xA5A5");
    apb_write(`GPIO_DIR, 32'h00FF);
    apb_write(`GPIO_OUT, 32'hA5A5);
    check(gpio_oe,  16'h00FF, "gpio_oe");
    check(gpio_out, 16'hA5A5, "gpio_out");
    apb_read(`GPIO_OUT, r); check(r, 32'hA5A5, "OUT read back");

    // --------------------------------------------------------
    tb_test("Inputs and read-back of output pins",
            "gpio_in = 0x12FF (low byte ignored: those pins are outputs)",
            "IN = {pins 15-8 = 0x12, OUT[7:0] = 0xA5} = 0x12A5");
    gpio_in = 16'h12FF;               // low byte must be ignored (outputs)
    settle;
    apb_read(`GPIO_IN, r); check(r, 32'h12A5, "IN = {pins 15-8, OUT 7-0}");

    // --------------------------------------------------------
    tb_test("Input synchronizer latency",
            "PADDR = IN, change pins 15-8 from 0x12 to 0x34",
            "PRDATA shows the old value after 1 clock and the new value after 2 clocks");
    PADDR = `GPIO_IN;
    @(posedge PCLK); #1 gpio_in = 16'h3400;
    @(posedge PCLK); #1 check(PRDATA[15:8], 8'h12, "after 1 clock: old value");
    @(posedge PCLK); #1 check(PRDATA[15:8], 8'h34, "after 2 clocks: new value");

    // --------------------------------------------------------
    tb_test("Rising-edge interrupt on pin 8",
            "IE = 0x0100, pin 8 0 -> 1 -> 0, then W1C of IP[8]",
            "IP[8] and irq set by the rising edge only; cleared by writing 1");
    gpio_in = 16'h0000; settle;
    apb_write(`GPIO_IP, 32'hFFFF);                      // clear anything pending
    apb_write(`GPIO_IE, 32'h0100);
    gpio_in[8] = 1'b1; settle;
    apb_read(`GPIO_IP, r); check(r, 32'h0100, "IP[8] set by rising edge");
    check(irq, 1, "irq");
    gpio_in[8] = 1'b0; settle;
    apb_read(`GPIO_IP, r); check(r, 32'h0100, "falling edge does not set again");
    apb_write(`GPIO_IP, 32'h0100);                      // W1C
    apb_read(`GPIO_IP, r); check(r, 0, "IP[8] cleared (W1C)");
    check(irq, 0, "irq cleared");

    // --------------------------------------------------------
    tb_test("Falling-edge interrupt on pin 9",
            "TRIG = 0x0200 (pin 9 falling), IE = 0x0200, pin 9 0 -> 1 -> 0",
            "the rising edge is ignored, the falling edge sets IP[9] and irq");
    apb_write(`GPIO_TRIG, 32'h0200);
    apb_write(`GPIO_IE,   32'h0200);
    gpio_in[9] = 1'b1; settle;
    apb_read(`GPIO_IP, r); check(r, 0, "rising edge ignored (TRIG=falling)");
    gpio_in[9] = 1'b0; settle;
    apb_read(`GPIO_IP, r); check(r, 32'h0200, "IP[9] set by falling edge");
    check(irq, 1, "irq");
    apb_write(`GPIO_IP, 32'h0200);

    // --------------------------------------------------------
    tb_test("Disabled pin: pending without interrupt",
            "IE = 0, rising edge on pin 10, then IE = 0x0400",
            "IP[10] pending but irq = 0 until IE[10] is set");
    apb_write(`GPIO_IE, 32'h0000);
    gpio_in[10] = 1'b1; settle;
    apb_read(`GPIO_IP, r); check(r, 32'h0400, "IP[10] pending");
    check(irq, 0, "irq masked by IE");
    apb_write(`GPIO_IE, 32'h0400);
    check(irq, 1, "irq after enabling IE[10]");
    apb_write(`GPIO_IP, 32'h0400);
    gpio_in[10] = 1'b0; settle;

    // --------------------------------------------------------
    tb_test("Edges on output pins never interrupt",
            "IE = 0xFFFF, pulse on pin 3 (an output)",
            "no pending bit, no irq");
    apb_write(`GPIO_IE, 32'hFFFF);
    gpio_in[3] = 1'b1; settle; gpio_in[3] = 1'b0; settle;
    apb_read(`GPIO_IP, r); check(r, 0, "no IP for output pin");
    check(irq, 0, "irq");

    // --------------------------------------------------------
    tb_test("Toggle all outputs (blink)",
            "DIR = 0xFFFF, OUT = 0x0F0F, then OUT = OUT ^ 0xFFFF (read-modify-write)",
            "gpio_out = 0xF0F0, never PSLVERR");
    apb_write(`GPIO_DIR, 32'hFFFF);
    apb_write(`GPIO_OUT, 32'h0F0F);
    apb_read(`GPIO_OUT, r);
    apb_write(`GPIO_OUT, r ^ 32'hFFFF);
    check(gpio_out, 16'hF0F0, "gpio_out after toggle");
    check(PSLVERR, 0, "never an error");

    finish_test;
end

endmodule
