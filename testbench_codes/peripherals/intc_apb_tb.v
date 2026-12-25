`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// UNIT TEST: intc_apb  (8 sources)
//  level sources follow the line, edge sources latch,
//  IER masking, priority via IVR, IAR acknowledge,
//  an edge arriving during an acknowledge is not lost.
// ============================================================

module intc_apb_tb;

localparam CLK_NS = 10;

reg         PCLK = 0;
reg         PRESETn;
reg         PSEL, PENABLE, PWRITE;
reg  [11:0] PADDR;
reg  [31:0] PWDATA;
wire [31:0] PRDATA;
wire        PREADY, PSLVERR;

reg  [7:0]  irq_src;
wire        irq_out;

intc_apb #(.NUM_SRC(8)) dut (
    .PCLK(PCLK), .PRESETn(PRESETn), .PSEL(PSEL), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR), .PWDATA(PWDATA), .PRDATA(PRDATA), .PREADY(PREADY), .PSLVERR(PSLVERR),
    .irq_src(irq_src), .irq_out(irq_out)
);

always #(CLK_NS/2) PCLK = ~PCLK;

function [8*8-1:0] reg_name;
    input [11:0] a;
    case (a)
        `INTC_IER:  reg_name = "IER     ";
        `INTC_IPR:  reg_name = "IPR     ";
        `INTC_IAR:  reg_name = "IAR     ";
        `INTC_IVR:  reg_name = "IVR     ";
        `INTC_TYPE: reg_name = "TYPE    ";
        default:    reg_name = "(other) ";
    endcase
endfunction

