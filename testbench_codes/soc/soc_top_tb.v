`timescale 1ns / 1ps

// ============================================================
// SOC TESTBENCH  -  the complete SECURE RISC-V SoC running a program
//
// Which program runs:
//   * parameter PROGRAM below, or plusarg +IMEM=<file.mem>
//
//   "attack_demo.mem" SECURITY demo: return-address attack blocked (default)
//   "soc_demo.mem"   combined demo: UART, SPI, GPIO, TIMER, INTC
//   "hello_uart.mem" UART text output
//   "blink_gpio.mem" LED blinking on GPIO[3:0]
//   "timer_isr.mem"  timer interrupt -> ISR counter
//
// What the testbench does:
//   * UART MONITOR decodes uart_tx; every complete line is printed with its
//     simulation time as "UART>"
//   * answers the prompt "KEY?" by sending 'Z' into uart_rx
//   * SPI loopback: spi_miso = spi_mosi
//   * counts LED (GPIO[3:0]) toggles, interrupts, bus errors and
//     security violations (debug_sec_fault); the first ones are logged
//
// PASS = the program printed "PASS", never printed "FAIL",
//        LEDs only ever showed 0x0 / 0xF, and no bus error.
//
// Console output also goes to soc_top_tb_console.log (tb_report.vh).
// ============================================================

module soc_top_tb;

`include "tb_report.vh"

parameter PROGRAM   = "attack_demo.mem";
parameter BAUD_DIV  = 16;                 // fast UART for simulation
parameter CLK_NS    = 10;                 // 100 MHz
parameter TIMEOUT   = 400000;             // cycles

localparam LOG_LED  = 16;                 // LED changes logged individually
localparam LOG_IRQ  = 10;                 // interrupts logged individually
localparam LOG_SEC  = 10;                 // security faults logged individually

reg  clk = 0;
reg  reset;

wire        uart_tx;
reg         uart_rx_drv;
wire        spi_sclk, spi_mosi, spi_cs_n;
wire [15:0] gpio_out, gpio_oe;
wire [31:0] debug_pc;
wire        debug_retired, debug_trap, debug_sec_fault, bus_error;

