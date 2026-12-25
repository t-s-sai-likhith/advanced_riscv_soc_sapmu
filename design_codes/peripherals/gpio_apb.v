`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// GPIO  -  APB slave  (WIDTH pins, default 16)
//
//   0x00 DIR   RW   1 = pin is an output
//   0x04 OUT   RW   value driven on output pins
//   0x08 IN    R    pin value after a 2-flop synchronizer
//   0x0C IE    RW   per-pin interrupt enable
//   0x10 IP    R/W1C per-pin interrupt pending (edge detected)
//   0x14 TRIG  RW   per-pin edge select: 0 = rising, 1 = falling
//
//   0x18 SAFE  RW   pins whose pending edge (IP) is an urgent SAPMU
//                   safety event (e.g. the emergency-stop button)
//
//   irq        = |(IP & IE)
//   safety_evt = |(IP & SAFE)  level: held until the ISR clears IP (W1C),
//                independent of IE, so the safety path does not depend on
//                the interrupt configuration
//
// Pins: gpio_out / gpio_oe (= DIR) go to a tri-state pad;
// gpio_in comes from the pad.  An output pin reads back its own
// driven value through IN.
// ============================================================

module gpio_apb #(

    parameter WIDTH = 16

) (

    // APB slave
    input  wire             PCLK,
    input  wire             PRESETn,
    input  wire             PSEL,
    input  wire             PENABLE,
    input  wire             PWRITE,
    input  wire [11:0]      PADDR,
    input  wire [31:0]      PWDATA,
    output reg  [31:0]      PRDATA,
    output wire             PREADY,
    output wire             PSLVERR,

    // Pins
    output wire [WIDTH-1:0] gpio_out,
    output wire [WIDTH-1:0] gpio_oe,
    input  wire [WIDTH-1:0] gpio_in,

    // Interrupt
    output wire             irq,

    // SAPMU safety event
    output wire             safety_evt

);

assign PREADY  = 1'b1;
assign PSLVERR = 1'b0;

wire wr = PSEL && PENABLE && PWRITE;

reg [WIDTH-1:0] dir_reg, out_reg, ie_reg, ip_reg, trig_reg, safe_reg;
reg [WIDTH-1:0] in_meta, in_sync, in_prev;

assign gpio_out = out_reg;
assign gpio_oe  = dir_reg;

// Output pins read back what they drive; input pins read the pad
wire [WIDTH-1:0] pin_value = (dir_reg & out_reg) | (~dir_reg & in_sync);

// Edge detection on the synchronized inputs
wire [WIDTH-1:0] rising  =  in_sync & ~in_prev;
wire [WIDTH-1:0] falling = ~in_sync &  in_prev;
wire [WIDTH-1:0] event_hit = ~dir_reg & ((~trig_reg & rising) | (trig_reg & falling));

always @(posedge PCLK or negedge PRESETn) begin

    if (!PRESETn) begin
        dir_reg  <= 0;
        out_reg  <= 0;
        ie_reg   <= 0;
        ip_reg   <= 0;
        trig_reg <= 0;
        safe_reg <= 0;
        in_meta  <= 0;
        in_sync  <= 0;
        in_prev  <= 0;
    end

    else begin

        in_meta <= gpio_in;
        in_sync <= in_meta;
        in_prev <= in_sync;

        // W1C clear first, then new events win (an edge is never lost)
        if (wr && PADDR == `GPIO_IP)
            ip_reg <= (ip_reg & ~PWDATA[WIDTH-1:0]) | event_hit;
        else
            ip_reg <= ip_reg | event_hit;

        if (wr) begin
            case (PADDR)
                `GPIO_DIR:  dir_reg  <= PWDATA[WIDTH-1:0];
                `GPIO_OUT:  out_reg  <= PWDATA[WIDTH-1:0];
                `GPIO_IE:   ie_reg   <= PWDATA[WIDTH-1:0];
                `GPIO_TRIG: trig_reg <= PWDATA[WIDTH-1:0];
                `GPIO_SAFE: safe_reg <= PWDATA[WIDTH-1:0];
                default: ;
            endcase
        end

    end

end

always @(*) begin

    PRDATA = 32'b0;

    case (PADDR)
        `GPIO_DIR:  PRDATA[WIDTH-1:0] = dir_reg;
        `GPIO_OUT:  PRDATA[WIDTH-1:0] = out_reg;
        `GPIO_IN:   PRDATA[WIDTH-1:0] = pin_value;
        `GPIO_IE:   PRDATA[WIDTH-1:0] = ie_reg;
        `GPIO_IP:   PRDATA[WIDTH-1:0] = ip_reg;
        `GPIO_TRIG: PRDATA[WIDTH-1:0] = trig_reg;
        `GPIO_SAFE: PRDATA[WIDTH-1:0] = safe_reg;
        default: ;
    endcase

end

assign irq        = |(ip_reg & ie_reg);
assign safety_evt = |(ip_reg & safe_reg);

endmodule
