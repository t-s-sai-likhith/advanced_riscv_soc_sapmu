`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// CSR UNIT  (Machine-mode CSRs + Trap / Interrupt control)
//
// Implements the Zicsr instructions and the machine-mode
// trap mechanism of the RISC-V privileged spec:
//
//   Trap entry (exception or interrupt):
//     mepc   <= PC of the trapped instruction
//     mcause <= {interrupt, cause code}
//     mtval  <= faulting address / instruction / 0
//     MPIE   <= MIE,  MIE <= 0        (interrupts disabled)
//     PC     <= mtvec  (or mtvec.BASE + 4*cause if vectored)
//
//   MRET:
//     MIE    <= MPIE, MPIE <= 1
//     PC     <= mepc
//
// Interrupt is taken BEFORE the current instruction executes
// (the instruction is not executed and mepc points to it,
// so MRET re-executes it).
//
// Interrupt priority: external (11) > software (3) > timer (7)
//
// LOW-POWER (LOW_POWER = 1):
//   (9) mcountinhibit (standard CSR 0x320): [0] CY stops mcycle,
//       [2] IR stops minstret - the 64-bit counters stop switching
//   (3) fine-grained clock gating: the trap / control CSRs (mstatus,
//       mie, mtvec, mscratch, mepc, mcause, mtval, mcountinhibit) only
//       get a clock edge when a trap, MRET or CSR write updates them
//       (cg_en = mlpctl.CG_EN). Only the counters are clocked every cycle.
// ============================================================

module csr_unit #(

    parameter LOW_POWER = 1

) (

    input  wire        clk,
    input  wire        reset,
    input  wire        cg_en,          // fine-grained clock gating enabled

    // ------------------------ CSR instruction ----------------
    input  wire        csr_en,
    input  wire [2:0]  csr_funct3,
    input  wire [11:0] csr_addr,
    input  wire [4:0]  csr_zimm,       // rs1 field (also uimm)
    input  wire [31:0] rs1_data,

    output reg  [31:0] csr_rdata,
    output wire        csr_illegal,

    // ------------------------ Extra CSRs (security unit) ------
    input  wire        ext_csr_hit,
    input  wire [31:0] ext_csr_rdata,
    output wire        csr_wr_en,          // a CSR write happens this cycle
    output reg  [31:0] csr_wr_data,

    // ------------------------ Trap inputs --------------------
    input  wire        exception,
    input  wire [4:0]  exc_cause,
    input  wire [31:0] exc_tval,
    input  wire        mret,
    input  wire        instr_retire,
    input  wire [31:0] pc,

    // ------------------------ Interrupt lines ----------------
    input  wire        irq_external,
    input  wire        irq_timer,
    input  wire        irq_software,
    input  wire        irq_allow,      // 0 while a bus access is in flight

    // ------------------------ Trap outputs -------------------
    output wire        trap_taken,
    output wire        interrupt_taken,
    output wire [31:0] trap_target,
    output wire [31:0] mepc_out,
    output wire        irq_pending_any // (mip & mie) != 0 : WFI wake-up

);

// ============================================================
// CSR REGISTERS
// ============================================================

reg        mstatus_mie;
reg        mstatus_mpie;
reg [31:0] mie;          // only bits 11, 7, 3 are writable
reg [31:0] mtvec;
reg [31:0] mscratch;
reg [31:0] mepc;
reg [31:0] mcause;
reg [31:0] mtval;
reg [63:0] mcycle;
reg [63:0] minstret;
reg [2:0]  mcountinhibit;      // [0] CY  [2] IR  ([1] TM is hardwired 0)

localparam [31:0] MIE_MASK = 32'h0000_0888;

// misa: MXL = 1 (32-bit), extension 'I'
localparam [31:0] MISA_VALUE = 32'h4000_0100;

wire [31:0] mstatus = {19'b0, 2'b11, 3'b0, mstatus_mpie, 3'b0, mstatus_mie, 3'b0};
wire [31:0] mip     = {20'b0, irq_external, 3'b0, irq_timer, 3'b0, irq_software, 3'b0};


// ============================================================
// CSR READ + ADDRESS CHECK
// ============================================================

reg csr_exists;

always @(*) begin

    csr_exists = 1'b1;

    case (csr_addr)

        `CSR_MSTATUS:   csr_rdata = mstatus;
        `CSR_MISA:      csr_rdata = MISA_VALUE;
        `CSR_MIE:       csr_rdata = mie;
        `CSR_MTVEC:     csr_rdata = mtvec;
        `CSR_MSCRATCH:  csr_rdata = mscratch;
        `CSR_MEPC:      csr_rdata = mepc;
        `CSR_MCAUSE:    csr_rdata = mcause;
        `CSR_MTVAL:     csr_rdata = mtval;
        `CSR_MIP:       csr_rdata = mip;

        `CSR_MCYCLE,
        `CSR_CYCLE:     csr_rdata = mcycle[31:0];
        `CSR_MCYCLEH,
        `CSR_CYCLEH:    csr_rdata = mcycle[63:32];
        `CSR_MINSTRET,
        `CSR_INSTRET:   csr_rdata = minstret[31:0];
        `CSR_MINSTRETH,
        `CSR_INSTRETH:  csr_rdata = minstret[63:32];

        `CSR_MCOUNTINHIBIT: begin
            csr_rdata  = {29'b0, mcountinhibit};
            csr_exists = (LOW_POWER != 0);
        end

        `CSR_MVENDORID,
        `CSR_MARCHID,
        `CSR_MIMPID,
        `CSR_MHARTID:   csr_rdata = 32'b0;

        default: begin
            csr_rdata  = ext_csr_rdata;     // security-unit CSRs
            csr_exists = ext_csr_hit;
        end

    endcase

end


// ============================================================
// CSR WRITE VALUE
//
// funct3[2] = 1 -> immediate form (uses zimm instead of rs1)
// funct3[1:0]: 01 = RW, 10 = RS (set bits), 11 = RC (clear)
//
// CSRRS / CSRRC with rs1 = x0 (or zimm = 0) do NOT write.
// ============================================================

wire [31:0] csr_src   = csr_funct3[2] ? {27'b0, csr_zimm} : rs1_data;

wire        csr_wreq  = csr_en && (csr_funct3[1:0] == 2'b01 || csr_zimm != 5'd0);

always @(*) begin

    case (csr_funct3[1:0])
        2'b01:   csr_wr_data = csr_src;                 // RW
        2'b10:   csr_wr_data = csr_rdata |  csr_src;    // RS
        2'b11:   csr_wr_data = csr_rdata & ~csr_src;    // RC
        default: csr_wr_data = csr_rdata;
    endcase

end

wire [31:0] csr_wdata = csr_wr_data;

// Unknown CSR, or a write to a read-only CSR (addr[11:10] = 11)
assign csr_illegal = csr_en && (!csr_exists ||
                               (csr_wreq && csr_addr[11:10] == 2'b11));


// ============================================================
// INTERRUPT DETECTION
// ============================================================

wire [31:0] irq_pending = mip & mie;

assign irq_pending_any = (irq_pending != 32'b0);

assign interrupt_taken = irq_allow && mstatus_mie && (irq_pending != 32'b0);

reg [4:0] irq_cause;

always @(*) begin

    if      (irq_pending[11]) irq_cause = `IRQ_M_EXTERNAL;
    else if (irq_pending[3])  irq_cause = `IRQ_M_SOFTWARE;
    else                      irq_cause = `IRQ_M_TIMER;

