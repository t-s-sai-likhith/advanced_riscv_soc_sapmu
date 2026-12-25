`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// CPU DATAPATH  (single-cycle RV32I + Zicsr + M-mode traps)
//
//   PC -> IMEM -> decode -> RegFile -> ALU -> LSU/DBUS -> WB
//
// Every instruction completes in one clock cycle, except a
// load/store to a slow device: the device holds
// dbus_ready = 0 and the core stalls (PC and all state
// frozen) until the access finishes. Data memory always
// answers immediately, so it never stalls.
//
// When a trap is taken, every write (register, memory, CSR)
// of the current instruction is suppressed.
//
// SECURITY: security_unit keeps a hardware shadow copy of every
// return address and checks each function return against it
// (see security_unit.v). A mismatch raises exception cause 24.
//
// LOW-POWER techniques in this module (LOW_POWER = 1, switched on/off
// at run time by mlpctl.CG_EN / mlpctl.ISO_EN):
//   (3) fine-grained clock gating : the security unit only gets a clock
//       edge on calls, returns and its CSR writes
//   (5) register-file read gating : a read port that the instruction
//       does not use outputs 0 instead of following the rs field
//   (6) operand isolation         : ALU, branch comparator, PC-target
//       adder, store-data and CSR-source paths get constant inputs
//       when the instruction does not use them
//   (4) register-file write gating is inside reg_file.v
// ============================================================

module cpu_datapath #(

    parameter LOW_POWER = 1,
    parameter ECC       = 1,             // SEC-DED ECC on register file + DMEM
    parameter PMP       = 1,             // memory protection (4 PMP regions)
    parameter SECURITY  = 1              // hardware shadow stack (return-address protection)

) (

    input  wire        clk,
    input  wire        reset,

    // -------------------- Instruction bus --------------------
    output wire [31:0] imem_addr,
    input  wire [31:0] instruction,

    // -------------------- Data bus ---------------------------
    output wire [31:0] dbus_addr,
    output wire [31:0] dbus_wdata,
    output wire [3:0]  dbus_wstrb,
    output wire        dbus_we,
    output wire        dbus_re,
    input  wire [31:0] dbus_rdata,
    input  wire        dbus_ready,

    // -------------------- Interrupts -------------------------
    input  wire        irq_external,
    input  wire        irq_timer,
    input  wire        irq_software,

    // -------------------- Control ----------------------------
    input  wire        RegWrite,
    input  wire        ALUSrcA,
    input  wire        ALUSrc,
    input  wire        MemRead,
    input  wire        MemWrite,
    input  wire        Branch,
    input  wire [3:0]  ALUControl,
    input  wire [2:0]  WBSelect,
    input  wire [1:0]  PCSelect,
    input  wire        CsrEnable,
    input  wire        IsEcall,
    input  wire        IsEbreak,
    input  wire        IsMret,
    input  wire        IsWfi,
    input  wire        IsCustom,
    input  wire        IllegalInstr,

    // -------------------- Low-power control ------------------
    input  wire        cg_en,               // fine-grained clock gating
    input  wire        iso_en,              // operand isolation / read gating
    output wire        wfi_retire,          // WFI completes this cycle
    output wire        irq_pending,         // (mip & mie) != 0

    // -------------------- ECC (data memory side, in cpu_top) --
    output wire [1:0]  ecc_inject,          // CSR meccinj: errors for the next store
    input  wire        dmem_unc,            // uncorrectable error at the access address
    input  wire        dmem_corr,           // a corrected DMEM word was used

    // -------------------- SAPMU event pulses (observation only) --
    output wire        evt_ecc_corr_rf,     // register-file word scrubbed (= meccorr +1)
    output wire        evt_ecc_unc,         // exception 25 / 26 taken  (= meccunc +1)
    output wire        evt_sec,             // shadow-stack violation committed

    // -------------------- CSR port to cpu_power_ctrl ---------
    output wire [11:0] lp_csr_addr,
    output wire        lp_csr_we,
    output wire [31:0] lp_csr_wdata,
    input  wire        lp_csr_hit,
    input  wire [31:0] lp_csr_rdata,

    // -------------------- Debug ------------------------------
    output wire [31:0] current_pc,
    output wire [31:0] alu_result,
    output wire [31:0] immediate,
    output wire [31:0] write_back_data,
    output wire        branch_taken,
    output wire        reg_write_en,
    output wire        trap_taken,
    output wire        instr_retired,
    output wire        sec_fault            // return-address violation detected

);

// ============================================================
// INSTRUCTION FIELDS
// ============================================================

wire [4:0]  rs1    = instruction[19:15];
wire [4:0]  rs2    = instruction[24:20];
wire [4:0]  rd     = instruction[11:7];
wire [2:0]  funct3 = instruction[14:12];
wire [6:0]  opcode = instruction[6:0];


// ============================================================
// INTERNAL SIGNALS
// ============================================================

wire [31:0] pc_plus4;
wire [31:0] pc_target;          // PC + imm (branch / JAL)
wire [31:0] jalr_target;
wire [31:0] flow_next_pc;       // next PC without traps
wire        pc_redirect;
wire [31:0] next_pc;

wire [31:0] rs1_data;
wire [31:0] rs2_data;
wire [31:0] rs1_raw;
wire [31:0] rs2_raw;
wire [31:0] rs3_raw;
wire [31:0] rs3_data;
wire [31:0] custom_result;
wire        custom_stall;
wire [31:0] alu_A;
wire [31:0] alu_B;
wire        alu_zero;

wire [31:0] load_data;
wire        misaligned_load;
wire        misaligned_store;

wire [31:0] csr_rdata;
wire        csr_illegal;
wire        interrupt_taken;
wire [31:0] trap_target;
wire [31:0] mepc;

wire        stall;
reg         bus_busy;

wire        sec_fault_trap;
wire        sec_csr_hit;
wire [31:0] sec_csr_rdata;
wire        csr_wr_en;
wire [31:0] csr_wr_data;


// ============================================================
// PROGRAM COUNTER
// ============================================================

pc pc_unit (

    .clk        (clk),
    .reset      (reset),
    .enable     (!stall),
    .next_pc    (next_pc),
    .current_pc (current_pc)

);

assign imem_addr = current_pc;
assign pc_plus4  = current_pc + 32'd4;


// ============================================================
// IMMEDIATE GENERATOR
// ============================================================

immediate_generator imm_unit (

    .instruction (instruction),
    .immediate   (immediate)

);


// ============================================================
// REGISTER FILE
// ============================================================

wire rf_unc1, rf_unc2, rf_unc3, rf_scrub;

reg_file #(

    .LOW_POWER  (LOW_POWER),
    .ECC        (ECC)

) regfile_unit (

    .clk        (clk),
    .reset      (reset),
    .cg_en      (cg_en),
    .rs1        (rs1),
    .rs2        (rs2),
    .rd         (rd),
    .write_data (write_back_data),
    .RegWrite   (reg_write_en),
    .read_data1 (rs1_raw),
    .read_data2 (rs2_raw),
    .rs3        (rd),
    .read_data3 (rs3_raw),
    .unc1       (rf_unc1),
    .unc2       (rf_unc2),
    .unc3       (rf_unc3),
    .scrub      (rf_scrub)

);

// ------------------------------------------------------------
// LOW-POWER (5): REGISTER-FILE READ GATING
// rs1 is read by R/I-type, loads, stores, branches, JALR and the
// register forms of the CSR instructions; rs2 only by R-type,
// stores and branches. An unused port outputs 0, so the long read
// buses and everything behind them do not switch.
// ------------------------------------------------------------
wire rs1_used = (opcode == `OPCODE_RTYPE) || (opcode == `OPCODE_ITYPE)  ||
                (opcode == `OPCODE_LOAD)  || (opcode == `OPCODE_STORE)  ||
                (opcode == `OPCODE_BRANCH)|| (opcode == `OPCODE_JALR)   ||
                (CsrEnable && !funct3[2]) || IsCustom;
wire rs2_used = (opcode == `OPCODE_RTYPE) || (opcode == `OPCODE_STORE)  ||
                (opcode == `OPCODE_BRANCH)|| (IsCustom && funct3 != 3'b010);
wire rs3_used = IsCustom && funct3 == 3'b000;          // MAC accumulator

wire iso = LOW_POWER && iso_en;

assign rs1_data = (iso && !rs1_used) ? 32'b0 : rs1_raw;
assign rs2_data = (iso && !rs2_used) ? 32'b0 : rs2_raw;
assign rs3_data = (iso && !rs3_used) ? 32'b0 : rs3_raw;

// ------------------------------------------------------------
// LOW-POWER (6): OPERAND ISOLATION
// Blocks the current instruction does not use get constant inputs.
//   ALU      : R/I-type, load/store address, JALR, AUIPC
//   branch   : branches only
//   PC adder : branches and JAL only
//   store data / CSR source : stores / CSR instructions only
// ------------------------------------------------------------
wire alu_used = (opcode == `OPCODE_RTYPE) || (opcode == `OPCODE_ITYPE) ||
                (opcode == `OPCODE_LOAD)  || (opcode == `OPCODE_STORE) ||
                (opcode == `OPCODE_JALR)  || (opcode == `OPCODE_AUIPC);

wire iso_alu    = iso && !alu_used;
wire iso_branch = iso && !Branch;
wire iso_target = iso && !(Branch || PCSelect == `PC_JAL);
wire iso_store  = iso && !MemWrite;
wire iso_csr    = iso && !CsrEnable;

wire [31:0] alu_A_raw, alu_B_raw;
wire [31:0] br_rs1   = iso_branch ? 32'b0 : rs1_data;
wire [31:0] br_rs2   = iso_branch ? 32'b0 : rs2_data;
wire [31:0] st_data  = iso_store  ? 32'b0 : rs2_data;
wire [31:0] csr_src  = iso_csr    ? 32'b0 : rs1_data;
wire [31:0] tgt_imm  = iso_target ? 32'b0 : immediate;

assign alu_A = iso_alu ? 32'b0 : alu_A_raw;
assign alu_B = iso_alu ? 32'b0 : alu_B_raw;


// ============================================================
// ALU
// ============================================================

alu_operand_mux operand_mux (

    .rs1_data  (rs1_data),
    .rs2_data  (rs2_data),
    .pc        (current_pc),
    .immediate (immediate),
    .ALUSrcA   (ALUSrcA),
    .ALUSrc    (ALUSrc),
    .alu_A     (alu_A_raw),
    .alu_B     (alu_B_raw)

);

alu alu_unit (

    .A          (alu_A),
    .B          (alu_B),
    .ALUControl (ALUControl),
    .Result     (alu_result),
    .Zero       (alu_zero)

);


// ============================================================
// BRANCH UNIT + NEXT PC
// ============================================================

branch_unit branch_unit_inst (

    .rs1_data     (br_rs1),
    .rs2_data     (br_rs2),
    .funct3       (funct3),
    .Branch       (Branch),
    .branch_taken (branch_taken)

);

assign pc_target   = current_pc + tgt_imm;
assign jalr_target = {alu_result[31:1], 1'b0};     // (rs1 + imm) & ~1

pc_select_mux pc_mux (

    .PCSelect      (PCSelect),
    .branch_taken  (branch_taken),
    .pc_plus4      (pc_plus4),
    .branch_target (pc_target),
    .jal_target    (pc_target),
    .jalr_target   (jalr_target),
    .next_pc       (flow_next_pc),
    .pc_redirect   (pc_redirect)

);

// No compressed instructions: jump targets must be 4-byte aligned
wire misaligned_target = pc_redirect && (flow_next_pc[1:0] != 2'b00);

// ------------------------------------------------------------
// Call / return detection (RISC-V return-address convention:
// link registers are x1 = ra and x5 = t0)
//   call   : JAL / JALR that writes a link register
//   return : JALR that jumps through a link register and does
//            not itself write a link register (e.g. "ret")
// ------------------------------------------------------------
wire rd_is_link  = (rd  == 5'd1) || (rd  == 5'd5);
wire rs1_is_link = (rs1 == 5'd1) || (rs1 == 5'd5);

wire is_call = ((PCSelect == `PC_JAL) || (PCSelect == `PC_JALR)) && rd_is_link;
wire is_ret  =  (PCSelect == `PC_JALR) && rs1_is_link && !rd_is_link;


// ============================================================
// LOAD / STORE UNIT
// ============================================================

load_store_unit lsu (

    .addr             (alu_result),
    .funct3           (funct3),
    .store_data       (st_data),
    .MemRead          (MemRead),
    .MemWrite         (MemWrite),
    .bus_rdata        (dbus_rdata),
    .bus_wdata        (dbus_wdata),
    .bus_wstrb        (dbus_wstrb),
    .load_data        (load_data),
    .misaligned_load  (misaligned_load),
    .misaligned_store (misaligned_store)

);


// ============================================================
// ECC: uncorrectable errors, error counters, error injection
//
//   exception 25: a register the instruction READS has a double-bit
//                 error (a corrupted register that is not used does
//                 not stop the program)
//   exception 26: a load, or a byte/half store (read-modify-write),
//                 hits a DMEM word with a double-bit error
//
//   CSRs  0x7C2 meccinj  RW [1:0] 01 / 10 = flip 1 / 2 bits of the word
//                            written by the next DMEM store (self-test);
//                            clears itself after that store
//         0xFC7 meccorr  RO number of corrected single-bit errors
//         0xFC8 meccunc  RO number of uncorrectable errors (25 / 26 taken)
// ============================================================

// ============================================================
// MEMORY PROTECTION (PMP): checks the fetch address (PC) and the
// load / store address (ALU result) against the locked regions
// ============================================================

wire        pmp_x_fault, pmp_r_fault, pmp_w_fault;
wire        pmp_csr_hit;
wire [31:0] pmp_csr_rdata;

pmp_unit #(

    .PMP        (PMP)

) pmp_inst (

    .clk        (clk),
    .reset      (reset),
    .csr_addr   (instruction[31:20]),
    .csr_we     (csr_wr_en),
    .csr_wdata  (csr_wr_data),
    .csr_hit    (pmp_csr_hit),
    .csr_rdata  (pmp_csr_rdata),
    .fetch_addr (current_pc),
    .data_addr  (alu_result),
    .x_fault    (pmp_x_fault),
    .r_fault    (pmp_r_fault),
    .w_fault    (pmp_w_fault)

);

