`timescale 1ns / 1ps

// ============================================================
// CPU CORE  =  CONTROL UNIT + DATAPATH
//
// The core only has bus ports, no memories, so the same core
// can be dropped into cpu_top (now) and soc_top (APB, later).
// ============================================================

module cpu_core #(

    parameter LOW_POWER  = 1,
    parameter CUSTOM_EXT = 1,
    parameter ECC        = 1,
    parameter PMP        = 1,
    parameter SECURITY   = 1

) (

    input  wire        clk,
    input  wire        reset,

    // Instruction bus
    output wire [31:0] imem_addr,
    input  wire [31:0] imem_rdata,

    // Data bus
    output wire [31:0] dbus_addr,
    output wire [31:0] dbus_wdata,
    output wire [3:0]  dbus_wstrb,
    output wire        dbus_we,
    output wire        dbus_re,
    input  wire [31:0] dbus_rdata,
    input  wire        dbus_ready,

    // Interrupts
    input  wire        irq_external,
    input  wire        irq_timer,
    input  wire        irq_software,

    // Debug
    output wire [31:0] current_pc,
    output wire [31:0] alu_result,
    output wire [31:0] write_back_data,
    output wire        branch_taken,
    output wire        reg_write_en,
    output wire        trap_taken,
    output wire        instr_retired,
    output wire        sec_fault,
    // Low-power control (cpu_power_ctrl in cpu_top)
    input  wire        cg_en,
    input  wire        iso_en,
    output wire        wfi_retire,
    output wire        irq_pending,
    output wire [11:0] lp_csr_addr,
    output wire        lp_csr_we,
    output wire [31:0] lp_csr_wdata,
    input  wire        lp_csr_hit,
    input  wire [31:0] lp_csr_rdata,
    // ECC (data memory in cpu_top)
    output wire [1:0]  ecc_inject,
    input  wire        dmem_unc,
    input  wire        dmem_corr,
    // SAPMU event pulses (cpu_power_ctrl in cpu_top)
    output wire        evt_ecc_corr_rf,
    output wire        evt_ecc_unc,
    output wire        evt_sec

);

wire        RegWrite;
wire        ALUSrcA;
wire        ALUSrc;
wire        MemRead;
wire        MemWrite;
wire        Branch;
wire [3:0]  ALUControl;
wire [2:0]  WBSelect;
wire [1:0]  PCSelect;
wire        CsrEnable;
wire        IsEcall;
wire        IsEbreak;
wire        IsMret;
wire        IsWfi;
wire        IsCustom;
wire        IllegalInstr;

wire [31:0] immediate;


// ============================================================
// CONTROL UNIT
// ============================================================

cpu_control #(

    .CUSTOM_EXT (CUSTOM_EXT)

) control_unit_inst (

    .instruction  (imem_rdata),

    .RegWrite     (RegWrite),
    .ALUSrcA      (ALUSrcA),
    .ALUSrc       (ALUSrc),
    .MemRead      (MemRead),
    .MemWrite     (MemWrite),
    .Branch       (Branch),
    .ALUControl   (ALUControl),
    .WBSelect     (WBSelect),
    .PCSelect     (PCSelect),
    .CsrEnable    (CsrEnable),
    .IsEcall      (IsEcall),
    .IsEbreak     (IsEbreak),
    .IsMret       (IsMret),
    .IsWfi        (IsWfi),
    .IsCustom     (IsCustom),
    .IllegalInstr (IllegalInstr)

);


// ============================================================
// DATAPATH
// ============================================================

cpu_datapath #(

    .LOW_POWER (LOW_POWER),
    .ECC       (ECC),
    .PMP       (PMP),
    .SECURITY  (SECURITY)

) datapath_inst (

    .clk             (clk),
    .reset           (reset),

    .imem_addr       (imem_addr),
    .instruction     (imem_rdata),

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

    .RegWrite        (RegWrite),
    .ALUSrcA         (ALUSrcA),
    .ALUSrc          (ALUSrc),
    .MemRead         (MemRead),
    .MemWrite        (MemWrite),
    .Branch          (Branch),
    .ALUControl      (ALUControl),
    .WBSelect        (WBSelect),
    .PCSelect        (PCSelect),
    .CsrEnable       (CsrEnable),
    .IsEcall         (IsEcall),
    .IsEbreak        (IsEbreak),
    .IsMret          (IsMret),
    .IsWfi           (IsWfi),
    .IsCustom        (IsCustom),
    .IllegalInstr    (IllegalInstr),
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
    .evt_sec         (evt_sec),

    .current_pc      (current_pc),
    .alu_result      (alu_result),
    .immediate       (immediate),
    .write_back_data (write_back_data),
    .branch_taken    (branch_taken),
    .reg_write_en    (reg_write_en),
    .trap_taken      (trap_taken),
    .instr_retired   (instr_retired),
    .sec_fault       (sec_fault)

);

endmodule
