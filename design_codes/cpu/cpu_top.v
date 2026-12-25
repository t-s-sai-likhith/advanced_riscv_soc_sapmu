`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// CPU TOP  =  CPU CORE + IMEM + DMEM + ADDRESS DECODE
//             + LOW-POWER CONTROL (LOW_POWER = 1)
//
//   0x0000_0000  IMEM   (fetch only)
//   0x2000_0000  DMEM   (LB/LH/LW/SB/SH/SW)
//   0x4000_0000+ External bus port  -> APB bridge in the SoC
//                (any address not in DMEM goes here)
//
// LOW-POWER CPU: all 10 techniques are inside the CPU
//
//   clk (free-running) --+--> cpu_power_ctrl (always on: sleep FSM,
//                        |    clock divider, mlpctl CSRs)
//                        +--[ICG]--> core_clk --> core, DMEM
//                        +--> bus bridge, IMEM output register
//
//   (1)  WFI sleep                   cpu_power_ctrl.v
//   (2)  core clock gating           this file (core_cg)
//   (3)  fine-grained clock gating   csr_unit.v, cpu_datapath.v (security unit)
//   (4)  register-file write gating  reg_file.v
//   (5)  register-file read gating   cpu_datapath.v
//   (6)  operand isolation           cpu_datapath.v
//   (7)  memory access gating        this file + data_mem.v + instr_mem.v
//   (8)  quiet bus                   this file
//   (9)  counter inhibit             csr_unit.v (mcountinhibit)
//   (10) core clock divider          cpu_power_ctrl.v + bus bridge here
//
// LOW_POWER = 0 builds the original CPU (no gates, no extra CSRs).
// CUSTOM_EXT = 1 adds the custom instructions mac, crc16, isqrt,
// min(u), max(u) (custom_unit.v); 0 = they are illegal instructions.
// ECC = 1 protects the register file and the data memory with a SEC-DED
// code (single-bit errors corrected, double-bit errors -> exception).
// PMP = 1 adds memory protection: 4 lockable regions (RISC-V PMP subset).
// SAPMU = 1 adds the safety-aware adaptive power and reliability manager
// (adaptive_power_ctrl.v inside cpu_power_ctrl; needs LOW_POWER = 1). It is
// disabled at reset (CSR mapctl.EN = 0): the CPU then behaves exactly as
// with SAPMU = 0 apart from the existence of the new CSRs.
// ============================================================

module cpu_top #(

    parameter IMEM_DEPTH = 1024,
    parameter DMEM_DEPTH = 1024,
    parameter IMEM_FILE  = "test_rv32i.mem",
    parameter LOW_POWER  = 1,
    parameter CUSTOM_EXT = 1,
    parameter ECC        = 1,
    parameter PMP        = 1,
    parameter SECURITY   = 1,
    parameter SAPMU      = 1

) (

    input  wire        clk,
    input  wire        reset,

    // -------------------- External bus (peripherals) ---------
    output wire [31:0] ext_addr,
    output wire [31:0] ext_wdata,
    output wire [3:0]  ext_wstrb,
    output wire        ext_we,
    output wire        ext_re,
    input  wire [31:0] ext_rdata,
    input  wire        ext_ready,

    // -------------------- Interrupts -------------------------
    input  wire        irq_external,
    input  wire        irq_timer,
    input  wire        irq_software,

    // -------------------- Debug ------------------------------
    output wire [31:0] current_pc,
    output wire [31:0] alu_result,
    output wire [31:0] write_back_data,
    output wire        branch_taken,
    output wire        trap_taken,
    output wire        instr_retired,
    output wire        sec_fault,           // security violation (debug)
    output wire        sleeping,            // core asleep (WFI)
    output wire        core_clk,            // gated core clock (debug / probes)

    // -------------------- SAPMU ------------------------------
    input  wire        safety_event,        // urgent safety event pending (tie 0 if unused)
    output wire [1:0]  sapmu_mode,          // 0 NORMAL 1 WARNING 2 CRITICAL
    output wire [31:0] sapmu_period,        // sampling period for the timer (ADAPT)
    output wire        sapmu_period_valid,
    output wire        sapmu_escalate       // 1-cycle pulse: more urgent mode

);

wire [31:0] imem_addr;
wire [31:0] imem_rdata;

wire [31:0] dbus_addr;
wire [31:0] dbus_wdata;
wire [3:0]  dbus_wstrb;
wire        dbus_we;
wire        dbus_re;
wire [31:0] dbus_rdata;
wire        dbus_ready;

wire [31:0] dmem_rdata;
wire        reg_write_en;

wire        core_en;
wire        cg_en;
wire        iso_en;
wire        wfi_retire;
wire        irq_pending;
wire [11:0] lp_csr_addr;
wire        lp_csr_we;
wire [31:0] lp_csr_wdata;
wire        lp_csr_hit;
wire [31:0] lp_csr_rdata;

wire        iso = (LOW_POWER != 0) && iso_en;

wire [1:0]  ecc_inject;
wire        dmem_unc;
wire        dmem_corr;

wire        evt_ecc_corr_rf, evt_ecc_unc, evt_sec;


// ============================================================
// POWER CONTROLLER (always on) + CORE CLOCK GATE
// ============================================================

cpu_power_ctrl #(

    .LOW_POWER (LOW_POWER),
    .SAPMU     (SAPMU)

) power_ctrl_inst (

    .clk         (clk),
    .reset       (reset),
    .wfi_retire  (wfi_retire),
    .irq_pending (irq_pending),
    .csr_addr    (lp_csr_addr),
    .csr_we      (lp_csr_we),
    .csr_wdata   (lp_csr_wdata),
    .csr_hit     (lp_csr_hit),
    .csr_rdata   (lp_csr_rdata),
    .core_en     (core_en),
    .cg_en       (cg_en),
    .iso_en      (iso_en),
    .sleeping    (sleeping),

    .ecc_corr_rf        (evt_ecc_corr_rf),
    .ecc_corr_mem       (dmem_corr),
    .ecc_unc            (evt_ecc_unc),
    .sec_evt            (evt_sec),
    .safety_evt         (safety_event),
    .sapmu_mode         (sapmu_mode),
    .sapmu_period       (sapmu_period),
    .sapmu_period_valid (sapmu_period_valid),
    .sapmu_escalate     (sapmu_escalate)

);

// (2) CORE CLOCK GATING: the core and the data memory only get a
//     clock edge when core_en = 1 (not asleep, divider tick)
clock_gate #(

    .ENABLE (LOW_POWER)

) core_cg (

    .clk  (clk),
    .en   (core_en),
    .gclk (core_clk)

);


// ============================================================
// CPU CORE
// ============================================================

cpu_core #(

    .LOW_POWER  (LOW_POWER),
    .CUSTOM_EXT (CUSTOM_EXT),
    .ECC        (ECC),
    .PMP        (PMP),
    .SECURITY   (SECURITY)

) core_inst (

    .clk             (core_clk),
    .reset           (reset),

    .imem_addr       (imem_addr),
    .imem_rdata      (imem_rdata),

    .dbus_addr       (dbus_addr),
    .dbus_wdata      (dbus_wdata),
    .dbus_wstrb      (dbus_wstrb),
    .dbus_we         (dbus_we),
    .dbus_re         (dbus_re),
    .dbus_rdata      (dbus_rdata),
    .dbus_ready      (dbus_ready),

    .irq_external    (irq_external),
    .irq_timer       (irq_timer),
    .irq_software    (irq_software),

    .current_pc      (current_pc),
    .alu_result      (alu_result),
    .write_back_data (write_back_data),
    .branch_taken    (branch_taken),
    .reg_write_en    (reg_write_en),
    .trap_taken      (trap_taken),
    .instr_retired   (instr_retired),
    .sec_fault       (sec_fault),

    .cg_en           (cg_en),
    .iso_en          (iso_en),
    .wfi_retire      (wfi_retire),
    .irq_pending     (irq_pending),
    .lp_csr_addr     (lp_csr_addr),
    .lp_csr_we       (lp_csr_we),
    .lp_csr_wdata    (lp_csr_wdata),
    .lp_csr_hit      (lp_csr_hit),
    .lp_csr_rdata    (lp_csr_rdata),
    .ecc_inject      (ecc_inject),
    .dmem_unc        (dmem_unc),
    .dmem_corr       (dmem_corr),
    .evt_ecc_corr_rf (evt_ecc_corr_rf),
    .evt_ecc_unc     (evt_ecc_unc),
    .evt_sec         (evt_sec)

);


// ============================================================
// INSTRUCTION MEMORY  (7: fetch gating)
// ============================================================

instr_mem #(

    .DEPTH      (IMEM_DEPTH),
    .INIT_FILE  (IMEM_FILE),
    .GATE_FETCH (LOW_POWER)

) instruction_memory_inst (

    .clk         (clk),
    .reset       (reset),
    .gate_en     (iso),
    .addr        (imem_addr),
    .instruction (imem_rdata)

);


// ============================================================
// ADDRESS DECODE
// ============================================================

wire dmem_sel = (dbus_addr[31:28] == `DMEM_BASE_NIBBLE);