`include "apb_master_bfm.vh"

// ---- signal logging ----
always @(PRESETn) tb_event("RESET", !PRESETn ? "PRESETn = 0" : "PRESETn = 1 (reset released)");
always @(irq_src) $fdisplay(tb_out, "  [%t] lines : irq_src = %b (sources 7..0, driven by the testbench)", $time, irq_src);
always @(irq_out) $fdisplay(tb_out, "  [%t] >> IRQ : irq_out to the CPU = %b", $time, irq_out);

reg [31:0] r;

initial begin
    tb_begin("intc_apb_tb", "intc_apb (8 sources)",
             "interrupt controller: level sources follow their line, edge sources latch a pulse, IER masking, fixed priority reported in IVR (lowest id first), IAR acknowledge of edge sources, an edge arriving during the acknowledge is kept");
    tb_watchdog(100000);
    apb_idle;
    irq_src = 8'h00;
    PRESETn = 0; #45 PRESETn = 1;

    // --------------------------------------------------------
    tb_test("Reset values",
            "read IER, IPR, IVR, TYPE",
            "all 0 (all sources level-type, none enabled, IVR not valid)");
    apb_read(`INTC_IER, r);  check(r, 0, "IER");
    apb_read(`INTC_IPR, r);  check(r, 0, "IPR");
    apb_read(`INTC_IVR, r);  check(r, 0, "IVR (valid = 0)");
    apb_read(`INTC_TYPE, r); check(r, 0, "TYPE (all level)");
    check(irq_out, 0, "irq_out");

    // --------------------------------------------------------
    tb_test("Level source 2: masked, enabled, released",
            "irq_src[2] = 1, IER = 0x04, then irq_src[2] = 0",
            "pending in IPR but masked; irq_out with IER; IVR = valid | 2; IPR follows the line");
    irq_src[2] = 1'b1; #1;
    apb_read(`INTC_IPR, r);  check(r, 32'h04, "IPR shows source 2");
    check(irq_out, 0, "masked by IER");
    apb_write(`INTC_IER, 32'h04);
    check(irq_out, 1, "irq_out when enabled");
    apb_read(`INTC_IVR, r);  check(r, 32'h8000_0002, "IVR = valid, id 2");
    irq_src[2] = 1'b0; #1;
    check(irq_out, 0, "level source released at peripheral");
    apb_read(`INTC_IPR, r);  check(r, 0, "IPR follows the line");

    // --------------------------------------------------------
    tb_test("Priority",
            "sources 5 and 3 active, then 3 released, then source 0 added",
            "IVR id 3 first (lower id = higher priority), then 5, then 0 beats everyone");
    apb_write(`INTC_IER, 32'hFF);
    irq_src = 8'b0010_1000; #1;
    apb_read(`INTC_IVR, r);  check(r, 32'h8000_0003, "IVR id 3 (higher priority)");
    irq_src[3] = 1'b0; #1;
    apb_read(`INTC_IVR, r);  check(r, 32'h8000_0005, "IVR id 5 after 3 cleared");
    irq_src[0] = 1'b1; #1;
    apb_read(`INTC_IVR, r);  check(r, 32'h8000_0000, "source 0 beats everyone");
    irq_src = 8'h00; #1;

    // --------------------------------------------------------
    tb_test("Edge source 1: a 1-clock pulse is latched",
            "TYPE = 0x02, 1-clock pulse on irq_src[1], then IAR = 0x02",
            "pulse latched in IPR with irq_out; cleared by the IAR acknowledge");
    apb_write(`INTC_TYPE, 32'h02);
    @(posedge PCLK); #1 irq_src[1] = 1'b1;
    @(posedge PCLK); #1 irq_src[1] = 1'b0;
    repeat (2) @(posedge PCLK); #1;
    apb_read(`INTC_IPR, r);  check(r, 32'h02, "pulse latched in IPR");
    check(irq_out, 1, "irq_out");
    apb_write(`INTC_IAR, 32'h02);
    apb_read(`INTC_IPR, r);  check(r, 0, "cleared by IAR");
    check(irq_out, 0, "irq_out low");

    // --------------------------------------------------------
    tb_test("Edge source held high fires only once",
            "irq_src[1] held high, IAR, wait; then a new 0 -> 1 edge",
            "no re-trigger while the line stays high; a new rising edge is latched again");
    irq_src[1] = 1'b1;
    repeat (3) @(posedge PCLK); #1;
    apb_write(`INTC_IAR, 32'h02);
    repeat (3) @(posedge PCLK); #1;
    apb_read(`INTC_IPR, r);  check(r, 0, "no re-trigger while held high");
    irq_src[1] = 1'b0;
    @(posedge PCLK); #1 irq_src[1] = 1'b1;
    repeat (2) @(posedge PCLK); #1;
    apb_read(`INTC_IPR, r);  check(r, 32'h02, "new rising edge latched");
    apb_write(`INTC_IAR, 32'h02);
    irq_src[1] = 1'b0;

    // --------------------------------------------------------
    tb_test("New edge in the same cycle as its acknowledge",
            "edge source 6 pending; a new rising edge arrives in the completing edge of the IAR write",
            "the second edge is not lost (IPR[6] = 1), the next IAR clears it");
    apb_write(`INTC_TYPE, 32'h42);
    @(posedge PCLK); #1 irq_src[6] = 1'b1;              // first edge
    @(posedge PCLK); #1 irq_src[6] = 1'b0;
    repeat (2) @(posedge PCLK); #1;
    fork
        apb_write(`INTC_IAR, 32'h40);
        begin                                       // apb_write: SETUP edge, ACCESS edge,
            @(posedge PCLK); @(posedge PCLK);       // then the completing edge, where
            #2 irq_src[6] = 1'b1;                   // the new edge is detected too
        end
    join
    apb_read(`INTC_IPR, r);  check(r[6], 1, "second edge not lost");
    apb_write(`INTC_IAR, 32'h40);
    apb_read(`INTC_IPR, r);  check(r[6], 0, "cleared by next IAR");
    irq_src[6] = 1'b0;

    // --------------------------------------------------------
    tb_test("IAR does not affect level sources",
            "TYPE = 0, irq_src[4] = 1, IAR = 0xFF",
            "level source 4 still pending; irq_out drops only when the line is released");
    apb_write(`INTC_TYPE, 32'h00);
    irq_src[4] = 1'b1; #1;
    apb_write(`INTC_IAR, 32'hFF);
    apb_read(`INTC_IPR, r);  check(r, 32'h10, "level source still pending");
    irq_src[4] = 1'b0; #1;
    check(irq_out, 0, "irq_out after release");

    finish_test;
end

endmodule
