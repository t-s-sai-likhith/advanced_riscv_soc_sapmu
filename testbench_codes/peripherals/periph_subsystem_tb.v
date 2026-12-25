`timescale 1ns / 1ps
`include "periph_defines.vh"

// ============================================================
// INTEGRATION TEST: periph_subsystem
//   CPU-style bus -> apb_bus -> UART / SPI / GPIO / TIMER / INTC
//
// External loopbacks in the testbench:
//   uart_tx  -> uart_rx
//   spi_mosi -> spi_miso
//   gpio_out[7:0] -> gpio_in[15:8]
//
// Uses the full memory map (0x4000_x000) and checks the whole
// interrupt path: peripheral -> INTC -> irq_external, with the
// ISR-style sequence  read IVR -> clear source -> irq drops.
// ============================================================

module periph_subsystem_tb;

localparam CLK_NS = 10;

reg         clk = 0;
reg         rst_n;

reg  [31:0] cpu_addr, cpu_wdata;
reg  [3:0]  cpu_wstrb;
reg         cpu_we, cpu_re;
wire [31:0] cpu_rdata;
wire        cpu_ready, cpu_error;
wire        irq_external;

wire        uart_tx;
wire        spi_sclk, spi_mosi, spi_cs_n;
wire [15:0] gpio_out, gpio_oe;
wire [15:0] gpio_in = {gpio_out[7:0], 8'h00};

periph_subsystem #(.UART_BAUD_DIV(16), .GPIO_WIDTH(16)) dut (
    .clk(clk), .rst_n(rst_n),
    .cpu_addr(cpu_addr), .cpu_wdata(cpu_wdata), .cpu_wstrb(cpu_wstrb),
    .cpu_we(cpu_we), .cpu_re(cpu_re),
    .cpu_rdata(cpu_rdata), .cpu_ready(cpu_ready), .cpu_error(cpu_error),
    .irq_external(irq_external),
    .uart_tx(uart_tx), .uart_rx(uart_tx),
    .spi_sclk(spi_sclk), .spi_mosi(spi_mosi), .spi_miso(spi_mosi), .spi_cs_n(spi_cs_n),
    .gpio_out(gpio_out), .gpio_oe(gpio_oe), .gpio_in(gpio_in),
    .safety_evt(),                                                       // SAPMU not used
    .sapmu_period(32'b0), .sapmu_period_valid(1'b0), .sapmu_escalate(1'b0)
);

always #(CLK_NS/2) clk = ~clk;

// readable name of a peripheral register address
function [8*12-1:0] addr_name;
    input [31:0] a;
    begin
        case (a[15:12])
            4'h0: case (a[11:0])
                      `UART_TX_DATA: addr_name = "UART.TX_DATA"; `UART_RX_DATA: addr_name = "UART.RX_DATA";
                      `UART_STATUS:  addr_name = "UART.STATUS "; `UART_CTRL:    addr_name = "UART.CTRL   ";
                      default:       addr_name = "UART.?      ";
                  endcase
            4'h1: case (a[11:0])
                      `SPI_TX_DATA: addr_name = "SPI.TX_DATA "; `SPI_RX_DATA: addr_name = "SPI.RX_DATA ";
                      `SPI_CTRL:    addr_name = "SPI.CTRL    "; `SPI_STATUS:  addr_name = "SPI.STATUS  ";
                      default:      addr_name = "SPI.?       ";
                  endcase
            4'h2: case (a[11:0])
                      `GPIO_DIR: addr_name = "GPIO.DIR    "; `GPIO_OUT: addr_name = "GPIO.OUT    ";
                      `GPIO_IN:  addr_name = "GPIO.IN     "; `GPIO_IE:  addr_name = "GPIO.IE     ";
                      `GPIO_IP:  addr_name = "GPIO.IP     "; default:   addr_name = "GPIO.?      ";
                  endcase
            4'h3: case (a[11:0])
                      `TIMER_LOAD: addr_name = "TIMER.LOAD  "; `TIMER_CTRL:   addr_name = "TIMER.CTRL  ";
                      `TIMER_STATUS: addr_name = "TIMER.STATUS"; default:     addr_name = "TIMER.?     ";
                  endcase
            4'h4: case (a[11:0])
                      `INTC_IER: addr_name = "INTC.IER    "; `INTC_IPR: addr_name = "INTC.IPR    ";
                      `INTC_IVR: addr_name = "INTC.IVR    "; default:   addr_name = "INTC.?      ";
                  endcase
            default: addr_name = "(UNMAPPED)  ";
        endcase
    end
endfunction

`include "cpu_bus_bfm.vh"

// ---- console monitors ----
always @(rst_n) tb_event("RESET", !rst_n ? "rst_n = 0" : "rst_n = 1 (reset released)");
always @(irq_external) if (rst_n)
    $fdisplay(tb_out, "  [%t] >> IRQ : irq_external = %b%0s", $time, irq_external,
              irq_external ? "  (INTC requests an interrupt from the CPU)" : "  (all enabled sources handled)");
always @(gpio_out) if (rst_n) $fdisplay(tb_out, "  [%t] pins  : gpio_out = %b (pins 0-7 loop back to pins 8-15)", $time, gpio_out);

task poll;              // wait until (reg & mask) == value
    input [31:0] addr, mask, value;
    reg   [31:0] v;
    integer      n;
    reg          bv;
    begin
        n = 0;
        bv = bus_verbose; bus_verbose = 1'b0;
        cpu_read(addr, v);
        while ((v & mask) !== value && n < 5000) begin
            cpu_read(addr, v);
            n = n + 1;
        end
        bus_verbose = bv;
        if (n >= 5000) tb_fail_msg("poll timeout");
        else $fdisplay(tb_out, "  [%t] polled %s until (value & 0x%0h) = 0x%0h: %0d reads", $time, addr_name(addr), mask, value, n + 1);
    end
endtask

task wait_irq;
    integer n;
    begin
        n = 0;
        while (irq_external !== 1'b1 && n < 5000) begin
            @(posedge clk); n = n + 1;
        end
        #1;
        $fdisplay(tb_out, "  [%t] waited %0d cycles for irq_external", $time, n);
    end
endtask

localparam UART  = `UART_BASE;
localparam SPI   = `SPI_BASE;
localparam GPIO  = `GPIO_BASE;
localparam TIMER = `TIMER_BASE;
localparam INTC  = `INTC_BASE;

reg [31:0] r;

initial begin
    tb_begin("periph_subsystem_tb", "periph_subsystem (apb_bus + UART + SPI + GPIO + TIMER + INTC)",
             "the complete peripheral subsystem through the full memory map with external loopbacks (UART TX->RX, SPI MOSI->MISO, GPIO 7:0 -> 15:8): bus timing, unmapped address, data through each peripheral, and every interrupt path peripheral -> INTC -> irq_external with priority");
    tb_watchdog(3000000);
    cpu_addr = 0; cpu_wdata = 0; cpu_wstrb = 0; cpu_we = 0; cpu_re = 0;
    rst_n = 0; #45 rst_n = 1;
    @(posedge clk); #1;

    // --------------------------------------------------------
    tb_test("Bus timing and unmapped address",
            "read GPIO.DIR, read 0x40007000",
            "APB access in 2 cycles; the unmapped address returns an error");
    cpu_read(GPIO + `GPIO_DIR, r);
    check(last_cycles, 2, "APB access = 2 cycles");
    cpu_read(32'h4000_7000, r);
    check(last_error, 1, "unmapped address -> error");

    // --------------------------------------------------------
    tb_test("UART loopback",
            "send \"OK\" (TX is wired to RX)",
            "'O' and 'K' are received");
    cpu_write(UART + `UART_TX_DATA, "O");
    cpu_write(UART + `UART_TX_DATA, "K");
    poll(UART + `UART_STATUS, 32'h4, 32'h4);
    cpu_read(UART + `UART_RX_DATA, r); check(r, "O", "UART byte 1");
    poll(UART + `UART_STATUS, 32'h4, 32'h4);
    cpu_read(UART + `UART_RX_DATA, r); check(r, "K", "UART byte 2");

    // --------------------------------------------------------
    tb_test("SPI loopback",
            "send 0x3C (MOSI wired to MISO)",
            "RX_DATA = 0x3C");
    cpu_write(SPI + `SPI_TX_DATA, 8'h3C);
    poll(SPI + `SPI_STATUS, 32'h1, 32'h0);
    cpu_read(SPI + `SPI_RX_DATA, r); check(r, 8'h3C, "SPI RX");

    // --------------------------------------------------------
    tb_test("GPIO loopback",
            "pins 0-7 outputs with 0x55, wired to pins 8-15",
            "IN = 0x5555");
    cpu_write(GPIO + `GPIO_DIR, 32'h00FF);
    cpu_write(GPIO + `GPIO_OUT, 32'h0055);
    repeat (4) @(posedge clk); #1;
    cpu_read(GPIO + `GPIO_IN, r); check(r, 32'h5555, "GPIO IN");

    // --------------------------------------------------------
    tb_test("TIMER -> INTC -> irq_external",
            "INTC enables the timer source; timer LOAD 20, enable + irq",
            "irq_external rises, IVR names the timer, clearing the timer status drops the irq");
    cpu_write(INTC + `INTC_IER, 1 << `IRQ_SRC_TIMER);
    cpu_write(TIMER + `TIMER_LOAD, 20);
    cpu_write(TIMER + `TIMER_CTRL, 32'h5);                 // enable + irq_en
    check(irq_external, 0, "no irq yet");
    wait_irq;
    check(irq_external, 1, "irq_external from timer");
    cpu_read(INTC + `INTC_IVR, r);   check(r, 32'h8000_0000 | `IRQ_SRC_TIMER, "IVR = timer");
    cpu_write(TIMER + `TIMER_STATUS, 1);                   // ISR clears the source
    #1 check(irq_external, 0, "irq_external cleared");

    // --------------------------------------------------------
    tb_test("UART RX -> INTC",
            "UART RX interrupt enabled, byte 0x77 sent through the loopback",
            "IVR names the UART; reading RX_DATA in the 'ISR' drops the irq");
    cpu_write(INTC + `INTC_IER, 1 << `IRQ_SRC_UART);
    cpu_write(UART + `UART_CTRL, 32'h3 | (1 << `UART_CTRL_RX_IE));
    cpu_write(UART + `UART_TX_DATA, 8'h77);
    wait_irq;
    cpu_read(INTC + `INTC_IVR, r);   check(r, 32'h8000_0000 | `IRQ_SRC_UART, "IVR = uart");
    cpu_read(UART + `UART_RX_DATA, r); check(r, 8'h77, "byte read in ISR");
    #1 check(irq_external, 0, "irq_external cleared by reading RX");

    // --------------------------------------------------------
    tb_test("GPIO edge -> INTC",
            "GPIO pin 8 rising-edge interrupt; output pin 0 toggled 0 -> 1 (wired to pin 8)",
            "IVR names the GPIO; W1C of IP[8] drops the irq");
    cpu_write(INTC + `INTC_IER, 1 << `IRQ_SRC_GPIO);
    cpu_write(GPIO + `GPIO_IP, 32'hFFFF);
    cpu_write(GPIO + `GPIO_IE, 32'h0100);                  // pin 8 rising
    cpu_write(GPIO + `GPIO_OUT, 32'h0054);                 // pin 0 -> 0
    cpu_write(GPIO + `GPIO_OUT, 32'h0055);                 // pin 0 -> 1 => pin 8 rises
    wait_irq;
    cpu_read(INTC + `INTC_IVR, r);   check(r, 32'h8000_0000 | `IRQ_SRC_GPIO, "IVR = gpio");
    cpu_write(GPIO + `GPIO_IP, 32'h0100);
    #1 check(irq_external, 0, "irq_external cleared by GPIO W1C");

    // --------------------------------------------------------
    tb_test("SPI done -> INTC, priority timer over SPI",
            "SPI done interrupt pending, then a timer interrupt as well",
            "both pending; IVR = timer first (higher priority), then SPI; all cleared at the end");
    cpu_write(INTC + `INTC_IER, (1 << `IRQ_SRC_TIMER) | (1 << `IRQ_SRC_SPI));
    cpu_write(SPI + `SPI_CTRL, 32'h0410 | (1 << `SPI_CTRL_IE));
    cpu_write(SPI + `SPI_TX_DATA, 8'hA1);
    wait_irq;
    cpu_read(INTC + `INTC_IVR, r);   check(r, 32'h8000_0000 | `IRQ_SRC_SPI, "IVR = spi");
    cpu_write(TIMER + `TIMER_LOAD, 3);
    cpu_write(TIMER + `TIMER_CTRL, 32'h5);
    repeat (10) @(posedge clk); #1;
    cpu_read(INTC + `INTC_IPR, r);
    check(r & 32'h5, 32'h5, "timer and spi both pending");
    cpu_read(INTC + `INTC_IVR, r);   check(r, 32'h8000_0000 | `IRQ_SRC_TIMER, "IVR = timer (priority)");
    cpu_write(TIMER + `TIMER_STATUS, 1);
    cpu_read(INTC + `INTC_IVR, r);   check(r, 32'h8000_0000 | `IRQ_SRC_SPI, "then spi");
    cpu_write(SPI + `SPI_STATUS, 32'h2);
    #1 check(irq_external, 0, "all handled");

    finish_test;
end

endmodule