reg        exception;                    // (exception detection below)
reg [4:0]  exc_cause;
reg [31:0] exc_tval;

wire        ecc_reg_unc = ECC && ((rf_unc1 && rs1_used) || (rf_unc2 && rs2_used) ||
                                  (rf_unc3 && rs3_used));
wire [4:0]  ecc_reg_num = (rf_unc1 && rs1_used) ? rs1 :
                          (rf_unc2 && rs2_used) ? rs2 : rd;

wire        dmem_region = (alu_result[31:28] == `DMEM_BASE_NIBBLE);
wire        ecc_mem_unc = ECC && dmem_unc && dmem_region &&
                          (MemRead || (MemWrite && funct3[1:0] != 2'b10));

reg  [1:0]  meccinj;
reg  [31:0] mecc_corr;
reg  [31:0] mecc_unc;

assign ecc_inject = meccinj;

wire ecc_csr_hit = ECC && (instruction[31:20] == `CSR_MECCINJ ||
                           instruction[31:20] == `CSR_MECCCORR ||
                           instruction[31:20] == `CSR_MECCUNC);
wire [31:0] ecc_csr_rdata = (instruction[31:20] == `CSR_MECCINJ)  ? {30'b0, meccinj} :
                            (instruction[31:20] == `CSR_MECCCORR) ? mecc_corr : mecc_unc;

