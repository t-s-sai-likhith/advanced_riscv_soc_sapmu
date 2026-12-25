`timescale 1ns / 1ps

// ============================================================
// FAULT-INJECTION CAMPAIGN  -  how well does the ECC protect the CPU?
//
// Two otherwise identical CPUs run programs/fi_workload.s:
//   ecc   : cpu_top ECC = 1  (SEC-DED on register file + data memory)
//   noecc : cpu_top ECC = 0
//
// The SAME list of random faults is applied to both. One fault per run:
//   * a random clock cycle during the run
//   * a random register (x1..x31) or a random word of the data table
//   * 1 bit flipped (single-event upset) or 2 bits in the same word
//     (double upset)
// The data bits of the stored word are flipped directly in the storage
// array, exactly what a particle strike does to a flip-flop / SRAM cell.
// (Check-bit faults: covered exhaustively by ecc_tb.)
//
// Outcome of each run:
//   MASKED    correct result, the fault was never read (overwritten / unused)
//   CORRECTED correct result, the ECC corrected the error (meccorr > 0)
//   DETECTED  the ECC raised exception 25 / 26 - the program stopped safely
//   SDC       silent data corruption: WRONG result, nobody noticed  <- dangerous
//   CRASH     the program went wrong (other exception, e.g. bad pointer)
//   HANG      the program never finished
//
//   +RUNS=<n>  single-bit runs (default 200; double-bit runs = n/2)
// ============================================================

module ecc_fault_tb;

`include "tb_report.vh"

reg clk = 1'b0;
always #5 clk = ~clk;

reg rst_e, rst_n;

// ------------------------------------------------------------
// The two CPUs and their bus devices
// ------------------------------------------------------------
wire [31:0] e_addr, e_wdata, n_addr, n_wdata;
wire [3:0]  e_wstrb, n_wstrb;
wire        e_we, e_re, e_ready, n_we, n_re, n_ready;