soc_top #(

    .IMEM_FILE     (PROGRAM),
    .UART_BAUD_DIV (BAUD_DIV)

) dut (

    .clk           (clk),
    .reset         (reset),
    .uart_tx       (uart_tx),
    .uart_rx       (uart_rx_drv),
    .spi_sclk      (spi_sclk),
    .spi_mosi      (spi_mosi),
    .spi_miso      (spi_mosi),            // loopback
    .spi_cs_n      (spi_cs_n),
    .gpio_out      (gpio_out),
    .gpio_oe       (gpio_oe),
    .gpio_in       (16'h0000),
    .debug_pc      (debug_pc),
    .debug_retired (debug_retired),
    .debug_trap    (debug_trap),
    .debug_sec_fault (debug_sec_fault),
    .bus_error     (bus_error)

);

always #(CLK_NS/2) clk = ~clk;

// ============================================================
// UART MONITOR  ->  line-buffered console + last 8 characters
// ============================================================

localparam BIT_NS = BAUD_DIV * CLK_NS;

reg [63:0]    last8 = 0;                  // last 8 received characters
reg [7:0]     ch;
integer       n_chars = 0;
reg           saw_pass = 0, saw_fail = 0, key_sent = 0;
integer       b;
reg [8*120-1:0] uline = 0;                // current console line
integer       ulen = 0;
integer       n_lines = 0;

task uart_flush;
    begin
        if (uline != 0) $fdisplay(tb_out, "  [%t] UART> %0s", $time, uline);   // blank lines are not shown
        n_lines = n_lines + 1;
        uline   = 0;
        ulen    = 0;
    end
endtask

always begin
    @(negedge uart_tx);
    #(BIT_NS / 2);
    for (b = 0; b < 8; b = b + 1) begin
        #(BIT_NS);
        ch[b] = uart_tx;
    end
    #(BIT_NS);
    n_chars = n_chars + 1;
    last8   = {last8[55:0], ch};
    if (ch == 8'h0A)            uart_flush;
    else if (ch != 8'h0D) begin
        uline = {uline[8*119-1:0], ch};
        ulen  = ulen + 1;
        if (ulen >= 120) uart_flush;
    end
    if (last8[39:0] == "PASS\n") saw_pass = 1;
    if (last8[31:0] == "FAIL")   saw_fail = 1;
    if (last8[31:0] == "KEY?" && !key_sent) begin
        key_sent = 1;
        -> send_key;                      // separate process: monitor keeps listening
    end
end

event send_key;
always @(send_key) begin
    if (ulen > 0) uart_flush;             // show the prompt before the answer
    tb_event("UART", "prompt KEY? seen - testbench sends 'Z' (0x5A) into uart_rx");
    uart_send("Z");
end

task uart_send;                            // drive one 8N1 frame into uart_rx
    input [7:0] data;
    integer i;
    begin
        #(5 * BIT_NS);
        uart_rx_drv = 1'b0; #(BIT_NS);
        for (i = 0; i < 8; i = i + 1) begin
            uart_rx_drv = data[i]; #(BIT_NS);
        end
        uart_rx_drv = 1'b1; #(BIT_NS);
    end
endtask

// ============================================================
// GPIO / interrupt / bus monitors
// ============================================================

integer led_toggles = 0, bad_led = 0, interrupts = 0, bus_errors = 0, sec_faults = 0;
reg [3:0] led_prev = 0;
reg [8*160-1:0] msg;

always @(posedge clk) begin
    if (!reset) begin
        if (gpio_out[3:0] != led_prev) begin
            led_toggles = led_toggles + 1;
            if (gpio_out[3:0] != 4'h0 && gpio_out[3:0] != 4'hF) begin
                bad_led = bad_led + 1;
                $sformat(msg, "LED pattern 0x%h is neither 0x0 nor 0xF", gpio_out[3:0]);
                tb_event("ERROR", msg);
            end
            else if (led_toggles <= LOG_LED) begin
                $sformat(msg, "LED[3:0] 0x%h -> 0x%h (change %0d)%0s", led_prev, gpio_out[3:0],
                         led_toggles, (led_toggles == LOG_LED) ? " - further changes only counted" : "");
                tb_event("GPIO", msg);
            end
            led_prev = gpio_out[3:0];
        end
        if (debug_trap && dut.cpu.core_inst.datapath_inst.csr_inst.interrupt_taken) begin
            interrupts = interrupts + 1;
            if (interrupts <= LOG_IRQ) begin
                $sformat(msg, "interrupt taken at PC=0x%h (mcause 0x%h)%0s", debug_pc,
                         dut.cpu.core_inst.datapath_inst.csr_inst.mcause,
                         (interrupts == LOG_IRQ) ? " - further interrupts only counted" : "");
                tb_event("IRQ", msg);
            end
        end
        if (bus_error) begin
            bus_errors = bus_errors + 1;
            if (bus_errors <= LOG_SEC) begin
                $sformat(msg, "bus error, PC=0x%h", debug_pc);
                tb_event("ERROR", msg);
            end
        end
        if (debug_sec_fault && (debug_retired || debug_trap)) begin
            sec_faults = sec_faults + 1;
            if (sec_faults <= LOG_SEC) begin
                $sformat(msg, "security violation detected at PC=0x%h (shadow stack / PMP) - trapped", debug_pc);
                tb_event("SECURE", msg);
            end
        end
    end
end

// ============================================================
// MAIN
// ============================================================

integer      cycles = 0;
reg [1023:0] program_name;
reg [8*200-1:0] pdesc;

initial begin

    uart_rx_drv = 1'b1;

    tb_begin("soc_top_tb", "soc_top",
             "the complete secure RV32I SoC (CPU + shadow stack + APB UART/SPI/GPIO/TIMER/INTC) runs a self-checking program; UART is decoded, KEY? is answered, SPI is looped back");
    tb_watchdog((TIMEOUT + 2000) * CLK_NS);
    if ($value$plusargs("IMEM=%s", program_name))
        $fdisplay(tb_out, " program   : %0s", program_name);
    else
        $fdisplay(tb_out, " program   : %0s", PROGRAM);
    $fdisplay(tb_out, " options   : UART divider %0d (%0d ns per bit), timeout %0d cycles", BAUD_DIV, BIT_NS, TIMEOUT);

    tb_section("WHAT THIS TESTBENCH DOES, STEP BY STEP");
    tb_story("Resets the complete SoC for 5 clock cycles, then lets the CPU run the program above (default: the shadow-stack attack demo).");
    tb_story("Decodes every character the program sends on the UART pin and shows it here as 'UART> ...' with its time.");
    tb_story("When the program asks 'KEY?', the testbench types the key 'Z' into the UART receive pin.");
    tb_story("Watches the LEDs, interrupts, bus errors and shadow-stack / PMP violations and prints each one as a time-stamped '>>' event.");
    tb_story("At the end it checks: PASS was printed, FAIL never, LEDs only 0x0 / 0xF, no bus error. Then it prints run statistics and the verdict.");

    $sformat(pdesc, "reset for 5 cycles, then the program runs until it prints PASS or FAIL (max %0d cycles)", TIMEOUT);
    tb_test("Program run on the SoC", pdesc,
            "UART prints PASS (never FAIL), LEDs only 0x0 / 0xF, no bus error");

    reset = 1'b1;
    tb_event("RESET", "reset asserted");
    repeat (5) @(posedge clk);
    #1 reset = 1'b0;
    tb_event("RESET", "reset released - the CPU starts at the reset vector");

    while (!saw_pass && !saw_fail && cycles < TIMEOUT) begin
        @(posedge clk);
        cycles = cycles + 1;
    end
    repeat (20) @(posedge clk);
    if (ulen > 0) uart_flush;

    if (cycles >= TIMEOUT) tb_event("TIMEOUT", "program did not print PASS or FAIL in time");

    tb_check(saw_pass,         "program printed PASS on the UART");
    tb_check(!saw_fail,        "program never printed FAIL");
    tb_check_eq("LED changes with a pattern other than 0x0 / 0xF", bad_led, 0);
    tb_check_eq("bus errors", bus_errors, 0);

    tb_section("Run statistics");
    $fdisplay(tb_out, "  cycles            : %0d", cycles);
    $fdisplay(tb_out, "  instructions      : %0d", dut.cpu.core_inst.datapath_inst.csr_inst.minstret);
    $fdisplay(tb_out, "  interrupts taken  : %0d", interrupts);
    $fdisplay(tb_out, "  LED toggles       : %0d", led_toggles);
    $fdisplay(tb_out, "  UART chars        : %0d  (%0d lines)", n_chars, n_lines);
    $fdisplay(tb_out, "  bus errors        : %0d", bus_errors);
    $fdisplay(tb_out, "  security faults   : %0d", sec_faults);

    tb_finish;

end

endmodule
