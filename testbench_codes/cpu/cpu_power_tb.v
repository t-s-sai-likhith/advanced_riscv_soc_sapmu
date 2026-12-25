`timescale 1ns / 1ps

// ============================================================
// LOW-POWER CPU COMPARISON TESTBENCH
//
// Two CPUs run the SAME program (programs/lp_demo.s) side by side:
//   base : cpu_top LOW_POWER = 0  (normal CPU, busy-waits)       strap 0
//   lp   : cpu_top LOW_POWER = 1  (all 10 low-power techniques)  strap 1
//
// Both must produce identical results. Activity probes count, for
// each CPU, the clock edges of every clock domain and the switching
// activity (bit toggles) of the main internal buses, and the
// testbench prints a dashboard with the saving of every technique.
//
//   (flip-flop counts per domain are taken from the RTL; the Vivado
//    power analysis in mW is done in the PPA phase)
// ============================================================

module cpu_power_tb;

`include "tb_report.vh"

parameter PROGRAM = "lp_demo.mem";
parameter TIMEOUT = 100000;

reg clk = 1'b0;
reg reset;

always #5 clk = ~clk;                   // 100 MHz

// ------------------------------------------------------------
// The two CPUs, each with its own bus device
// ------------------------------------------------------------

wire [31:0] b_addr, b_wdata, b_rdata, l_addr, l_wdata, l_rdata;
wire [3:0]  b_wstrb, l_wstrb;
wire        b_we, b_re, b_ready, b_irq, l_we, l_re, l_ready, l_irq;

cpu_top #(.IMEM_FILE(PROGRAM), .LOW_POWER(0), .CUSTOM_EXT(0), .ECC(0), .PMP(0)) base (
    .clk(clk), .reset(reset),
    .ext_addr(b_addr), .ext_wdata(b_wdata), .ext_wstrb(b_wstrb), .ext_we(b_we), .ext_re(b_re),
    .ext_rdata(b_rdata), .ext_ready(b_ready),
    .irq_external(1'b0), .irq_timer(b_irq), .irq_software(1'b0),
    .current_pc(), .alu_result(), .write_back_data(), .branch_taken(), .trap_taken(),
    .instr_retired(), .sec_fault(), .sleeping(), .core_clk(), .safety_event(1'b0)
);

cpu_top #(.IMEM_FILE(PROGRAM), .LOW_POWER(1)) lp (
    .clk(clk), .reset(reset),
    .ext_addr(l_addr), .ext_wdata(l_wdata), .ext_wstrb(l_wstrb), .ext_we(l_we), .ext_re(l_re),
    .ext_rdata(l_rdata), .ext_ready(l_ready),
    .irq_external(1'b0), .irq_timer(l_irq), .irq_software(1'b0),
    .current_pc(), .alu_result(), .write_back_data(), .branch_taken(), .trap_taken(),
    .instr_retired(), .sec_fault(), .sleeping(), .core_clk(), .safety_event(1'b0)
);

lp_test_device #(.STRAP(0)) b_dev (
    .clk(clk), .reset(reset), .addr(b_addr), .wdata(b_wdata), .we(b_we), .re(b_re),
    .rdata(b_rdata), .ready(b_ready), .irq_timer(b_irq)
);

lp_test_device #(.STRAP(1)) l_dev (
    .clk(clk), .reset(reset), .addr(l_addr), .wdata(l_wdata), .we(l_we), .re(l_re),
    .rdata(l_rdata), .ready(l_ready), .irq_timer(l_irq)
);

// ------------------------------------------------------------
// Activity probes
// ------------------------------------------------------------