end


// ============================================================
// TRAP CONTROL
// ============================================================

assign trap_taken = interrupt_taken || exception;

wire [31:0] mtvec_base = {mtvec[31:2], 2'b00};

// Vectored mode (mtvec[0] = 1) applies to interrupts only
assign trap_target = (interrupt_taken && mtvec[0]) ?
                     mtvec_base + {25'b0, irq_cause, 2'b00} :
                     mtvec_base;

assign mepc_out = mepc;

wire csr_write = csr_wreq && !trap_taken;

assign csr_wr_en = csr_write;


// ============================================================
// SEQUENTIAL CSR UPDATE
// ============================================================

// ---------------- counters (clocked every core cycle) ----------------
wire cnt_cy = !(LOW_POWER && mcountinhibit[0]);
wire cnt_ir = !(LOW_POWER && mcountinhibit[2]);

always @(posedge clk) begin

    if (reset) begin
        mcycle   <= 64'b0;
        minstret <= 64'b0;
    end

    else begin

        // Free-running counters (a CSR write below overrides one half)
        if (cnt_cy)
            mcycle <= mcycle + 64'd1;

        if (instr_retire && cnt_ir)
            minstret <= minstret + 64'd1;

        if (csr_write && !trap_taken) begin
            case (csr_addr)
                `CSR_MCYCLE:    mcycle[31:0]    <= csr_wdata;
                `CSR_MCYCLEH:   mcycle[63:32]   <= csr_wdata;
                `CSR_MINSTRET:  minstret[31:0]  <= csr_wdata;
                `CSR_MINSTRETH: minstret[63:32] <= csr_wdata;
                default: ;
            endcase
        end

    end

end

// ---------------- control CSRs (clock-gated: only on updates) ----------------
wire ctl_clk;

clock_gate #(

    .ENABLE (LOW_POWER)

) ctl_cg (

    .clk  (clk),
    .en   (!cg_en || reset || trap_taken || mret || csr_write),
    .gclk (ctl_clk)

);

always @(posedge ctl_clk) begin

    if (reset) begin

        mstatus_mie   <= 1'b0;
        mstatus_mpie  <= 1'b0;
        mie           <= 32'b0;
        mtvec         <= 32'b0;
        mscratch      <= 32'b0;
        mepc          <= 32'b0;
        mcause        <= 32'b0;
        mtval         <= 32'b0;
        mcountinhibit <= 3'b0;

    end

    else if (trap_taken) begin

        mepc         <= pc;
        mcause       <= interrupt_taken ? {1'b1, 26'b0, irq_cause}
                                        : {27'b0, exc_cause};
        mtval        <= interrupt_taken ? 32'b0 : exc_tval;
        mstatus_mpie <= mstatus_mie;
        mstatus_mie  <= 1'b0;

    end

    else if (mret) begin

        mstatus_mie  <= mstatus_mpie;
        mstatus_mpie <= 1'b1;

    end

    else if (csr_write) begin

        case (csr_addr)

            `CSR_MSTATUS: begin
                mstatus_mie  <= csr_wdata[3];
                mstatus_mpie <= csr_wdata[7];
            end

            `CSR_MIE:          mie           <= csr_wdata & MIE_MASK;
            `CSR_MTVEC:        mtvec         <= {csr_wdata[31:2], 1'b0, csr_wdata[0]};
            `CSR_MSCRATCH:     mscratch      <= csr_wdata;
            `CSR_MEPC:         mepc          <= {csr_wdata[31:2], 2'b00};
            `CSR_MCAUSE:       mcause        <= csr_wdata;
            `CSR_MTVAL:        mtval         <= csr_wdata;
            `CSR_MCOUNTINHIBIT: mcountinhibit <= {csr_wdata[2], 1'b0, csr_wdata[0]};

            default: ;      // misa, mip, counters: see above / ignored (WARL)

        endcase

    end

end

endmodule
