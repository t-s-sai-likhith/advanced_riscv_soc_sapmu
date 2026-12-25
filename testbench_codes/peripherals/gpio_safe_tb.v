`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// UNIT TEST: gpio_apb SAFE register / safety_evt (SAPMU safety source)
//
//  1  SAFE resets to 0, read / write, no effect on irq
//  2  safety_evt = |(IP & SAFE), independent of IE
//  3  only the selected pins raise it; level until IP is cleared (W1C)
//  4  an edge in the clear cycle is not lost (IP set again -> event again)
//  5  output pins never raise it (edge detect only on inputs)
// ============================================================

module gpio_safe_tb;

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
wire        irq, safety_evt;

gpio_apb #(.WIDTH(16)) dut (
    .PCLK(PCLK), .PRESETn(PRESETn), .PSEL(PSEL), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR), .PWDATA(PWDATA), .PRDATA(PRDATA), .PREADY(PREADY), .PSLVERR(PSLVERR),
    .gpio_out(gpio_out), .gpio_oe(gpio_oe), .gpio_in(gpio_in), .irq(irq),
    .safety_evt(safety_evt)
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

// ---- signal logging ----
always @(PRESETn)    tb_event("RESET", !PRESETn ? "PRESETn = 0" : "PRESETn = 1 (reset released)");
always @(gpio_in)    $fdisplay(tb_out, "  [%t] pins  : gpio_in = %b (pin 15 = e-stop, idle high)", $time, gpio_in);
always @(gpio_out)   $fdisplay(tb_out, "  [%t] pins  : gpio_out = %b", $time, gpio_out);
always @(safety_evt) $fdisplay(tb_out, "  [%t] >> SAFETY : safety_evt = %b  (|(IP & SAFE) -> SAPMU)", $time, safety_evt);
always @(irq)        $fdisplay(tb_out, "  [%t] >> IRQ : irq = %b", $time, irq);

reg [31:0] r;

initial begin
    tb_begin("gpio_safe_tb", "gpio_apb (SAFE register, safety_evt output)",
             "the GPIO SAFE register marks pins whose pending edge is an urgent safety event for the SAPMU (e.g. the e-stop on pin 15): safety_evt = |(IP & SAFE), independent of IE, held until W1C, an edge in the clear cycle is kept, output pins never raise it");
    tb_watchdog(100000);
    apb_idle;
    gpio_in = 16'h8000;                         // pin 15 idle high (e-stop)
    PRESETn = 0; #45 PRESETn = 1;
    repeat (4) @(posedge PCLK);

    tb_test("SAFE register",
            "clear the power-up edge of pin 15, read SAFE, write 0xFFFF8001",
            "SAFE resets to 0 and stores only the 16 implemented bits (0x8001); no event without a pending edge");
    apb_write(`GPIO_IP, 32'hFFFF);              // drop the power-up edge of pin 15
    apb_read(`GPIO_SAFE, r);  check(r, 0, "SAFE reset");
    apb_write(`GPIO_SAFE, 32'hFFFF_8001);
    apb_read(`GPIO_SAFE, r);  check(r, 32'h8001, "SAFE stores WIDTH bits");
    check(safety_evt, 0, "no event without pending edge");

    tb_test("Falling edge on pin 15 with IE = 0",
            "TRIG[15] = falling, pin 15 1 -> 0 (e-stop pressed)",
            "safety_evt = 1 although IE = 0; no irq");
    apb_write(`GPIO_TRIG, 32'h8000);            // falling edge
    gpio_in[15] = 0;
    repeat (4) @(posedge PCLK); #1;
    check(safety_evt, 1, "safety_evt with IE = 0");
    check(irq, 0, "no irq (IE = 0)");

    tb_test("Level until W1C, only the selected pins",
            "pin 15 back to 1, then W1C of IP[15]; rising edge on pin 3 (not in SAFE)",
            "safety_evt stays until IP[15] is cleared; pin 3 becomes pending but does not raise safety_evt");
    gpio_in[15] = 1;
    repeat (4) @(posedge PCLK); #1;
    check(safety_evt, 1, "still pending after the pin returns");
    apb_write(`GPIO_IP, 32'h8000);
    #1 check(safety_evt, 0, "cleared by W1C");
    gpio_in[3] = 1;                              // rising edge, pin 3 not in SAFE
    repeat (4) @(posedge PCLK); #1;
    apb_read(`GPIO_IP, r); check(r, 32'h0008, "pin 3 pending");
    check(safety_evt, 0, "pin 3 does not raise the safety event");
    apb_write(`GPIO_IP, 32'h0008);

    tb_test("Edge during the clear is not lost",
            "pin 15 falls so that its edge is detected in the same cycle as the W1C of IP[15]",
            "IP[15] set again, safety_evt stays 1");
    @(posedge PCLK); #1 gpio_in[15] = 0;         // edge detected in the 3rd cycle ...
    apb_write(`GPIO_IP, 32'h8000);               // ... = the W1C access edge
    #1;
    apb_read(`GPIO_IP, r);
    check(r[15], 1, "edge in the clear cycle kept in IP");
    check(safety_evt, 1, "and the safety event stays");
    apb_write(`GPIO_IP, 32'h8000);
    gpio_in[15] = 1;

    tb_test("Output pins never raise the safety event",
            "SAFE = 0x0001, pin 0 an output toggled 1 -> 0",
            "safety_evt stays 0");
    apb_write(`GPIO_SAFE, 32'h0001);
    apb_write(`GPIO_DIR, 32'h0001);
    apb_write(`GPIO_OUT, 32'h0001);
    apb_write(`GPIO_OUT, 32'h0000);
    repeat (4) @(posedge PCLK); #1;
    check(safety_evt, 0, "output toggles: no event");

    finish_test;
end

endmodule
