`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// PERIPHERAL SUBSYSTEM
//
//   CPU data bus --> apb_bus --> UART, SPI, GPIO, TIMER, INTC
//
//   Interrupt routing (into the INTC, 0 = highest priority):
//     src 0 : TIMER     src 1 : UART     src 2 : SPI     src 3 : GPIO
//   INTC irq_out --> CPU irq_external
//
// In the SoC (Phase 5) connect the cpu_* ports to the ext_* port
// of cpu_top and irq_external to its irq_external input.
// ============================================================

module periph_subsystem #(

    parameter UART_BAUD_DIV = 434,     // 50 MHz / 115200
    parameter GPIO_WIDTH    = 16

) (

    input  wire                  clk,
    input  wire                  rst_n,

    // -------------------- CPU data bus -----------------------
    input  wire [31:0]           cpu_addr,
    input  wire [31:0]           cpu_wdata,
    input  wire [3:0]            cpu_wstrb,
    input  wire                  cpu_we,
    input  wire                  cpu_re,
    output wire [31:0]           cpu_rdata,
    output wire                  cpu_ready,
    output wire                  cpu_error,

    // -------------------- Interrupt to CPU -------------------
    output wire                  irq_external,

    // -------------------- Pins --------------------------------
    output wire                  uart_tx,
    input  wire                  uart_rx,

    output wire                  spi_sclk,
    output wire                  spi_mosi,
    input  wire                  spi_miso,
    output wire                  spi_cs_n,

    output wire [GPIO_WIDTH-1:0] gpio_out,
    output wire [GPIO_WIDTH-1:0] gpio_oe,
    input  wire [GPIO_WIDTH-1:0] gpio_in,

    // -------------------- SAPMU ------------------------------
    output wire                  safety_evt,       // GPIO: IP & SAFE
    input  wire [31:0]           sapmu_period,     // timer ADAPT period
    input  wire                  sapmu_period_valid,
    input  wire                  sapmu_escalate

);

localparam N = `NUM_APB_SLAVES;

// ------------------------------------------------------------
// APB signals
// ------------------------------------------------------------

wire [31:0]   PADDR, PWDATA;
wire [3:0]    PSTRB;
wire          PWRITE, PENABLE;
wire [N-1:0]  PSEL, PREADY, PSLVERR;
wire [32*N-1:0] PRDATA;

wire irq_uart, irq_spi, irq_gpio, irq_timer;

apb_bus #(.NUM_SLAVES(N)) bus (
    .PCLK(clk), .PRESETn(rst_n),
    .cpu_addr(cpu_addr), .cpu_wdata(cpu_wdata), .cpu_wstrb(cpu_wstrb),
    .cpu_we(cpu_we), .cpu_re(cpu_re),
    .cpu_rdata(cpu_rdata), .cpu_ready(cpu_ready), .cpu_error(cpu_error),
    .PADDR(PADDR), .PWDATA(PWDATA), .PSTRB(PSTRB), .PWRITE(PWRITE), .PENABLE(PENABLE),
    .PSEL(PSEL), .PRDATA(PRDATA), .PREADY(PREADY), .PSLVERR(PSLVERR)
);

// ------------------------------------------------------------
// Slaves
// ------------------------------------------------------------

uart_apb #(.DEFAULT_BAUD_DIV(UART_BAUD_DIV)) uart (
    .PCLK(clk), .PRESETn(rst_n),
    .PSEL(PSEL[`SLV_UART]), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR[11:0]), .PWDATA(PWDATA),
    .PRDATA(PRDATA[32*`SLV_UART +: 32]), .PREADY(PREADY[`SLV_UART]), .PSLVERR(PSLVERR[`SLV_UART]),
    .uart_tx(uart_tx), .uart_rx(uart_rx), .irq(irq_uart)
);

spi_apb spi (
    .PCLK(clk), .PRESETn(rst_n),
    .PSEL(PSEL[`SLV_SPI]), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR[11:0]), .PWDATA(PWDATA),
    .PRDATA(PRDATA[32*`SLV_SPI +: 32]), .PREADY(PREADY[`SLV_SPI]), .PSLVERR(PSLVERR[`SLV_SPI]),
    .spi_sclk(spi_sclk), .spi_mosi(spi_mosi), .spi_miso(spi_miso), .spi_cs_n(spi_cs_n),
    .irq(irq_spi)
);

gpio_apb #(.WIDTH(GPIO_WIDTH)) gpio (
    .PCLK(clk), .PRESETn(rst_n),
    .PSEL(PSEL[`SLV_GPIO]), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR[11:0]), .PWDATA(PWDATA),
    .PRDATA(PRDATA[32*`SLV_GPIO +: 32]), .PREADY(PREADY[`SLV_GPIO]), .PSLVERR(PSLVERR[`SLV_GPIO]),
    .gpio_out(gpio_out), .gpio_oe(gpio_oe), .gpio_in(gpio_in), .irq(irq_gpio),
    .safety_evt(safety_evt)
);

timer_apb timer (
    .PCLK(clk), .PRESETn(rst_n),
    .PSEL(PSEL[`SLV_TIMER]), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR[11:0]), .PWDATA(PWDATA),
    .PRDATA(PRDATA[32*`SLV_TIMER +: 32]), .PREADY(PREADY[`SLV_TIMER]), .PSLVERR(PSLVERR[`SLV_TIMER]),
    .irq(irq_timer),
    .adapt_period(sapmu_period), .adapt_valid(sapmu_period_valid), .adapt_escalate(sapmu_escalate)
);

intc_apb #(.NUM_SRC(8)) intc (
    .PCLK(clk), .PRESETn(rst_n),
    .PSEL(PSEL[`SLV_INTC]), .PENABLE(PENABLE), .PWRITE(PWRITE),
    .PADDR(PADDR[11:0]), .PWDATA(PWDATA),
    .PRDATA(PRDATA[32*`SLV_INTC +: 32]), .PREADY(PREADY[`SLV_INTC]), .PSLVERR(PSLVERR[`SLV_INTC]),
    .irq_src({4'b0000, irq_gpio, irq_spi, irq_uart, irq_timer}),
    .irq_out(irq_external)
);

endmodule
