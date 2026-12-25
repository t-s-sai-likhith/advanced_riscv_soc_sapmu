`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// UART  -  APB slave
//
//   0x00 TX_DATA  W   push byte into TX FIFO (ignored if full)
//   0x04 RX_DATA  R   pop byte from RX FIFO  (0 if empty)
//   0x08 STATUS   R   [0] tx_full  [1] tx_empty  [2] rx_valid
//                     [3] rx_full  [4] tx_busy
//                     [5] rx_overrun  [6] frame_error   (W1C)
//   0x0C CTRL     RW  [0] tx_en  [1] rx_en  [2] rx_irq_en  [3] tx_irq_en
//   0x10 BAUD_DIV RW  clock cycles per bit (reset = DEFAULT_BAUD_DIV)
//
//   irq = (rx_irq_en & rx_valid) | (tx_irq_en & tx_empty)
//
// 8-entry FIFOs on both directions, so the CPU can queue a
// whole short message without polling every byte.
// ============================================================

module uart_apb #(

    parameter FIFO_DEPTH       = 8,
    parameter DEFAULT_BAUD_DIV = 434            // 50 MHz / 115200

) (

    // APB slave
    input  wire        PCLK,
    input  wire        PRESETn,
    input  wire        PSEL,
    input  wire        PENABLE,
    input  wire        PWRITE,
    input  wire [11:0] PADDR,
    input  wire [31:0] PWDATA,
    output reg  [31:0] PRDATA,
    output wire        PREADY,
    output wire        PSLVERR,

    // Serial pins
    output wire        uart_tx,
    input  wire        uart_rx,

    // Interrupt
    output wire        irq

);

// ============================================================
// APB access decode (zero wait states)
// ============================================================

assign PREADY  = 1'b1;
assign PSLVERR = 1'b0;

wire wr = PSEL && PENABLE &&  PWRITE;
wire rd = PSEL && PENABLE && !PWRITE;

// ============================================================
// Registers
// ============================================================

reg [3:0]  ctrl;
reg [15:0] baud_div;
reg        rx_overrun;
reg        frame_err;

wire tx_en     = ctrl[`UART_CTRL_TX_EN];
wire rx_en     = ctrl[`UART_CTRL_RX_EN];

// ============================================================
// FIFOs
// ============================================================

wire [7:0] tx_fifo_data, rx_fifo_data;
wire       tx_full, tx_empty, rx_full, rx_empty;
wire       tx_pop;
wire [7:0] rx_byte;
wire       rx_byte_valid, rx_frame_error;
wire       tx_busy;

wire tx_push = wr && (PADDR == `UART_TX_DATA);
wire rx_pop  = rd && (PADDR == `UART_RX_DATA);

sync_fifo #(.WIDTH(8), .DEPTH(FIFO_DEPTH)) tx_fifo (
    .clk(PCLK), .rst_n(PRESETn),
    .wr_en(tx_push), .wr_data(PWDATA[7:0]),
    .rd_en(tx_pop),  .rd_data(tx_fifo_data),
    .full(tx_full),  .empty(tx_empty), .count()
);

sync_fifo #(.WIDTH(8), .DEPTH(FIFO_DEPTH)) rx_fifo (
    .clk(PCLK), .rst_n(PRESETn),
    .wr_en(rx_byte_valid), .wr_data(rx_byte),
    .rd_en(rx_pop),        .rd_data(rx_fifo_data),
    .full(rx_full),        .empty(rx_empty), .count()
);

// ============================================================
// Transmitter / receiver
// ============================================================

uart_tx tx_unit (
    .clk(PCLK), .rst_n(PRESETn),
    .enable(tx_en), .baud_div(baud_div),
    .data_valid(!tx_empty), .data(tx_fifo_data), .data_pop(tx_pop),
    .tx(uart_tx), .busy(tx_busy)
);

uart_rx rx_unit (
    .clk(PCLK), .rst_n(PRESETn),
    .enable(rx_en), .baud_div(baud_div),
    .rx(uart_rx),
    .data(rx_byte), .data_valid(rx_byte_valid), .frame_error(rx_frame_error)
);

// ============================================================
// Register writes
// ============================================================

always @(posedge PCLK or negedge PRESETn) begin

    if (!PRESETn) begin
        ctrl       <= 4'b0011;                 // TX and RX enabled, no irq
        baud_div   <= DEFAULT_BAUD_DIV;
        rx_overrun <= 1'b0;
        frame_err  <= 1'b0;
    end

    else begin

        // Error flags: set by hardware, cleared by writing 1
        if (rx_byte_valid && rx_full) rx_overrun <= 1'b1;
        if (rx_frame_error)           frame_err  <= 1'b1;

        if (wr) begin
            case (PADDR)
                `UART_CTRL:     ctrl     <= PWDATA[3:0];
                `UART_BAUD_DIV: baud_div <= (PWDATA[15:0] < 2) ? 16'd2 : PWDATA[15:0];
                `UART_STATUS: begin
                    if (PWDATA[`UART_ST_RX_OVERRUN]) rx_overrun <= 1'b0;
                    if (PWDATA[`UART_ST_FRAME_ERR])  frame_err  <= 1'b0;
                end
                default: ;
            endcase
        end

    end

end

// ============================================================
// Register reads
// ============================================================

wire [31:0] status = {25'b0, frame_err, rx_overrun, tx_busy,
                      rx_full, !rx_empty, tx_empty, tx_full};

always @(*) begin

    case (PADDR)
        `UART_RX_DATA:  PRDATA = rx_empty ? 32'b0 : {24'b0, rx_fifo_data};
        `UART_STATUS:   PRDATA = status;
        `UART_CTRL:     PRDATA = {28'b0, ctrl};
        `UART_BAUD_DIV: PRDATA = {16'b0, baud_div};
        default:        PRDATA = 32'b0;
    endcase

end

// ============================================================
// Interrupt (level)
// ============================================================

assign irq = (ctrl[`UART_CTRL_RX_IE] && !rx_empty) ||
             (ctrl[`UART_CTRL_TX_IE] &&  tx_empty && !tx_busy);

endmodule