cpu_top #(.IMEM_FILE("fi_workload.mem"), .LOW_POWER(1), .CUSTOM_EXT(1), .ECC(1)) ecc (
    .clk(clk), .reset(rst_e),
    .ext_addr(e_addr), .ext_wdata(e_wdata), .ext_wstrb(e_wstrb), .ext_we(e_we), .ext_re(e_re),
    .ext_rdata(32'b0), .ext_ready(e_ready),
    .irq_external(1'b0), .irq_timer(1'b0), .irq_software(1'b0),
    .current_pc(), .alu_result(), .write_back_data(), .branch_taken(), .trap_taken(),
    .instr_retired(), .sec_fault(), .sleeping(), .core_clk(), .safety_event(1'b0)
);

cpu_top #(.IMEM_FILE("fi_workload.mem"), .LOW_POWER(1), .CUSTOM_EXT(1), .ECC(0)) noecc (
    .clk(clk), .reset(rst_n),
    .ext_addr(n_addr), .ext_wdata(n_wdata), .ext_wstrb(n_wstrb), .ext_we(n_we), .ext_re(n_re),
    .ext_rdata(32'b0), .ext_ready(n_ready),
    .irq_external(1'b0), .irq_timer(1'b0), .irq_software(1'b0),
    .current_pc(), .alu_result(), .write_back_data(), .branch_taken(), .trap_taken(),
    .instr_retired(), .sec_fault(), .sleeping(), .core_clk(), .safety_event(1'b0)
);

fi_device e_dev (.clk(clk), .reset(rst_e), .addr(e_addr), .wdata(e_wdata), .we(e_we), .re(e_re), .ready(e_ready));
fi_device n_dev (.clk(clk), .reset(rst_n), .addr(n_addr), .wdata(n_wdata), .we(n_we), .re(n_re), .ready(n_ready));

// ------------------------------------------------------------
// Fault list (identical for both CPUs)
// ------------------------------------------------------------
localparam MAXF = 2000;
localparam TABLE_WORDS = 64;

reg        f_mem   [0:MAXF-1];          // 0 = register, 1 = data memory word
reg [5:0]  f_idx   [0:MAXF-1];
reg [4:0]  f_b1    [0:MAXF-1];
reg [4:0]  f_b2    [0:MAXF-1];
reg        f_dbl   [0:MAXF-1];
integer    f_cyc   [0:MAXF-1];

// outcome counters [cpu][double][outcome]
localparam O_MASKED = 0, O_CORR = 1, O_DET = 2, O_SDC = 3, O_CRASH = 4, O_HANG = 5;
integer    cnt [0:1][0:1][0:5];

integer runs, nfaults, i, j, k, cpu;
reg [31:0] golden_sig;
integer    golden_cyc;
integer    seed;

function [8*9-1:0] oname;
    input integer o;
    case (o)
        O_MASKED: oname = "MASKED   ";
        O_CORR:   oname = "CORRECTED";
        O_DET:    oname = "DETECTED ";
        O_SDC:    oname = "SDC      ";
        O_CRASH:  oname = "CRASH    ";
        default:  oname = "HANG     ";
    endcase
endfunction

// ------------------------------------------------------------
// One run of one CPU (cpu 1 = ecc, 0 = noecc); fault < 0 -> no fault
// returns the outcome code
// ------------------------------------------------------------
reg [31:0] sig, det, corr0;
reg        fin;
integer    cyc, outcome;

task run_cpu;
    input integer which;
    input integer fault;
    begin
        // reset the selected CPU
        if (which) rst_e = 1'b1; else rst_n = 1'b1;
        repeat (3) @(posedge clk);
        @(negedge clk);
        if (which) rst_e = 1'b0; else rst_n = 1'b0;
        cyc = 0;
        fin = 1'b0;
        corr0 = which ? ecc.core_inst.datapath_inst.mecc_corr : 32'b0;
        while (!fin && cyc < 3 * golden_cyc + 1000) begin
            @(negedge clk);
            cyc = cyc + 1;
            // ---- inject ----
            if (fault >= 0 && cyc == f_cyc[fault]) begin
                if (which) begin
                    if (f_mem[fault]) begin
                        ecc.data_memory_inst.memory[f_idx[fault]][f_b1[fault]] =
                            ~ecc.data_memory_inst.memory[f_idx[fault]][f_b1[fault]];
                        if (f_dbl[fault])
                            ecc.data_memory_inst.memory[f_idx[fault]][f_b2[fault]] =
                                ~ecc.data_memory_inst.memory[f_idx[fault]][f_b2[fault]];
                    end
                    else begin
                        ecc.core_inst.datapath_inst.regfile_unit.registers[f_idx[fault][4:0]][f_b1[fault]] =
                            ~ecc.core_inst.datapath_inst.regfile_unit.registers[f_idx[fault][4:0]][f_b1[fault]];
                        if (f_dbl[fault])
                            ecc.core_inst.datapath_inst.regfile_unit.registers[f_idx[fault][4:0]][f_b2[fault]] =
                                ~ecc.core_inst.datapath_inst.regfile_unit.registers[f_idx[fault][4:0]][f_b2[fault]];
                    end
                end
                else begin
                    if (f_mem[fault]) begin
                        noecc.data_memory_inst.memory[f_idx[fault]][f_b1[fault]] =
                            ~noecc.data_memory_inst.memory[f_idx[fault]][f_b1[fault]];
                        if (f_dbl[fault])
                            noecc.data_memory_inst.memory[f_idx[fault]][f_b2[fault]] =
                                ~noecc.data_memory_inst.memory[f_idx[fault]][f_b2[fault]];
                    end
                    else begin
                        noecc.core_inst.datapath_inst.regfile_unit.registers[f_idx[fault][4:0]][f_b1[fault]] =
                            ~noecc.core_inst.datapath_inst.regfile_unit.registers[f_idx[fault][4:0]][f_b1[fault]];
                        if (f_dbl[fault])
                            noecc.core_inst.datapath_inst.regfile_unit.registers[f_idx[fault][4:0]][f_b2[fault]] =
                                ~noecc.core_inst.datapath_inst.regfile_unit.registers[f_idx[fault][4:0]][f_b2[fault]];
                    end
                end
            end
            fin = which ? e_dev.done : n_dev.done;
        end
        sig = which ? e_dev.sig : n_dev.sig;
        det = which ? e_dev.detect : n_dev.detect;
        // ---- classify ----
        if (!fin)                                   outcome = O_HANG;
        else if (det == 25 || det == 26)            outcome = O_DET;
        else if (det != 0)                          outcome = O_CRASH;
        else if (sig !== golden_sig)                outcome = O_SDC;
        else if (which && ecc.core_inst.datapath_inst.mecc_corr != corr0)
                                                    outcome = O_CORR;
        else                                        outcome = O_MASKED;
        // keep the CPU in reset between runs
        if (which) rst_e = 1'b1; else rst_n = 1'b1;
    end
endtask

task row;
    input integer c, d;
    integer tot;
    begin
        tot = cnt[c][d][0] + cnt[c][d][1] + cnt[c][d][2] + cnt[c][d][3] + cnt[c][d][4] + cnt[c][d][5];
        $fdisplay(tb_out, "  %s %s %6d  %8d %9d %8d %6d %6d %5d", c ? "ECC      " : "no ECC   ", d ? "2-bit  " : "1-bit  ",
                 tot, cnt[c][d][O_MASKED], cnt[c][d][O_CORR], cnt[c][d][O_DET], cnt[c][d][O_SDC],
                 cnt[c][d][O_CRASH], cnt[c][d][O_HANG]);
    end
endtask

integer bad_e, wrong_n, n_show;

initial begin
    tb_begin("ecc_fault_tb", "2 x cpu_top (ECC = 1 and ECC = 0) running fi_workload.mem",
             "fault-injection campaign: the same random single- and double-bit upsets are injected into registers / data memory of a CPU with SEC-DED ECC and one without; every run is classified MASKED / CORRECTED / DETECTED / SDC / CRASH / HANG");
    tb_watchdog(400000000);

    rst_e = 1'b1;
    rst_n = 1'b1;
    if (!$value$plusargs("RUNS=%d", runs)) runs = 200;
    if (runs > MAXF * 2 / 3) runs = MAXF * 2 / 3;
    seed = 2026;

    for (i = 0; i < 2; i = i + 1)
        for (j = 0; j < 2; j = j + 1)
            for (k = 0; k < 6; k = k + 1)
                cnt[i][j][k] = 0;

    tb_section("Outcome classes: MASKED (fault never read) | CORRECTED (ECC corrected it) | DETECTED (exception 25/26) | SDC (wrong result, unnoticed) | CRASH | HANG");

    // ---- golden run (no fault) ----
    tb_test("Fault-free reference runs",
            "both CPUs run fi_workload without a fault",
            "both finish with the same signature (golden result)");
    golden_cyc = 100000;
    run_cpu(1, -1);
    golden_sig = sig;
    golden_cyc = cyc;
    tb_event("GOLDEN", "ECC CPU finished the fault-free run");
    $fdisplay(tb_out, "  ECC CPU   : %0d cycles, signature 0x%08h", cyc, sig);
    run_cpu(0, -1);
    $fdisplay(tb_out, "  no-ECC CPU: %0d cycles, signature 0x%08h, outcome %s", cyc, sig, oname(outcome));
    tb_check(sig === golden_sig && outcome == O_MASKED, "fault-free runs of both CPUs agree");
    if (sig !== golden_sig || outcome != O_MASKED) begin
        tb_note("fault-free runs disagree - the campaign cannot be evaluated");
        tb_finish;
    end

    // ---- fault list ----
    nfaults = runs + runs / 2;
    for (i = 0; i < nfaults; i = i + 1) begin
        f_dbl[i] = (i >= runs);
        f_mem[i] = $random(seed) & 1;
        f_idx[i] = f_mem[i] ? ({$random(seed)} % TABLE_WORDS) : (1 + {$random(seed)} % 31);
        f_b1[i]  = {$random(seed)} % 32;
        f_b2[i]  = (f_b1[i] + 1 + {$random(seed)} % 31) % 32;      // different bit
        f_cyc[i] = 20 + {$random(seed)} % (golden_cyc - 40);
    end

    // ---- campaign ----
    tb_test("Fault-injection campaign",
            "single-bit and double-bit faults, identical list for both CPUs (one fault per run)",
            "ECC CPU: no SDC / crash / hang; no-ECC CPU shows wrong results (the protection matters)");
    $fdisplay(tb_out, "  faults: %0d single-bit + %0d double-bit, same list for both CPUs (seed 2026)", runs, runs / 2);
    $fdisplay(tb_out, "  first runs in detail (all runs are counted in the table below):");
    $fdisplay(tb_out, "    CPU     run  kind   target          bit(s)  cycle  -> outcome");
    n_show = 0;
    for (cpu = 1; cpu >= 0; cpu = cpu - 1) begin
        tb_event("CAMPAIGN", cpu ? "ECC CPU: injecting the fault list" : "no-ECC CPU: injecting the same fault list");
        for (i = 0; i < nfaults; i = i + 1) begin
            run_cpu(cpu, i);
            cnt[cpu][f_dbl[i]][outcome] = cnt[cpu][f_dbl[i]][outcome] + 1;
            if (i < 6 || (i >= runs && i < runs + 4))
                $fdisplay(tb_out, "    %s %4d  %s  %s%2d  %2d%s  %5d  -> %s",
                          cpu ? "ECC   " : "no ECC", i, f_dbl[i] ? "2-bit" : "1-bit",
                          f_mem[i] ? "dmem word   " : "register x  ", f_idx[i], f_b1[i],
                          f_dbl[i] ? "+" : " ", f_cyc[i], oname(outcome));
            if ((i + 1) % 100 == 0)
                $fdisplay(tb_out, "  [%t] progress: %s CPU, %0d of %0d runs done", $time, cpu ? "ECC" : "no-ECC", i + 1, nfaults);
        end
    end

    // ---- report ----
    tb_section("Campaign results");
    $fdisplay(tb_out, "  CPU       fault     runs    masked corrected detected    SDC  crash  hang");
    tb_thin;
    row(0, 0);
    row(1, 0);
    row(0, 1);
    row(1, 1);
    tb_thin;
    $fdisplay(tb_out, "  SDC = silent data corruption: wrong result and nobody noticed");

    bad_e   = cnt[1][0][O_SDC] + cnt[1][0][O_CRASH] + cnt[1][0][O_HANG] +
              cnt[1][1][O_SDC] + cnt[1][1][O_CRASH] + cnt[1][1][O_HANG];
    wrong_n = cnt[0][0][O_SDC] + cnt[0][0][O_CRASH] + cnt[0][0][O_HANG];
    $fdisplay(tb_out, "  ECC CPU   : every single-bit fault corrected or harmless, every double-bit");
    $fdisplay(tb_out, "              fault detected or harmless  -> %0s", (bad_e == 0) ? "YES" : "NO");
    $fdisplay(tb_out, "  no-ECC CPU: %0d of %0d single-bit faults gave a wrong result / crash / hang",
             wrong_n, runs);

    tb_check(bad_e == 0, "ECC CPU: no SDC, crash or hang for any fault");
    tb_check(cnt[1][0][O_CORR] > 0, "ECC CPU: at least one single-bit fault was corrected");
    tb_check(cnt[1][1][O_DET] > 0, "ECC CPU: at least one double-bit fault was detected (exception 25/26)");
    tb_check(wrong_n > 0, "no-ECC CPU: single-bit faults do cause wrong results (shows what ECC prevents)");

    tb_finish;
end

endmodule


// ============================================================
// bus device: 0x00 TOHOST (done), 0x20 SIG, 0x24 DETECT, 1 wait state
// ============================================================
module fi_device (

    input  wire        clk,
    input  wire        reset,
    input  wire [31:0] addr,
    input  wire [31:0] wdata,
    input  wire        we,
    input  wire        re,
    output wire        ready

);

reg        wait1;
reg        done;
reg [31:0] sig, detect;

assign ready = (we || re) && wait1;

always @(posedge clk) begin
    if (reset) begin
        wait1  <= 1'b0;
        done   <= 1'b0;
        sig    <= 32'b0;
        detect <= 32'b0;
    end
    else begin
        wait1 <= (we || re) && !ready;
        if (we && ready)
            case (addr[7:0])
                8'h00: done   <= 1'b1;
                8'h20: sig    <= wdata;
                8'h24: detect <= wdata;
                default: ;
            endcase
    end
end

endmodule
