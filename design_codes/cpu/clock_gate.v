`timescale 1ns / 1ps

// ============================================================
// INTEGRATED CLOCK GATE (ICG)          low-power technique: clock gating
//
// Glitch-free clock gate, the standard cell used in ASIC flows:
//
//            +-------+
//   en ----->| LATCH |---- en_latched --+
//            | (open |                  |   +-----+
//   clk -o-->|  when |                  +-->|     |
//        |   | clk=0)|                      | AND |---> gclk
//        |   +-------+                      |     |
//        +------------------------------------->|     |
//                                           +-----+
//
// The latch only follows 'en' while clk is LOW, so 'en' can never
// change while clk is HIGH and the gated clock has no glitches.
// When en = 0, gclk stays low: every flip-flop behind it stops
// switching (no clock power, no data power).
//
// ENABLE = 0 builds a plain wire (gclk = clk): the "baseline" CPU.
//
// FPGA synthesis maps the gate to a BUFGCE global clock buffer with
// clock enable (the FPGA equivalent of an ICG).
// ============================================================

module clock_gate #(

    parameter ENABLE = 1

) (

    input  wire clk,
    input  wire en,
    output wire gclk

);

generate

    if (ENABLE == 0) begin : no_gate

        assign gclk = clk;

    end

    else begin : icg

`ifdef SYNTHESIS
        BUFGCE bufgce_inst (.I(clk), .CE(en), .O(gclk));
`else
        reg en_latched;

        always @(clk or en)
            if (!clk)
                en_latched = en;           // transparent while clk is low

        initial en_latched = 1'b1;

        assign gclk = clk & en_latched;
`endif

    end

endgenerate

endmodule
