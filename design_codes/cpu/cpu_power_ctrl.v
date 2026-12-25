`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// CPU POWER CONTROLLER  (always-on part of the low-power CPU)
//
// This is the only part of the CPU that keeps running on the
// free-running clock. It decides on which clock edges the rest of
// the core gets a clock (core_en -> the core clock gate in cpu_top).
//
//   (1) WFI SLEEP     WFI with mlpctl.SLEEP_EN = 1 stops the core clock
//                     until an interrupt is pending (mip & mie != 0),
//                     even if mstatus.MIE = 0 (RISC-V WFI rule). If an
//                     interrupt is already pending, WFI does not sleep.
//   (10) CLOCK DIVIDER  mlpctl.DIV = n: the core gets one clock edge
//                     every 2^n cycles (dynamic frequency scaling of the
//                     core only - the bus and peripherals keep full speed).
//
// CSRs (machine mode, custom address space):
//   0x7C1 mlpctl   RW  [0] SLEEP_EN  WFI really sleeps
//                      [1] CG_EN     fine-grained clock gating inside the core
//                      [2] ISO_EN    operand isolation / quiet buses / memory gating
//                      [5:4] DIV     core clock = clk / 2^DIV
//                      reset value 0x06 : CG + ISO on (invisible to software),
//                                         no sleep, full speed
//   0xFC4 mlpsleep RO  clock cycles spent asleep
//   0xFC5 mlpwake  RO  number of wake-ups from sleep
//   0xFC6 mlpgated RO  clock cycles with the core clock stopped (sleep + DIV)
//
// LOW_POWER = 0: the CSRs do not exist and core_en is always 1.
//
// SAPMU (SAPMU = 1, needs LOW_POWER = 1): adaptive_power_ctrl.v sits here,
// in the always-on domain. While its EN bit is 0 (reset) nothing changes.
// With EN = 1 it replaces mlpctl.DIV by the per-mode divider, can forbid
// WFI sleep (sleep_en below) and wakes the core when the mode forbids
// sleep. Its CSRs (0x7C3-0x7C7, 0xFC9-0xFCD) share this CSR port.
// ============================================================

module cpu_power_ctrl #(

    parameter LOW_POWER = 1,
    parameter SAPMU     = 1

) (

    input  wire        clk,                 // free-running clock
    input  wire        reset,

    // ---------------- from the core ----------------
    input  wire        wfi_retire,          // WFI completes on this core edge
    input  wire        irq_pending,         // (mip & mie) != 0  -> wake-up

    // ---------------- CSR port (valid on core edges) ----------------
    input  wire [11:0] csr_addr,
    input  wire        csr_we,
    input  wire [31:0] csr_wdata,
    output wire        csr_hit,
    output reg  [31:0] csr_rdata,

    // ---------------- control ----------------
    output wire        core_en,             // core clock enable (ICG)
    output wire        cg_en,               // fine-grained clock gating on
    output wire        iso_en,              // datapath isolation on
    output reg         sleeping,

    // ---------------- SAPMU events / policy ----------------
    input  wire        ecc_corr_rf,         // core events (valid on core edges)
    input  wire        ecc_corr_mem,
    input  wire        ecc_unc,
    input  wire        sec_evt,
    input  wire        safety_evt,          // always-on: urgent safety event (level)
    output wire [1:0]  sapmu_mode,
    output wire [31:0] sapmu_period,
    output wire        sapmu_period_valid,
    output wire        sapmu_escalate

);

localparam [5:0] MLPCTL_RESET = 6'b00_0110;

reg  [5:0]  mlpctl;
reg  [2:0]  div_cnt;
reg  [31:0] sleep_cycles;
reg  [31:0] wake_count;
reg  [31:0] gated_cycles;

// ---------------- SAPMU ----------------
wire        sap_hit, sap_active, sap_sleep_allow, sap_wake;
wire [31:0] sap_rdata;
wire [1:0]  sap_div;

adaptive_power_ctrl #(

    .ENABLE (LOW_POWER != 0 && SAPMU != 0)

) sapmu_inst (

    .clk          (clk),
    .reset        (reset),
    .core_en      (core_en),
    .csr_addr     (csr_addr),
    .csr_we       (csr_we),
    .csr_wdata    (csr_wdata),
    .csr_hit      (sap_hit),
    .csr_rdata    (sap_rdata),
    .ecc_corr_rf  (ecc_corr_rf),
    .ecc_corr_mem (ecc_corr_mem),
    .ecc_unc      (ecc_unc),
    .sec_fault    (sec_evt),
    .safety_evt   (safety_evt),
    .lp_div       (mlpctl[5:4]),
    .active       (sap_active),
    .mode         (sapmu_mode),
    .div_eff      (sap_div),
    .sleep_allow  (sap_sleep_allow),
    .wake_req     (sap_wake),
    .period       (sapmu_period),
    .period_valid (sapmu_period_valid),
    .escalate     (sapmu_escalate)

);

// SAPMU disabled: sap_sleep_allow = 1, sap_div = mlpctl.DIV, sap_wake = 0
wire        sleep_en = mlpctl[0] && sap_sleep_allow;
wire [1:0]  div      = sap_div;

// One tick every 2^DIV clocks (DIV = 0 -> every clock)
wire [2:0]  div_mask = (3'b1 << div) - 3'd1;
wire        tick     = (div_cnt & div_mask) == 3'd0;

assign core_en = !LOW_POWER || reset || (!sleeping && tick);
assign cg_en   = LOW_POWER && mlpctl[1];
assign iso_en  = LOW_POWER && mlpctl[2];

// A CSR write from the core happens on a core clock edge
wire wr = LOW_POWER && core_en && csr_we;

always @(posedge clk) begin

    if (reset || !LOW_POWER) begin
        mlpctl       <= LOW_POWER ? MLPCTL_RESET : 6'b0;
        div_cnt      <= 3'd0;
        sleeping     <= 1'b0;
        sleep_cycles <= 32'b0;
        wake_count   <= 32'b0;
        gated_cycles <= 32'b0;
    end

    else begin

        div_cnt <= div_cnt + 3'd1;

        if (!core_en)
            gated_cycles <= gated_cycles + 32'd1;

        // ---------------- sleep state machine ----------------
        if (sleeping) begin
            sleep_cycles <= sleep_cycles + 32'd1;
            if (irq_pending || sap_wake) begin
                sleeping   <= 1'b0;            // wake up
                wake_count <= wake_count + 32'd1;
            end
        end
        else if (core_en && wfi_retire && sleep_en && !irq_pending)
            sleeping <= 1'b1;                  // WFI: go to sleep

        // ---------------- CSR write ----------------
        if (wr && csr_addr == `CSR_MLPCTL)
            mlpctl <= {csr_wdata[5:4], 1'b0, csr_wdata[2:0]} & 6'b11_0111;

    end

end

// ---------------- CSR read ----------------
assign csr_hit = LOW_POWER &&
                 (csr_addr == `CSR_MLPCTL   || csr_addr == `CSR_MLPSLEEP ||
                  csr_addr == `CSR_MLPWAKE  || csr_addr == `CSR_MLPGATED || sap_hit);

always @(*) begin
    case (csr_addr)
        `CSR_MLPCTL:   csr_rdata = {26'b0, mlpctl};
        `CSR_MLPSLEEP: csr_rdata = sleep_cycles;
        `CSR_MLPWAKE:  csr_rdata = wake_count;
        `CSR_MLPGATED: csr_rdata = gated_cycles;
        default:       csr_rdata = sap_rdata;          // SAPMU CSRs (0 if none)
    endcase
end

endmodule