// ============================================================
// DATA MEMORY  (7: memory access gating)
//   The DMEM address only changes on a real DMEM access and the
//   read port is only active during loads.
// ============================================================

wire        dmem_access = (dbus_we || dbus_re) && dmem_sel;
reg  [31:0] dmem_addr_q;

always @(posedge core_clk)
    if (reset)            dmem_addr_q <= 32'b0;
    else if (dmem_access) dmem_addr_q <= dbus_addr;

wire [31:0] dmem_addr = (iso && !dmem_access) ? dmem_addr_q : dbus_addr;

data_mem #(

    .DEPTH     (DMEM_DEPTH),
    .GATE_READ (LOW_POWER),
    .ECC       (ECC)

) data_memory_inst (

    .clk        (core_clk),
    .we         (dbus_we && dmem_sel),
    .re         (!iso || (dbus_re && dmem_sel)),
    .wstrb      (dbus_wstrb),
    .addr       (dmem_addr),
    .write_data (dbus_wdata),
    .read_data  (dmem_rdata),
    .load       (dbus_re && dmem_sel),
    .chk_addr   (dbus_addr),
    .chk_unc    (dmem_unc),
    .inject     (ecc_inject),
    .corrected  (dmem_corr)

);


// ============================================================
// EXTERNAL BUS PORT
//
// (10) BUS BRIDGE for the core clock divider: the bus and the
//      peripherals run on the full-speed clock. If the device answers
//      (ext_ready) on a clock edge where the core gets no edge, the
//      answer is captured here (bus_done, bus_rdata_q), the request to
//      the device is dropped, and the core takes the result on its
//      next edge. Without division (core_en = 1 on every edge) this
//      is a plain wire connection.
// ============================================================

