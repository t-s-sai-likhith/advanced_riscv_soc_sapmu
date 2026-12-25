`timescale 1ns / 1ps

// ============================================================
// SYSTEM TESTBENCH - cpu_top running a program
//
// Which program runs:
//   * parameter PROGRAM below (default test_rv32i.mem), or
//   * plusarg   +IMEM=<file.mem>  (overrides PROGRAM)
//
// Other plusargs:
//   +TRACE             print every retired instruction
//   +TIMEOUT=<cycles>  default 20000
//   +LOG=<file>        commit log for the golden-model comparison
//
// A small "test device" sits on the external bus at 0x4000_F000
// and answers every access after WAIT_STATES extra cycles, so
// the core's stall logic is exercised (like a slow APB slave):
//
//   +0x00 TOHOST   write 1 -> PASS, (n<<1)|1 -> FAIL test n
//   +0x04 CONSOLE  write a character -> printed here
//   +0x08 IRQ_EXT  drives irq_external
//   +0x0C TIMER    N -> irq_timer rises after N cycles, 0 -> off
//   +0x10 SCRATCH  read / write register
//   +0x14 MSIP     drives irq_software
//   +0x1C SAFETY   SAPMU safety_event input (write only):
//                  N = 0 / 1 -> level now; N >= 2 -> rises (N >> 1) cycles later
//
// Console / log file (cpu_top_tb_console.log): header, every line the
// program prints ("PROGRAM>"), key events (traps with their cause names,
// interrupt / safety lines driven by the test device, sleep / wake of the
// core, TOHOST), statistics and the register file at the end.
// ============================================================

module cpu_top_tb;

`include "tb_report.vh"

// ------------------------------------------------------------
// Change this to run another program:
//   "test_rv32i.mem"  - 68 self-checking tests (default)
//   "sensor_avg.mem"  - IoT temperature-average demo
// ------------------------------------------------------------
parameter PROGRAM     = "test_rv32i.mem";
parameter WAIT_STATES = 2;
parameter LOW_POWER   = 1;          // 0 = baseline CPU, 1 = low-power CPU
parameter CUSTOM_EXT  = 1;          // 1 = custom instructions
parameter ECC         = 1;          // 1 = SEC-DED ECC
parameter PMP         = 1;          // 1 = memory protection
parameter SAPMU       = 1;          // 1 = adaptive power / reliability manager present

reg clk;
reg reset;

// ------------------------------------------------------------
// DUT
// ------------------------------------------------------------

wire [31:0] ext_addr;
wire [31:0] ext_wdata;
wire [3:0]  ext_wstrb;
wire        ext_we;
wire        ext_re;
reg  [31:0] ext_rdata;
wire        ext_ready;

reg         irq_external;
reg         irq_timer;
reg         irq_software;
reg         safety_event;

wire [31:0] current_pc;
wire [31:0] alu_result;
wire [31:0] write_back_data;
wire        branch_taken;
wire        trap_taken;
wire        instr_retired;

cpu_top #(

    .IMEM_FILE (PROGRAM),
    .LOW_POWER  (LOW_POWER),
    .CUSTOM_EXT (CUSTOM_EXT),
    .ECC        (ECC),
    .PMP        (PMP),
    .SAPMU      (SAPMU)

) dut (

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
    .irq_timer       (irq_timer),
    .irq_software    (irq_software),

    .current_pc      (current_pc),
    .alu_result      (alu_result),
    .write_back_data (write_back_data),
    .branch_taken    (branch_taken),
    .trap_taken      (trap_taken),
    .instr_retired   (instr_retired),

    .safety_event    (safety_event)          // SAPMU safety input (test device +0x1C)

);

// ------------------------------------------------------------
// CLOCK: 100 MHz
// ------------------------------------------------------------

initial clk = 1'b0;
always #5 clk = ~clk;


// ============================================================
// TEST DEVICE
// ============================================================

reg  [3:0]  wait_cnt;
reg  [31:0] scratch;
reg  [31:0] timer_cnt;
reg         timer_armed;
reg  [31:0] safety_cnt;