cpu_activity_probe pb (
    .clk(clk), .reset(reset), .done(b_dev.done),
    .core_en(base.core_en), .core_clk(base.core_clk),
    .ctl_clk(base.core_inst.datapath_inst.csr_inst.ctl_clk),
    .sec_clk(base.core_inst.datapath_inst.sec_clk),
    .cg_en(base.cg_en), .sleeping(base.sleeping),
    .rf_we(base.core_inst.reg_write_en), .rd(base.core_inst.imem_rdata[11:7]),
    .rs1(base.core_inst.datapath_inst.rs1_data), .rs2(base.core_inst.datapath_inst.rs2_data),
    .alu_a(base.core_inst.datapath_inst.alu_A), .alu_b(base.core_inst.datapath_inst.alu_B),
    .dmem_addr(base.dmem_addr), .dmem_rdata(base.dmem_rdata),
    .ext_addr(b_addr), .ext_wdata(b_wdata)
);

cpu_activity_probe pl (
    .clk(clk), .reset(reset), .done(l_dev.done),
    .core_en(lp.core_en), .core_clk(lp.core_clk),
    .ctl_clk(lp.core_inst.datapath_inst.csr_inst.ctl_clk),
    .sec_clk(lp.core_inst.datapath_inst.sec_clk),
    .cg_en(lp.cg_en), .sleeping(lp.sleeping),
    .rf_we(lp.core_inst.reg_write_en), .rd(lp.core_inst.imem_rdata[11:7]),
    .rs1(lp.core_inst.datapath_inst.rs1_data), .rs2(lp.core_inst.datapath_inst.rs2_data),
    .alu_a(lp.core_inst.datapath_inst.alu_A), .alu_b(lp.core_inst.datapath_inst.alu_B),
    .dmem_addr(lp.dmem_addr), .dmem_rdata(lp.dmem_rdata),
    .ext_addr(l_addr), .ext_wdata(l_wdata)
);

// ------------------------------------------------------------
// Flip-flops per clock domain (from the RTL)
// ------------------------------------------------------------
localparam FF_REGFILE = 992;    // x1..x31
localparam FF_CSRCTL  = 165;    // mstatus, mie, mtvec, mscratch, mepc, mcause, mtval, mcountinhibit
localparam FF_COUNTER = 128;    // mcycle + minstret
localparam FF_SEC     = 636;    // shadow stack 16x32 + pointers, counters, CSRs
localparam FF_CORE    = 65;     // PC, bus_busy, DMEM address register
localparam FF_AON_LP  = 250;    // always-on in the low-power CPU: power controller,
                                // bus bridge, quiet-bus and fetch-hold registers

function real pct;
    input real b, l;
    pct = (b > 0.0) ? 100.0 * (b - l) / b : 0.0;
endfunction