wire ecc_trap = trap_taken && !interrupt_taken &&
                (exc_cause == `EXC_ECC_REG || exc_cause == `EXC_ECC_MEM);

always @(posedge clk) begin
    if (reset || !ECC) begin
        meccinj   <= 2'b0;
        mecc_corr <= 32'b0;
        mecc_unc  <= 32'b0;
    end
    else begin
        mecc_corr <= mecc_corr + (rf_scrub ? 32'd1 : 32'd0) + (dmem_corr ? 32'd1 : 32'd0);
        if (ecc_trap)
            mecc_unc <= mecc_unc + 32'd1;
        if (csr_wr_en && instruction[31:20] == `CSR_MECCINJ)
            meccinj <= csr_wr_data[1:0];
        else if (dbus_we && dmem_region)
            meccinj <= 2'b00;                    // injected into this store
    end
end


// ============================================================
// EXCEPTION DETECTION
// ============================================================

always @(*) begin

    exception = 1'b1;
    exc_tval  = 32'b0;
    exc_cause = `EXC_ILLEGAL_INSTR;

    if (pmp_x_fault) begin
        exc_cause = `EXC_INSTR_ACCESS;        // PMP: no execute permission
        exc_tval  = current_pc;
    end
    else if (IllegalInstr || csr_illegal) begin
        exc_cause = `EXC_ILLEGAL_INSTR;
        exc_tval  = instruction;
    end
    else if (IsEcall) begin
        exc_cause = `EXC_ECALL_M;
    end
    else if (IsEbreak) begin
        exc_cause = `EXC_BREAKPOINT;
        exc_tval  = current_pc;
    end
    else if (ecc_reg_unc) begin
        exc_cause = `EXC_ECC_REG;             // uncorrectable register error
        exc_tval  = {27'b0, ecc_reg_num};     // which register
    end
    else if (sec_fault_trap) begin
        exc_cause = `EXC_SECURITY;            // return-address violation
        exc_tval  = flow_next_pc;             // where the return wanted to go
    end
    else if (misaligned_target) begin
        exc_cause = `EXC_INSTR_MISALIGNED;
        exc_tval  = flow_next_pc;
    end
    else if (misaligned_load) begin
        exc_cause = `EXC_LOAD_MISALIGNED;
        exc_tval  = alu_result;
    end
    else if (misaligned_store) begin
        exc_cause = `EXC_STORE_MISALIGNED;
        exc_tval  = alu_result;
    end
    else if (MemRead && pmp_r_fault) begin
        exc_cause = `EXC_LOAD_ACCESS;         // PMP: no read permission
        exc_tval  = alu_result;
    end
    else if (MemWrite && pmp_w_fault) begin
        exc_cause = `EXC_STORE_ACCESS;        // PMP: no write permission
        exc_tval  = alu_result;
    end
    else if (ecc_mem_unc) begin
        exc_cause = `EXC_ECC_MEM;             // uncorrectable DMEM error
        exc_tval  = alu_result;               // address
    end
    else begin
        exception = 1'b0;
    end

end


// ============================================================
// CSR UNIT (CSRs, traps, interrupts)
// ============================================================

csr_unit #(

    .LOW_POWER       (LOW_POWER)

) csr_inst (

    .clk             (clk),
    .reset           (reset),
    .cg_en           (cg_en),

    .csr_en          (CsrEnable),
    .csr_funct3      (funct3),
    .csr_addr        (instruction[31:20]),
    .csr_zimm        (rs1),
    .rs1_data        (csr_src),
    .csr_rdata       (csr_rdata),
    .csr_illegal     (csr_illegal),

    .ext_csr_hit     (sec_csr_hit || lp_csr_hit || ecc_csr_hit || pmp_csr_hit),
    .ext_csr_rdata   (sec_csr_hit ? sec_csr_rdata :
                      lp_csr_hit  ? lp_csr_rdata  :
                      ecc_csr_hit ? ecc_csr_rdata : pmp_csr_rdata),
    .csr_wr_en       (csr_wr_en),
    .csr_wr_data     (csr_wr_data),

    .exception       (exception),
    .exc_cause       (exc_cause),
    .exc_tval        (exc_tval),
    .mret            (IsMret),
    .instr_retire    (instr_retired),
    .pc              (current_pc),

    .irq_external    (irq_external),
    .irq_timer       (irq_timer),
    .irq_software    (irq_software),
    .irq_allow       (!bus_busy),

    .trap_taken      (trap_taken),
    .interrupt_taken (interrupt_taken),
    .trap_target     (trap_target),
    .mepc_out        (mepc),
    .irq_pending_any (irq_pending)

);

