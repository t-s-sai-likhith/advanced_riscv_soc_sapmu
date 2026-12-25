`timescale 1ns / 1ps

// ============================================================
// SOC TOP  -  SECURE RISC-V RV32I CPU + APB PERIPHERAL SUBSYSTEM
//
// The CPU contains a hardware shadow stack (security_unit) that
// blocks return-address attacks (see design_codes/cpu/security_unit.v).
//
//   +-------------------------- soc_top ---------------------------+
//   |                                                              |
//   |   cpu_top (RV32I core + 4 KB IMEM + 4 KB DMEM)               |
//   |        | ext_* bus (0x4000_0000 +)        ^ irq_external     |
//   |        v                                  |                  |
//   |   periph_subsystem:  apb_bus -> UART  SPI  GPIO  TIMER  INTC |
//   |                                                              |
//   +--------------------------------------------------------------+
//
// Memory map
//   0x0000_0000  IMEM (program, loaded from IMEM_FILE)
//   0x2000_0000  DMEM
//   0x4000_0000  UART    0x4000_1000  SPI    0x4000_2000  GPIO
//   0x4000_3000  TIMER   0x4000_4000  INTC
//
// All peripheral interrupts go through the INTC to the CPU's
// machine external interrupt (mcause = 0x8000000B).
// ============================================================

module soc_top #(

    parameter IMEM_FILE     = "attack_demo.mem",
    parameter UART_BAUD_DIV = 434,            // 50 MHz / 115200
    parameter GPIO_WIDTH    = 16,
    parameter LOW_POWER     = 1,              // 1 = low-power CPU (10 techniques)
    parameter CUSTOM_EXT    = 1,              // 1 = custom instructions (mac, crc16, ...)
    parameter ECC           = 1,              // 1 = SEC-DED ECC on register file + DMEM
    parameter PMP           = 1,              // 1 = memory protection (PMP)
    parameter SECURITY      = 1,              // 1 = hardware shadow stack
    parameter SAPMU         = 1               // 1 = adaptive power / reliability manager
                                              //     (off at reset: CSR mapctl.EN = 0)

) (

    input  wire                  clk,
    input  wire                  reset,       // active high

    // UART
    output wire                  uart_tx,
    input  wire                  uart_rx,

    // SPI
    output wire                  spi_sclk,
    output wire                  spi_mosi,
    input  wire                  spi_miso,
    output wire                  spi_cs_n,

    // GPIO
    output wire [GPIO_WIDTH-1:0] gpio_out,
    output wire [GPIO_WIDTH-1:0] gpio_oe,
    input  wire [GPIO_WIDTH-1:0] gpio_in,

    // Debug
    output wire [31:0]           debug_pc,
    output wire                  debug_retired,
    output wire                  debug_trap,
    output wire                  debug_sec_fault,    // return-address violation
    output wire                  bus_error

);

// ------------------------------------------------------------
// CPU <-> peripheral bus
// ------------------------------------------------------------

wire [31:0] ext_addr, ext_wdata, ext_rdata;
wire [3:0]  ext_wstrb;
wire        ext_we, ext_re, ext_ready;
wire        irq_external;

// SAPMU: GPIO safety event -> CPU, sampling period CPU -> timer
wire        safety_evt;
wire [1:0]  sapmu_mode;
wire [31:0] sapmu_period;
wire        sapmu_period_valid, sapmu_escalate;

// ------------------------------------------------------------
// CPU
// ------------------------------------------------------------

cpu_top #(

    .IMEM_FILE (IMEM_FILE),
    .LOW_POWER  (LOW_POWER),
    .CUSTOM_EXT (CUSTOM_EXT),
    .ECC        (ECC),
    .PMP        (PMP),
    .SECURITY   (SECURITY),
    .SAPMU      (SAPMU)

) cpu (

    .clk             (clk),
    .reset           (reset),

    .ext_addr        (ext_addr),
    .ext_wdata       (ext_wdata),
    .ext_wstrb       (ext_wstrb),
    .ext_we          (ext_we),
    .ext_re          (ext_re),
    .ext_rdata       (ext_rdata),
    .ext_ready       (ext_ready),

    .irq_external    (irq_external),
    .irq_timer       (1'b0),          // timer is routed through the INTC
    .irq_software    (1'b0),

    .current_pc      (debug_pc),
    .alu_result      (),
    .write_back_data (),
    .branch_taken    (),
    .trap_taken      (debug_trap),
    .instr_retired   (debug_retired),
    .sec_fault       (debug_sec_fault),

    .safety_event       (safety_evt),
    .sapmu_mode         (sapmu_mode),
    .sapmu_period       (sapmu_period),
    .sapmu_period_valid (sapmu_period_valid),
    .sapmu_escalate     (sapmu_escalate)

);

// ------------------------------------------------------------
// Peripherals
// ------------------------------------------------------------

periph_subsystem #(

    .UART_BAUD_DIV (UART_BAUD_DIV),
    .GPIO_WIDTH    (GPIO_WIDTH)

) periph (

    .clk          (clk),
    .rst_n        (!reset),

    .cpu_addr     (ext_addr),
    .cpu_wdata    (ext_wdata),
    .cpu_wstrb    (ext_wstrb),
    .cpu_we       (ext_we),
    .cpu_re       (ext_re),
    .cpu_rdata    (ext_rdata),
    .cpu_ready    (ext_ready),
    .cpu_error    (bus_error),

    .irq_external (irq_external),

    .uart_tx      (uart_tx),
    .uart_rx      (uart_rx),

    .spi_sclk     (spi_sclk),
    .spi_mosi     (spi_mosi),
    .spi_miso     (spi_miso),
    .spi_cs_n     (spi_cs_n),

    .gpio_out     (gpio_out),
    .gpio_oe      (gpio_oe),
    .gpio_in      (gpio_in),

    .safety_evt         (safety_evt),
    .sapmu_period       (sapmu_period),
    .sapmu_period_valid (sapmu_period_valid),
    .sapmu_escalate     (sapmu_escalate)

);

endmodule