// left-justify a string held in a 40-character register (Verilog keeps
// short strings right-aligned with leading zero bytes)
function [8*40-1:0] lj;
    input [8*40-1:0] s;
    integer k;
    begin
        lj = s;
        for (k = 0; k < 40 && lj[8*40-1 -: 8] == 8'h00; k = k + 1)
            lj = lj << 8;
        for (k = 0; k < 40; k = k + 1)
            if (lj[8*k +: 8] == 8'h00)
                lj[8*k +: 8] = " ";
    end
endfunction

task row;
    input [8*40-1:0] name;
    input real b, l;
    $fdisplay(tb_out, "  %s %14.0f %14.0f   %6.1f %%", lj(name), b, l, pct(b, l));
endtask

// ------------------------------------------------------------
// Key events: completion of each CPU, sleep / wake of the
// low-power CPU (first few, then counted silently)
// ------------------------------------------------------------
integer n_sleep = 0;
always @(reset)
    tb_event("RESET", reset ? "reset asserted (both CPUs)" : "reset released - both CPUs start lp_demo");
always @(posedge b_dev.done) tb_event("DONE", "NORMAL CPU wrote TOHOST (program finished)");
always @(posedge l_dev.done) tb_event("DONE", "LOW-POWER CPU wrote TOHOST (program finished)");
always @(posedge lp.sleeping) begin
    n_sleep = n_sleep + 1;
    if (n_sleep <= 6)
        $fdisplay(tb_out, "  [%t] >> SLEEP : low-power CPU executes WFI - core clock stopped (sleep #%0d)", $time, n_sleep);
    else if (n_sleep == 7)
        $fdisplay(tb_out, "  [%t] >> SLEEP : ... further sleep / wake events are counted silently", $time);
end
always @(negedge lp.sleeping)
    if (!reset && n_sleep <= 6)
        $fdisplay(tb_out, "  [%t] >> WAKE  : timer interrupt wakes the low-power CPU", $time);

// ------------------------------------------------------------
// Main
// ------------------------------------------------------------

integer cycles = 0;
integer i, n_diff;
reg     results_ok;
real    b_clk, l_clk, b_tog, l_tog;

initial begin
    tb_begin("cpu_power_tb", "2 x cpu_top: LOW_POWER = 0 (normal) and LOW_POWER = 1",
             "the same program (lp_demo: 8 periods x 16 sensor samples) runs on a normal CPU (busy-waits) and on the low-power CPU (WFI sleep, clock gating, isolation ...); results must be identical, clock activity must drop by more than 50 % and data toggles by more than 30 %");
    tb_watchdog(TIMEOUT * 10 + 100000);

    tb_test("Run lp_demo on both CPUs",
            "reset both CPUs, run until both write TOHOST (or TIMEOUT cycles)",
            "both CPUs finish");
    reset = 1'b1;
    repeat (4) @(posedge clk);
    #1 reset = 1'b0;

    while (!(b_dev.done && l_dev.done) && cycles < TIMEOUT) begin
        @(posedge clk);
        cycles = cycles + 1;
    end
    $fdisplay(tb_out, "  [%t] stopped after %0d cycles; the low-power CPU slept %0d times", $time, cycles, n_sleep);
    tb_check(b_dev.done, "NORMAL CPU finished the program");
    tb_check(l_dev.done, "LOW-POWER CPU finished the program");

    // ---------------- functional check ----------------
    tb_test("Identical results",
            "32 result words written by each CPU (8 periods x avg / min / max / checksum)",
            "both CPUs produce 32 results and every word is identical");
    results_ok = b_dev.done && l_dev.done && (b_dev.n_results == l_dev.n_results) &&
                 (b_dev.n_results == 32);
    tb_check_eq("number of results (NORMAL CPU)", b_dev.n_results, 32);
    tb_check_eq("number of results (LOW-POWER CPU)", l_dev.n_results, 32);
    n_diff = 0;
    for (i = 0; i < b_dev.n_results && i < 64; i = i + 1)
        if (b_dev.results[i] !== l_dev.results[i]) begin
            results_ok = 1'b0;
            n_diff = n_diff + 1;
        end
    $fdisplay(tb_out, "  period  avg   min   max   checksum      (results of both CPUs, must be identical)");
    for (i = 0; i < b_dev.n_results / 4; i = i + 1)
        $fdisplay(tb_out, "   %0d     %4d  %4d  %4d   %08h  %s", i + 1,
                 b_dev.results[4*i], b_dev.results[4*i+1], b_dev.results[4*i+2], b_dev.results[4*i+3],
                 (b_dev.results[4*i+3] === l_dev.results[4*i+3]) ? "same" : "DIFFERENT");
    tb_check(n_diff == 0, "all result words identical");
    tb_check(results_ok, "functional equivalence (results_ok)");

    // ---------------- activity dashboard ----------------
    tb_test("Activity dashboard (clock and data activity)",
            "edges of every clock domain and bit toggles of the main buses, counted by probes",
            "clocked flip-flop edges reduced by more than 50 %, data toggles by more than 30 %");
    $fdisplay(tb_out, "-------------------------------------------------------------------------------------------");
    $fdisplay(tb_out, "  %s %14s %14s   %8s", lj(""), "NORMAL CPU", "LOW-POWER CPU", "saving");
    $fdisplay(tb_out, "-------------------------------------------------------------------------------------------");
    $fdisplay(tb_out, "  %s %14d %14d", lj("run time (clock cycles)"), pb.cycles, pl.cycles);
    $fdisplay(tb_out, "  %s %13.1f%% %13.1f%%", lj("time asleep (core clock off)"),
             100.0 * pb.sleep_cycles / pb.cycles, 100.0 * pl.sleep_cycles / pl.cycles);
    $fdisplay(tb_out, "  ---- clock edges per domain ----");
    row("(2) core clock edges",                pb.core_edges, pl.core_edges);
    row("(3) CSR control-register clock",      pb.ctl_edges,  pl.ctl_edges);
    row("(3) security-unit clock",             pb.sec_edges,  pl.sec_edges);
    row("(4) register-file flip-flop clocks",  pb.rf_ff_edges, pl.rf_ff_edges);
    $fdisplay(tb_out, "  ---- switching activity (bit toggles) ----");
    row("(5) register read ports rs1+rs2",     pb.tog_rs,    pl.tog_rs);
    row("(6) ALU inputs",                      pb.tog_alu,   pl.tog_alu);
    row("(7) data-memory address + read port", pb.tog_dmem,  pl.tog_dmem);
    row("(7) instruction-memory reads",        base.instruction_memory_inst.reads,
                                               lp.instruction_memory_inst.reads);
    row("(8) external bus address + data",     pb.tog_ext,   pl.tog_ext);
    $fdisplay(tb_out, "  ---- totals ----");
    b_clk = 1.0 * pb.rf_ff_edges + FF_CSRCTL * pb.ctl_edges + FF_SEC * pb.sec_edges +
            (FF_COUNTER + FF_CORE) * pb.core_edges;
    l_clk = 1.0 * pl.rf_ff_edges + FF_CSRCTL * pl.ctl_edges + FF_SEC * pl.sec_edges +
            (FF_COUNTER + FF_CORE) * pl.core_edges + FF_AON_LP * pl.cycles;
    b_tog = pb.tog_rs + pb.tog_alu + pb.tog_dmem + pb.tog_ext;
    l_tog = pl.tog_rs + pl.tog_alu + pl.tog_dmem + pl.tog_ext;
    row("CLOCKED FLIP-FLOP EDGES (clock power)", b_clk, l_clk);
    row("DATA TOGGLES (logic power)",            b_tog, l_tog);
    $fdisplay(tb_out, "===========================================================================================");
    $fdisplay(tb_out, "  (9) counter inhibit and (10) clock divider: see test_lowpower_cpu (cpu_top_tb)");
    tb_note("clocked flip-flop edges = sum over the domains of (flip-flops in the domain x clock edges);");
    tb_note("the low-power CPU is also charged for its always-on flip-flops on every cycle");
    $fdisplay(tb_out, "  clock activity saving = %0.1f %% (limit > 50 %%), data activity saving = %0.1f %% (limit > 30 %%)",
              pct(b_clk, l_clk), pct(b_tog, l_tog));
    tb_check(pct(b_clk, l_clk) > 50.0, "clock activity reduced by more than 50 %");
    tb_check(pct(b_tog, l_tog) > 30.0, "data activity reduced by more than 30 %");

    tb_finish;
end

endmodule


// ============================================================
// BUS DEVICE for cpu_power_tb (decoded by addr[7:0], 2 wait states)
//   0x00 TOHOST  0x0C TIMER (N -> irq after N cycles, 0 -> off)
//   0x18 STRAP   0x1C SAMPLE (next sensor sample)  0x20 RESULT (log)
// ============================================================

module lp_test_device #(

    parameter STRAP = 0

) (

    input  wire        clk,
    input  wire        reset,
    input  wire [31:0] addr,
    input  wire [31:0] wdata,
    input  wire        we,
    input  wire        re,
    output reg  [31:0] rdata,
    output wire        ready,
    output reg         irq_timer

);

reg  [1:0]  wait_cnt;
reg  [31:0] timer_cnt;
reg         timer_armed;
reg  [15:0] lfsr;
reg         done;
reg  [31:0] results [0:63];
integer     n_results;

wire access = we || re;
assign ready = access && (wait_cnt == 2);

always @(*) begin
    case (addr[7:0])
        8'h18:   rdata = STRAP;
        8'h1C:   rdata = 32'd600 + (lfsr & 16'h00FF);      // sensor sample 600..855
        default: rdata = 32'b0;
    endcase
end

always @(posedge clk) begin
    if (reset) begin
        wait_cnt    <= 0;
        timer_cnt   <= 0;
        timer_armed <= 0;
        irq_timer   <= 0;
        lfsr        <= 16'hACE1;
        done        <= 0;
        n_results   <= 0;
    end
    else begin
        wait_cnt <= (access && !ready) ? wait_cnt + 1 : 0;

        if (timer_armed) begin
            if (timer_cnt <= 1) begin
                irq_timer   <= 1'b1;
                timer_armed <= 1'b0;
            end
            else
                timer_cnt <= timer_cnt - 1;
        end

        if (re && ready && addr[7:0] == 8'h1C)                 // next sample
            lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};

        if (we && ready) begin
            case (addr[7:0])
                8'h00: done <= 1'b1;
                8'h0C: begin
                    irq_timer   <= 1'b0;
                    timer_cnt   <= wdata;
                    timer_armed <= (wdata != 0);
                end
                8'h20: begin
                    if (n_results < 64) results[n_results] <= wdata;
                    n_results <= n_results + 1;
                end
                default: ;
            endcase
        end
    end
end

endmodule


// ============================================================
// ACTIVITY PROBE: clock edges per domain and bus toggles
// ============================================================

module cpu_activity_probe (

    input wire        clk,
    input wire        reset,
    input wire        done,
    input wire        core_en,
    input wire        core_clk,
    input wire        ctl_clk,
    input wire        sec_clk,
    input wire        cg_en,
    input wire        sleeping,
    input wire        rf_we,
    input wire [4:0]  rd,
    input wire [31:0] rs1,
    input wire [31:0] rs2,
    input wire [31:0] alu_a,
    input wire [31:0] alu_b,
    input wire [31:0] dmem_addr,
    input wire [31:0] dmem_rdata,
    input wire [31:0] ext_addr,
    input wire [31:0] ext_wdata

);

integer cycles = 0, sleep_cycles = 0;
integer core_edges = 0, ctl_edges = 0, sec_edges = 0;
real    rf_ff_edges = 0.0;
real    tog_rs = 0.0, tog_alu = 0.0, tog_dmem = 0.0, tog_ext = 0.0;

reg [31:0] p_rs1, p_rs2, p_aa, p_ab, p_da, p_dr, p_ea, p_ew;

function integer ones;
    input [31:0] v;
    integer k;
    begin
        ones = 0;
        for (k = 0; k < 32; k = k + 1)
            ones = ones + v[k];
    end
endfunction

wire active = !reset && !done;

always @(posedge core_clk) if (active) core_edges = core_edges + 1;
always @(posedge ctl_clk)  if (active) ctl_edges  = ctl_edges + 1;
always @(posedge sec_clk)  if (active) sec_edges  = sec_edges + 1;

always @(posedge clk) begin
    if (active) begin
        cycles = cycles + 1;
        if (sleeping) sleep_cycles = sleep_cycles + 1;
        // register file: every register clocked on every core edge,
        // unless per-register clock gating is on (only the written one)
        if (core_en)
            rf_ff_edges = rf_ff_edges + (cg_en ? ((rf_we && rd != 0) ? 32 : 0) : 992);
        tog_rs   = tog_rs   + ones(rs1 ^ p_rs1) + ones(rs2 ^ p_rs2);
        tog_alu  = tog_alu  + ones(alu_a ^ p_aa) + ones(alu_b ^ p_ab);
        tog_dmem = tog_dmem + ones(dmem_addr ^ p_da) + ones(dmem_rdata ^ p_dr);
        tog_ext  = tog_ext  + ones(ext_addr ^ p_ea) + ones(ext_wdata ^ p_ew);
    end
    p_rs1 <= rs1;  p_rs2 <= rs2;  p_aa <= alu_a;  p_ab <= alu_b;
    p_da  <= dmem_addr;  p_dr <= dmem_rdata;  p_ea <= ext_addr;  p_ew <= ext_wdata;
end

endmodule