assign lp_csr_addr  = instruction[31:20];
assign lp_csr_we    = csr_wr_en;
assign lp_csr_wdata = csr_wr_data;


// ============================================================
// SECURITY UNIT (hardware shadow stack)
// ============================================================

wire sec_trap_taken = trap_taken && !interrupt_taken && (exc_cause == `EXC_SECURITY);

// LOW-POWER (3): the shadow stack only changes on calls, returns and
// writes of its CSR -> its clock is gated off on every other cycle
wire sec_clk;

clock_gate #(

    .ENABLE (LOW_POWER)

) sec_cg (

    .clk  (clk),
    .en   (!cg_en || reset || is_call || is_ret || csr_wr_en),
    .gclk (sec_clk)

);

generate
if (SECURITY == 0) begin : no_security

    assign sec_fault_trap = 1'b0;
    assign sec_fault      = 1'b0;
    assign sec_csr_hit    = 1'b0;
    assign sec_csr_rdata  = 32'b0;

end
else begin : sec

security_unit #(

    .DEPTH (16)

) security_inst (

    .clk            (sec_clk),
    .reset          (reset),

    .is_call        (is_call),
    .is_ret         (is_ret),
    .call_link      (pc_plus4),
    .ret_target     (flow_next_pc),

    .instr_retired  (instr_retired),
    .sec_trap_taken (sec_trap_taken),

    .fault_trap     (sec_fault_trap),
    .fault_detect   (sec_fault),

    .csr_addr       (instruction[31:20]),
    .csr_we         (csr_wr_en),
    .csr_wdata      (csr_wr_data),
    .csr_hit        (sec_csr_hit),
    .csr_rdata      (sec_csr_rdata)

);

end
endgenerate


// ============================================================
// DATA BUS + STALL
//
// The access is cancelled if the instruction traps.
// stall = access in progress and device not ready yet.
// While stalled, interrupts are held off (bus_busy) so a
// started peripheral transaction is never abandoned.
// ============================================================

assign dbus_addr = alu_result;
assign dbus_we   = MemWrite && !trap_taken;
assign dbus_re   = MemRead  && !trap_taken;

assign stall     = ((dbus_we || dbus_re) && !dbus_ready) || custom_stall;

always @(posedge clk) begin

    if (reset)
        bus_busy <= 1'b0;
    else
        bus_busy <= stall;

end


// ============================================================
// CUSTOM INSTRUCTION UNIT (mac, crc16, isqrt, min/max)
// ISQRT takes 17 cycles: custom_stall freezes the core like a slow
// bus access (and holds off interrupts via bus_busy).
// ============================================================

custom_unit #(

    .LOW_POWER  (LOW_POWER)

) custom_inst (

    .clk        (clk),
    .reset      (reset),
    .cg_en      (cg_en),
    .iso_en     (iso),
    .valid      (IsCustom),
    .funct3     (funct3),
    .funct7_0   (instruction[25]),
    .a          (rs1_data),
    .b          (rs2_data),
    .c          (rs3_data),
    .trap_taken (trap_taken),
    .result     (custom_result),
    .stall      (custom_stall)

);


// ============================================================
// WRITE-BACK
// ============================================================

wb_mux wb_unit (

    .WBSelect        (WBSelect),
    .alu_result      (alu_result),
    .mem_data        (load_data),
    .pc_plus4        (pc_plus4),
    .immediate       (immediate),
    .csr_data        (csr_rdata),
    .custom_data     (custom_result),
    .write_back_data (write_back_data)

);

assign instr_retired = !trap_taken && !stall;
assign wfi_retire    = IsWfi && instr_retired;
assign reg_write_en  = RegWrite && instr_retired;

// ------------------------------------------------------------
// SAPMU event pulses: copies of conditions that already exist here
// (the same terms that update meccorr / meccunc / msecfaults), so the
// adaptive controller observes the faults without changing how they
// are handled. Valid on core clock edges.
// ------------------------------------------------------------
assign evt_ecc_corr_rf = rf_scrub;
assign evt_ecc_unc     = ecc_trap;
assign evt_sec         = sec_fault && (instr_retired || sec_trap_taken);


// ============================================================
// FINAL NEXT-PC SELECTION
// ============================================================

assign next_pc = trap_taken ? trap_target :
                 IsMret     ? mepc        :
                              flow_next_pc;

endmodule
