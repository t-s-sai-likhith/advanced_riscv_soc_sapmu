`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// INTERRUPT CONTROLLER  -  APB slave  (NUM_SRC sources, max 32)
//
//   0x00 IER   RW   per-source enable
//   0x04 IPR   R    pending sources (before masking)
//   0x08 IAR   W1C  acknowledge: clears pending EDGE-type sources
//   0x0C IVR   R    [31] valid  [4:0] id of the highest-priority
//                   enabled pending source (0 = highest priority)
//   0x10 TYPE  RW   per source: 1 = edge-triggered, 0 = level
//
// Level sources (default): IPR bit = the input line itself.
//   The ISR clears the cause in the peripheral (e.g. timer STATUS),
//   which drops the line. Nothing is lost or double-counted.
// Edge sources: a rising edge sets the IPR bit; software clears
//   it by writing 1 to IAR.
//
//   irq_out = |(IPR & IER)    -> CPU external interrupt input
//
// Typical ISR:
//   id = IVR[4:0]; handle source id; (edge) write 1<<id to IAR
// ============================================================

module intc_apb #(

    parameter NUM_SRC = 8

) (

    // APB slave
    input  wire               PCLK,
    input  wire               PRESETn,
    input  wire               PSEL,
    input  wire               PENABLE,
    input  wire               PWRITE,
    input  wire [11:0]        PADDR,
    input  wire [31:0]        PWDATA,
    output reg  [31:0]        PRDATA,
    output wire               PREADY,
    output wire               PSLVERR,

    // Interrupt sources / output
    input  wire [NUM_SRC-1:0] irq_src,
    output wire               irq_out

);

assign PREADY  = 1'b1;
assign PSLVERR = 1'b0;

wire wr = PSEL && PENABLE && PWRITE;

reg [NUM_SRC-1:0] ier;
reg [NUM_SRC-1:0] type_edge;
reg [NUM_SRC-1:0] edge_pending;
reg [NUM_SRC-1:0] src_prev;

wire [NUM_SRC-1:0] rising  = irq_src & ~src_prev;
wire [NUM_SRC-1:0] pending = (type_edge & edge_pending) | (~type_edge & irq_src);
wire [NUM_SRC-1:0] active  = pending & ier;

assign irq_out = |active;

// ------------------------------------------------------------
// Priority encoder: lowest index wins
// ------------------------------------------------------------

reg [4:0] top_id;
integer   k;

always @(*) begin
    top_id = 5'd0;
    for (k = NUM_SRC - 1; k >= 0; k = k - 1)
        if (active[k])
            top_id = k;
end

// ------------------------------------------------------------
// Registers
// ------------------------------------------------------------

always @(posedge PCLK or negedge PRESETn) begin

    if (!PRESETn) begin
        ier          <= 0;
        type_edge    <= 0;
        edge_pending <= 0;
        src_prev     <= 0;
    end

    else begin

        src_prev <= irq_src;

        // Acknowledge first, then a new edge in the same cycle wins
        if (wr && PADDR == `INTC_IAR)
            edge_pending <= (edge_pending & ~PWDATA[NUM_SRC-1:0]) | rising;
        else
            edge_pending <= edge_pending | rising;

        if (wr) begin
            case (PADDR)
                `INTC_IER:  ier       <= PWDATA[NUM_SRC-1:0];
                `INTC_TYPE: type_edge <= PWDATA[NUM_SRC-1:0];
                default: ;
            endcase
        end

    end

end

always @(*) begin

    PRDATA = 32'b0;

    case (PADDR)
        `INTC_IER:  PRDATA[NUM_SRC-1:0] = ier;
        `INTC_IPR:  PRDATA[NUM_SRC-1:0] = pending;
        `INTC_IVR:  PRDATA = {irq_out, 26'b0, top_id};
        `INTC_TYPE: PRDATA[NUM_SRC-1:0] = type_edge;
        default: ;
    endcase

end

endmodule