wire        access = ext_we || ext_re;

// APB-like slave: address, direction, write data and strobes are taken
// in the FIRST cycle of an access and must stay stable until ready
// (a change is reported as a bus protocol error)
wire        first  = access && (wait_cnt == 0);
reg  [31:0] acc_addr, acc_wdata;
reg  [3:0]  acc_wstrb;
reg         acc_we;
reg         bus_error;

wire [31:0] dev_addr  = first ? ext_addr  : acc_addr;
wire [31:0] dev_wdata = first ? ext_wdata : acc_wdata;
wire [3:0]  dev_wstrb = first ? ext_wstrb : acc_wstrb;
wire [7:0]  offset    = dev_addr[7:0];

assign ext_ready = access && (wait_cnt == WAIT_STATES);

integer     cycles;
integer     log_fd;                 // commit log (+LOG)
reg         done;
reg  [31:0] tohost_value;

// program console: characters are collected into lines and printed
// as complete, time-stamped lines (so events never split a line)
reg [8*240-1:0] con_line;
integer         con_len = 0;
integer         con_lines = 0;

task con_flush;
    begin
        $fdisplay(tb_out, "  [%t] PROGRAM> %0s", $time, con_line);
        con_line  = 0;
        con_len   = 0;
        con_lines = con_lines + 1;
    end
endtask

always @(*) begin

    case (offset)
        8'h08:   ext_rdata = {31'b0, irq_external};
        8'h10:   ext_rdata = scratch;
        8'h14:   ext_rdata = {31'b0, irq_software};
        default: ext_rdata = 32'b0;
    endcase

end