wire        ext_req_core = (dbus_we || dbus_re) && !dmem_sel;
reg         bus_done;
reg  [31:0] bus_rdata_q;

always @(posedge clk) begin
    if (reset || core_en)
        bus_done <= 1'b0;
    else if (ext_req_core && !bus_done && ext_ready) begin
        bus_done    <= 1'b1;
        bus_rdata_q <= ext_rdata;
    end
end

assign ext_we = dbus_we && !dmem_sel && !bus_done;
assign ext_re = dbus_re && !dmem_sel && !bus_done;

wire        ext_ready_core = bus_done || ext_ready;
wire [31:0] ext_rdata_core = bus_done ? bus_rdata_q : ext_rdata;

assign dbus_rdata = dmem_sel ? dmem_rdata : ext_rdata_core;
assign dbus_ready = dmem_sel ? 1'b1       : ext_ready_core;

// (8) QUIET BUS: outside a transfer the external bus keeps its last
//     value instead of following the ALU result every cycle
wire        ext_req = ext_we || ext_re;
reg  [31:0] ext_addr_q, ext_wdata_q;
reg  [3:0]  ext_wstrb_q;

always @(posedge clk)
    if (reset) begin
        ext_addr_q  <= 32'b0;
        ext_wdata_q <= 32'b0;
        ext_wstrb_q <= 4'b0;
    end
    else if (ext_req) begin
        ext_addr_q  <= dbus_addr;
        ext_wdata_q <= dbus_wdata;
        ext_wstrb_q <= dbus_wstrb;
    end

assign ext_addr  = (iso && !ext_req) ? ext_addr_q  : dbus_addr;
assign ext_wdata = (iso && !ext_req) ? ext_wdata_q : dbus_wdata;
assign ext_wstrb = (iso && !ext_req) ? ext_wstrb_q : dbus_wstrb;

endmodule
