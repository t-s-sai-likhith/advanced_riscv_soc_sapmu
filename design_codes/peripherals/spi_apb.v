`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// SPI MASTER  -  APB slave
//
//   0x00 TX_DATA  W   start an 8-bit transfer with this byte.
//                     Writing while busy -> ignored + PSLVERR.
//   0x04 RX_DATA  R   byte received during the last transfer
//   0x08 CTRL     RW  [0] CPOL  [1] CPHA  [2] irq_en
//                     [3] cs_manual  [4] cs_level (manual CS value)
//                     [15:8] CLK_DIV (SCLK half period, clk cycles)
//   0x0C STATUS   R   [0] busy  [1] done (W1C)
//
//   irq = irq_en & done
//
// Chip select: automatic (low during each transfer) or manual
// (cs_manual = 1, then cs_n = cs_level) for multi-byte frames.
// ============================================================

module spi_apb (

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

    // SPI pins
    output wire        spi_sclk,
    output wire        spi_mosi,
    input  wire        spi_miso,
    output wire        spi_cs_n,

    // Interrupt
    output wire        irq

);

assign PREADY = 1'b1;

wire wr = PSEL && PENABLE && PWRITE;

reg  [15:0] ctrl;
reg         done_flag;

wire        busy;
wire        done_pulse;
wire        cs_active;
wire [7:0]  rx_byte;

wire start = wr && (PADDR == `SPI_TX_DATA) && !busy;

// Error response: TX write while a transfer is running
assign PSLVERR = wr && (PADDR == `SPI_TX_DATA) && busy;

spi_master core (
    .clk(PCLK), .rst_n(PRESETn),
    .cpol(ctrl[`SPI_CTRL_CPOL]), .cpha(ctrl[`SPI_CTRL_CPHA]), .clk_div(ctrl[15:8]),
    .start(start), .tx_byte(PWDATA[7:0]), .rx_byte(rx_byte),
    .busy(busy), .done(done_pulse),
    .sclk(spi_sclk), .mosi(spi_mosi), .miso(spi_miso), .cs_active(cs_active)
);

assign spi_cs_n = ctrl[`SPI_CTRL_CS_MANUAL] ? ctrl[`SPI_CTRL_CS_LEVEL] : !cs_active;

always @(posedge PCLK or negedge PRESETn) begin

    if (!PRESETn) begin
        ctrl      <= 16'h0410;              // CLK_DIV = 4, mode 0, CS level high
        done_flag <= 1'b0;
    end

    else begin

        if (done_pulse)
            done_flag <= 1'b1;
        else if (start)
            done_flag <= 1'b0;              // new transfer clears done

        if (wr) begin
            case (PADDR)
                `SPI_CTRL:   ctrl <= PWDATA[15:0];
                `SPI_STATUS: if (PWDATA[`SPI_ST_DONE]) done_flag <= 1'b0;
                default: ;
            endcase
        end

    end

end

always @(*) begin

    case (PADDR)
        `SPI_RX_DATA: PRDATA = {24'b0, rx_byte};
        `SPI_CTRL:    PRDATA = {16'b0, ctrl};
        `SPI_STATUS:  PRDATA = {30'b0, done_flag, busy};
        default:      PRDATA = 32'b0;
    endcase

end

assign irq = ctrl[`SPI_CTRL_IE] && done_flag;

endmodule