always @(posedge clk) begin

    if (reset) begin

        wait_cnt     <= 0;
        scratch      <= 0;
        timer_cnt    <= 0;
        timer_armed  <= 0;
        irq_external <= 0;
        irq_timer    <= 0;
        irq_software <= 0;
        safety_event <= 0;
        safety_cnt   <= 0;
        bus_error    <= 0;

    end

    else begin

        // Access start: capture the request
        if (first) begin
            acc_addr  <= ext_addr;
            acc_wdata <= ext_wdata;
            acc_wstrb <= ext_wstrb;
            acc_we    <= ext_we;
        end
        else if (access && (ext_addr !== acc_addr || ext_we !== acc_we ||
                            (ext_we && (ext_wdata !== acc_wdata || ext_wstrb !== acc_wstrb)))) begin
            bus_error <= 1'b1;
            $fdisplay(tb_out, "  [%t] >> ERROR : cycle %0d BUS PROTOCOL ERROR: request changed during an access (addr %08h -> %08h)",
                      $time, cycles, acc_addr, ext_addr);
            if (log_fd != 0)
                $fdisplay(log_fd, "E bus protocol error");
        end

        // Wait-state counter
        if (access && !ext_ready)
            wait_cnt <= wait_cnt + 1;
        else
            wait_cnt <= 0;

        // Timer countdown
        if (timer_armed) begin
            if (timer_cnt <= 1) begin
                irq_timer   <= 1'b1;
                timer_armed <= 1'b0;
            end
            else
                timer_cnt <= timer_cnt - 1;
        end

        // Delayed safety event
        if (safety_cnt != 0) begin
            if (safety_cnt == 1)
                safety_event <= 1'b1;
            safety_cnt <= safety_cnt - 1;
        end

        // Register write, performed once on the ready cycle
        if (ext_we && ext_ready) begin

            case (offset)

                8'h00: begin
                    tohost_value <= dev_wdata;
                    done         <= 1'b1;
                end

                8'h04: begin                                   // console character
                    if (dev_wdata[7:0] == 8'h0A) con_flush;
                    else if (dev_wdata[7:0] != 8'h0D && con_len < 240) begin
                        con_line = {con_line[8*239-1:0], dev_wdata[7:0]};
                        con_len  = con_len + 1;
                    end
                end

                8'h08: irq_external <= dev_wdata[0];

                8'h0C: begin
                    irq_timer   <= 1'b0;
                    timer_cnt   <= dev_wdata;
                    timer_armed <= (dev_wdata != 0);
                end

                8'h10: begin
                    if (dev_wstrb[0]) scratch[7:0]   <= dev_wdata[7:0];
                    if (dev_wstrb[1]) scratch[15:8]  <= dev_wdata[15:8];
                    if (dev_wstrb[2]) scratch[23:16] <= dev_wdata[23:16];
                    if (dev_wstrb[3]) scratch[31:24] <= dev_wdata[31:24];
                end

                8'h14: irq_software <= dev_wdata[0];

                8'h1C: begin
                    if (dev_wdata[31:1] == 0) begin
                        safety_event <= dev_wdata[0];
                        safety_cnt   <= 0;
                    end
                    else
                        safety_cnt   <= dev_wdata >> 1;
                end

                default: ;

            endcase

        end

    end

end


// ============================================================
// KEY EVENTS (always on; long runs are limited, totals counted)
// ============================================================

function [8*34-1:0] cause_name;
    input [31:0] c;
    begin
        if (c[31])
            case (c[4:0])
                5'd3:    cause_name = "machine software interrupt";
                5'd7:    cause_name = "machine timer interrupt";
                5'd11:   cause_name = "machine external interrupt";
                default: cause_name = "interrupt (other)";
            endcase
        else
            case (c[4:0])
                5'd0:    cause_name = "instruction address misaligned";
                5'd1:    cause_name = "instruction access fault (PMP)";
                5'd2:    cause_name = "illegal instruction";
                5'd3:    cause_name = "breakpoint (EBREAK)";
                5'd4:    cause_name = "load address misaligned";
                5'd5:    cause_name = "load access fault (PMP)";
                5'd6:    cause_name = "store address misaligned";
                5'd7:    cause_name = "store access fault (PMP)";
                5'd11:   cause_name = "environment call (ECALL)";
                5'd24:   cause_name = "SECURITY: shadow-stack violation";
                5'd25:   cause_name = "ECC: uncorrectable register error";
                5'd26:   cause_name = "ECC: uncorrectable memory error";
                default: cause_name = "exception (other)";
            endcase
    end
endfunction

integer n_traps = 0, n_irqs = 0, n_sec = 0, n_sleep = 0;
localparam MAX_EV = 40;              // events printed in full; the rest are counted

wire        irq_now    = dut.core_inst.datapath_inst.csr_inst.interrupt_taken;
wire [31:0] trap_cause = irq_now ? {1'b1, 26'b0, dut.core_inst.datapath_inst.csr_inst.irq_cause}
                                 : {27'b0, dut.core_inst.datapath_inst.exc_cause};
wire [31:0] trap_tval  = irq_now ? 32'b0 : dut.core_inst.datapath_inst.exc_tval;

always @(reset)
    tb_event("RESET", reset ? "reset asserted" : "reset released - the program starts at PC 0x00000000");

always @(posedge clk) begin
    if (!reset && dut.core_en && trap_taken) begin
        n_traps = n_traps + 1;
        if (irq_now) n_irqs = n_irqs + 1;
        if (!irq_now && trap_cause == 24) n_sec = n_sec + 1;
        if (n_traps <= MAX_EV)
            $fdisplay(tb_out, "  [%t] >> TRAP  : %0s at PC=0x%08h (mcause 0x%08h, mtval 0x%08h) -> handler 0x%08h",
                      $time, cause_name(trap_cause), current_pc, trap_cause, trap_tval,
                      dut.core_inst.datapath_inst.next_pc);
        else if (n_traps == MAX_EV + 1)
            $fdisplay(tb_out, "  [%t] >> TRAP  : ... more traps are counted silently (total printed at the end)", $time);
    end
end

reg ev_ext = 0, ev_tim = 0, ev_sw = 0, ev_saf = 0;
always @(posedge clk) begin
    if (!reset) begin
        if (irq_external !== ev_ext && n_traps <= MAX_EV)
            $fdisplay(tb_out, "  [%t] >> IRQ   : test device drives irq_external = %b", $time, irq_external);
        if (irq_timer !== ev_tim && n_traps <= MAX_EV)
            $fdisplay(tb_out, "  [%t] >> IRQ   : test device timer drives irq_timer = %b", $time, irq_timer);
        if (irq_software !== ev_sw && n_traps <= MAX_EV)
            $fdisplay(tb_out, "  [%t] >> IRQ   : test device drives irq_software = %b", $time, irq_software);
        if (safety_event !== ev_saf)
            $fdisplay(tb_out, "  [%t] >> SAFETY: safety_event input = %b (SAPMU safety source)", $time, safety_event);
    end
    ev_ext <= irq_external; ev_tim <= irq_timer; ev_sw <= irq_software; ev_saf <= safety_event;
end

reg was_sleeping_ev = 1'b0;
always @(posedge clk) begin
    if (!reset && dut.sleeping != was_sleeping_ev) begin
        if (dut.sleeping) n_sleep = n_sleep + 1;
        if (n_sleep <= 10)
            $fdisplay(tb_out, "  [%t] >> POWER : core %0s", $time,
                      dut.sleeping ? "ASLEEP (WFI, core clock stopped)" : "WOKE UP");
        else if (n_sleep == 11 && dut.sleeping)
            $fdisplay(tb_out, "  [%t] >> POWER : ... further sleep / wake events are counted silently", $time);
    end
    was_sleeping_ev <= dut.sleeping;
end

always @(posedge done)
    $fdisplay(tb_out, "  [%t] >> TOHOST: program wrote 0x%08h (%0s)", $time, tohost_value,
              (tohost_value == 1) ? "PASS code" : "FAIL code");


// ============================================================
// INSTRUCTION TRACE (+TRACE)
// ============================================================

reg trace_on;

wire [31:0] instr       = dut.core_inst.imem_rdata;
wire [4:0]  rd          = instr[11:7];
wire        rf_write    = dut.core_inst.reg_write_en;

always @(posedge clk) begin

    if (!reset && trace_on && dut.core_en) begin      // core clock edges only

        if (trap_taken)
            $fdisplay(tb_out, "[%6d] PC=%08h  %08h  ** TRAP -> %08h (mcause will be %0s)",
                     cycles, current_pc, instr,
                     dut.core_inst.datapath_inst.next_pc,
                     dut.core_inst.datapath_inst.csr_inst.interrupt_taken ?
                         "interrupt" : "exception");

        else if (instr_retired) begin
            if (rf_write && rd != 0)
                $fdisplay(tb_out, "[%6d] PC=%08h  %08h  x%0d <= %08h",
                         cycles, current_pc, instr, rd, write_back_data);
            else
                $fdisplay(tb_out, "[%6d] PC=%08h  %08h", cycles, current_pc, instr);
        end

    end

end


// ============================================================
// COMMIT LOG (+LOG=<file>)  -  compared against the golden model
// (tools/rv32_iss.py) by scripts/random_test.py. Same format:
//   I <pc> <instr> [x<rd>=<value>] [S <addr> <wdata> <wstrb>]
//   T <pc> <mcause> <mtval>
// (unchanged: the console report above never writes to this file)
// ============================================================

reg [1023:0] log_name;

initial begin
    log_fd = 0;
    if ($value$plusargs("LOG=%s", log_name))
        log_fd = $fopen(log_name, "w");
end

always @(posedge clk) begin

    if (!reset && log_fd != 0 && dut.core_en) begin   // core clock edges only

        if (trap_taken)
            $fdisplay(log_fd, "T %08h %08h %08h", current_pc, trap_cause, trap_tval);

        else if (instr_retired) begin
            $fwrite(log_fd, "I %08h %08h", current_pc, instr);
            if (rf_write && rd != 0)
                $fwrite(log_fd, " x%0d=%08h", rd, write_back_data);
            if (dut.dbus_we)
                $fwrite(log_fd, " S %08h %08h %0h", dut.dbus_addr, dut.dbus_wdata, dut.dbus_wstrb);
            $fwrite(log_fd, "\n");
        end

    end

end


// ============================================================
// MAIN
// ============================================================

integer      timeout;
integer      i;
reg [1023:0] program_name;
reg [8*300-1:0] purpose;

initial begin

    if (!$value$plusargs("TIMEOUT=%d", timeout))
        timeout = 20000;

    trace_on = $test$plusargs("TRACE");

    done         = 1'b0;
    tohost_value = 32'b0;
    cycles       = 0;
    con_line     = 0;

    if (!$value$plusargs("IMEM=%s", program_name))
        program_name = PROGRAM;
    $sformat(purpose, "the complete CPU (cpu_top: LOW_POWER=%0d CUSTOM_EXT=%0d ECC=%0d PMP=%0d SAPMU=%0d) runs a self-checking program; a test device with %0d bus wait states provides TOHOST, a console, interrupts, a timer and the safety input",
             LOW_POWER, CUSTOM_EXT, ECC, PMP, SAPMU, WAIT_STATES);
    tb_begin("cpu_top_tb", "cpu_top", purpose);
    tb_watchdog((timeout + 100) * 10 + 1000);
    $fdisplay(tb_out, " program   : %0s", program_name);
    $fdisplay(tb_out, " options   : timeout %0d cycles, trace %0s, commit log %0s", timeout,
              trace_on ? "ON" : "off", (log_fd != 0) ? "ON" : "off");

    tb_test("Program run",
            "reset for 3 cycles, then the program runs until it writes TOHOST (or the timeout)",
            "TOHOST = 1 (all self-checks of the program passed), no bus protocol error, no timeout");

    reset = 1'b1;
    repeat (3) @(posedge clk);
    #1 reset = 1'b0;

    while (!done && cycles < timeout) begin
        @(posedge clk);
        cycles = cycles + 1;
    end
    if (con_len != 0) con_flush;                 // last unterminated program line

    if (!done)
        $fdisplay(tb_out, "  timeout after %0d cycles, PC=%08h", cycles, current_pc);
    tb_check(done, "program finished (wrote TOHOST) before the timeout");
    tb_check(!bus_error, "no bus protocol error on the external bus");
    if (done) begin
        tb_check_eq("TOHOST value (1 = PASS, (n << 1) | 1 = failed test n)", tohost_value, 32'd1);
        if (tohost_value != 32'd1)
            $fdisplay(tb_out, "  the program reports failed test number %0d", tohost_value >> 1);
    end

    tb_section("Run statistics");
    $fdisplay(tb_out, "  testbench cycles      : %0d", cycles);
    $fdisplay(tb_out, "  cycles   (mcycle)     : %0d", dut.core_inst.datapath_inst.csr_inst.mcycle);
    $fdisplay(tb_out, "  instret  (minstret)   : %0d", dut.core_inst.datapath_inst.csr_inst.minstret);
    $fdisplay(tb_out, "  traps taken           : %0d  (%0d interrupts, %0d shadow-stack violations)", n_traps, n_irqs, n_sec);
    $fdisplay(tb_out, "  sleep periods (WFI)   : %0d", n_sleep);
    $fdisplay(tb_out, "  program console lines : %0d", con_lines);
    tb_section("Register file at the end");

    for (i = 0; i < 32; i = i + 4)
        $fdisplay(tb_out, "  x%02d=%08h  x%02d=%08h  x%02d=%08h  x%02d=%08h",
                 i,   dut.core_inst.datapath_inst.regfile_unit.registers[i],
                 i+1, dut.core_inst.datapath_inst.regfile_unit.registers[i+1],
                 i+2, dut.core_inst.datapath_inst.regfile_unit.registers[i+2],
                 i+3, dut.core_inst.datapath_inst.regfile_unit.registers[i+3]);

    if (log_fd != 0)
        $fclose(log_fd);

    tb_finish;

end

endmodule
