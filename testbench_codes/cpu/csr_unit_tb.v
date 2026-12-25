`timescale 1ns / 1ps
`include "cpu_parameters.vh"

// ============================================================
// UNIT TEST: csr_unit
//  - CSRRW / CSRRS / CSRRC and immediate forms
//  - read-only / unknown CSR -> csr_illegal
//  - exception entry: mepc, mcause, mtval, MIE/MPIE
//  - MRET restores MIE
//  - interrupts: enable masks, irq_allow, priority, vectored mtvec
//  - mcycle / minstret counting
// Key events (reset, trap entry with cause, MRET, every CSR
// instruction executed) are logged with their time.
// ============================================================

module csr_unit_tb;

`include "tb_report.vh"

reg         clk = 0;
reg         reset;

reg         csr_en;
reg  [2:0]  csr_funct3;
reg  [11:0] csr_addr;
reg  [4:0]  csr_zimm;
reg  [31:0] rs1_data;
wire [31:0] csr_rdata;
wire        csr_illegal;

reg         exception;
reg  [4:0]  exc_cause;
reg  [31:0] exc_tval;
reg         mret;
reg         instr_retire;
reg  [31:0] pc;

reg         irq_external, irq_timer, irq_software, irq_allow;

wire        trap_taken, interrupt_taken;
wire [31:0] trap_target, mepc_out;

csr_unit dut (
    .clk(clk), .reset(reset), .cg_en(1'b1),
    .csr_en(csr_en), .csr_funct3(csr_funct3), .csr_addr(csr_addr),
    .csr_zimm(csr_zimm), .rs1_data(rs1_data),
    .csr_rdata(csr_rdata), .csr_illegal(csr_illegal),
    .ext_csr_hit(1'b0), .ext_csr_rdata(32'b0), .csr_wr_en(), .csr_wr_data(),
    .exception(exception), .exc_cause(exc_cause), .exc_tval(exc_tval),
    .mret(mret), .instr_retire(instr_retire), .pc(pc),
    .irq_external(irq_external), .irq_timer(irq_timer),
    .irq_software(irq_software), .irq_allow(irq_allow),
    .trap_taken(trap_taken), .interrupt_taken(interrupt_taken),
    .trap_target(trap_target), .mepc_out(mepc_out)
);

always #5 clk = ~clk;

localparam RW = 3'b001, RS = 3'b010, RC = 3'b011, RWI = 3'b101, RSI = 3'b110, RCI = 3'b111;

function [8*9-1:0] csr_name;
    input [11:0] a;
    case (a)
        `CSR_MSTATUS:  csr_name = "mstatus  ";
        `CSR_MISA:     csr_name = "misa     ";
        `CSR_MIE:      csr_name = "mie      ";
        `CSR_MTVEC:    csr_name = "mtvec    ";
        `CSR_MSCRATCH: csr_name = "mscratch ";
        `CSR_MEPC:     csr_name = "mepc     ";
        `CSR_MCAUSE:   csr_name = "mcause   ";
        `CSR_MTVAL:    csr_name = "mtval    ";
        `CSR_MHARTID:  csr_name = "mhartid  ";
        `CSR_MCYCLE:   csr_name = "mcycle   ";
        `CSR_MINSTRET: csr_name = "minstret ";
        default:       csr_name = "(unknown)";
    endcase
endfunction

function [8*6-1:0] op_name;
    input [2:0] f;
    case (f)
        RW: op_name = "CSRRW "; RS: op_name = "CSRRS "; RC: op_name = "CSRRC ";
        RWI: op_name = "CSRRWI"; RSI: op_name = "CSRRSI"; RCI: op_name = "CSRRCI";
        default: op_name = "?     ";
    endcase
endfunction

// ---- key events ----
always @(reset)
    tb_event("RESET", reset ? "reset asserted" : "reset released");
always @(posedge clk) begin
    if (!reset && trap_taken)
        $fdisplay(tb_out, "  [%t] >> TRAP : %0s taken, pc=0x%08h -> trap_target=0x%08h%0s",
                  $time, interrupt_taken ? "INTERRUPT" : "EXCEPTION", pc, trap_target,
                  interrupt_taken ? (irq_external ? " (external)" : (irq_software ? " (software)" : " (timer)")) : "");
    if (!reset && mret)
        $fdisplay(tb_out, "  [%t] >> MRET : return to mepc=0x%08h", $time, mepc_out);
end

task expect_eq;
    input [31:0] got, expected;
    input [8*60-1:0] what;
    begin
        tb_check_eq(what, got, expected);
    end
endtask

task idle;
    begin
        csr_en = 0; exception = 0; mret = 0; instr_retire = 0;
        csr_funct3 = 0; csr_addr = 0; csr_zimm = 0; rs1_data = 0;
    end
endtask

// Execute one CSR instruction; returns the old value it read
task csr_op;
    input  [2:0]  f3;
    input  [11:0] a;
    input  [4:0]  zimm;
    input  [31:0] src;
    output [31:0] old;
    begin
        @(negedge clk);
        csr_en = 1; csr_funct3 = f3; csr_addr = a; csr_zimm = zimm; rs1_data = src;
        instr_retire = 1;
        #1 old = csr_rdata;
        if (f3[2])
            $fdisplay(tb_out, "  [%t] exec %s %s zimm=%0d        (old value read: 0x%08h)",
                      $time, op_name(f3), csr_name(a), zimm, old);
        else
            $fdisplay(tb_out, "  [%t] exec %s %s rs1=0x%08h%0s (old value read: 0x%08h)",
                      $time, op_name(f3), csr_name(a), src, (zimm == 0) ? " [rs1=x0]" : "", old);
        @(posedge clk); #1;
        idle;
    end
endtask

reg [31:0] v;
reg [31:0] t0, t1;

initial begin
    tb_begin("csr_unit_tb", "csr_unit",
             "machine-mode CSRs: CSR read/modify/write instructions, WARL fields, illegal accesses, exception entry (mepc/mcause/mtval/MIE/MPIE), MRET, interrupt masking / priority / vectored mtvec, mcycle and minstret");
    tb_watchdog(100000);

    idle;
    irq_external = 0; irq_timer = 0; irq_software = 0; irq_allow = 1;
    pc = 32'h00000100; exc_cause = 0; exc_tval = 0;
    reset = 1;
    @(negedge clk); @(negedge clk);
    reset = 0;

    // ---------------- reset values ----------------
    tb_test("Reset values",
            "read mstatus, misa, mtvec after reset",
            "mstatus = 0x1800 (MPP = 11), misa = 0x40000100 (RV32I), mtvec = 0");
    csr_addr = `CSR_MSTATUS; #1 expect_eq(csr_rdata, 32'h00001800, "mstatus reset (MPP=11)");
    csr_addr = `CSR_MISA;    #1 expect_eq(csr_rdata, 32'h40000100, "misa");
    csr_addr = `CSR_MTVEC;   #1 expect_eq(csr_rdata, 32'h0,        "mtvec reset");

    // ---------------- RW / RS / RC ----------------
    tb_test("CSRRW / CSRRS / CSRRC on mscratch",
            "RW 0x12345678, RS 0xF0, RC 0xFF00, RS with rs1 = x0",
            "set / clear bits; each instruction returns the old value; rs1 = x0 does not write");
    csr_op(RW,  `CSR_MSCRATCH, 5'd1, 32'h12345678, v);
    csr_op(RS,  `CSR_MSCRATCH, 5'd1, 32'h000000F0, v);
    expect_eq(v, 32'h12345678, "CSRRS returns old value");
    csr_op(RC,  `CSR_MSCRATCH, 5'd1, 32'h0000FF00, v);
    expect_eq(v, 32'h123456F8, "after CSRRS (bits 7:4 set)");
    csr_addr = `CSR_MSCRATCH; #1 expect_eq(csr_rdata, 32'h123400F8, "after CSRRC (bits 15:8 cleared)");

    csr_op(RS,  `CSR_MSCRATCH, 5'd0, 32'hFFFFFFFF, v);   // rs1 = x0: no write
    csr_addr = `CSR_MSCRATCH; #1 expect_eq(csr_rdata, 32'h123400F8, "CSRRS x0 does not write");

    tb_test("Immediate forms CSRRWI / CSRRSI / CSRRCI",
            "RWI 21, RSI 10, RCI 5 on mscratch",
            "21 | 10 = 31, 31 & ~5 = 26");
    csr_op(RWI, `CSR_MSCRATCH, 5'd21, 32'hDEAD, v);
    csr_op(RSI, `CSR_MSCRATCH, 5'd10, 32'hDEAD, v);
    csr_op(RCI, `CSR_MSCRATCH, 5'd5,  32'hDEAD, v);
    csr_addr = `CSR_MSCRATCH; #1 expect_eq(csr_rdata, 32'd26, "immediate forms");

    // mtvec bit 1 is forced to 0, mepc low bits forced to 0
    tb_test("mtvec WARL field",
            "write 0x203 to mtvec",
            "bit 1 forced to 0 -> 0x201 (vectored mode bit 0 kept)");
    csr_op(RW, `CSR_MTVEC, 5'd1, 32'h00000203, v);
    csr_addr = `CSR_MTVEC; #1 expect_eq(csr_rdata, 32'h00000201, "mtvec WARL");
    csr_op(RW, `CSR_MTVEC, 5'd1, 32'h00000200, v);
    tb_note("mtvec set back to 0x200 (direct mode) for the trap tests");

    // ---------------- illegal CSR accesses ----------------
    tb_test("Illegal CSR accesses",
            "read mhartid, write mhartid, read unknown CSR 0x7FF",
            "read of a read-only CSR is legal; a write to it or any unknown CSR raises csr_illegal");
    @(negedge clk);
    csr_en = 1; csr_funct3 = RS; csr_addr = `CSR_MHARTID; csr_zimm = 0;
    #1 expect_eq(csr_illegal, 0, "read of read-only CSR is legal");
    csr_funct3 = RW; csr_zimm = 5'd1;
    #1 expect_eq(csr_illegal, 1, "write to read-only CSR is illegal");
    csr_addr = 12'h7FF; csr_funct3 = RS; csr_zimm = 0;
    #1 expect_eq(csr_illegal, 1, "unknown CSR is illegal");
    idle;

    // ---------------- exception entry ----------------
    tb_test("Exception entry",
            "MIE = 1, illegal-instruction exception at pc 0x444 with tval 0xBADBAD00",
            "trap to mtvec 0x200; mepc = 0x444, mcause = 2, mtval saved, MIE -> 0, MPIE -> 1");
    csr_op(RSI, `CSR_MSTATUS, 5'd8, 0, v);                // MIE = 1
    @(negedge clk);
    exception = 1; exc_cause = `EXC_ILLEGAL_INSTR; exc_tval = 32'hBADBAD00; pc = 32'h00000444;
    #1 expect_eq(trap_taken, 1, "exception -> trap_taken");
    expect_eq(trap_target, 32'h00000200, "trap target = mtvec");
    @(posedge clk); #1;
    idle;
    csr_addr = `CSR_MEPC;    #1 expect_eq(csr_rdata, 32'h00000444, "mepc");
    csr_addr = `CSR_MCAUSE;  #1 expect_eq(csr_rdata, 32'd2,        "mcause (illegal instruction)");
    csr_addr = `CSR_MTVAL;   #1 expect_eq(csr_rdata, 32'hBADBAD00, "mtval");
    csr_addr = `CSR_MSTATUS; #1 expect_eq(csr_rdata, 32'h00001880, "MIE=0, MPIE=1 after trap");

    // ---------------- MRET ----------------
    tb_test("MRET",
            "mret = 1 for one cycle",
            "mepc_out = 0x444, MIE restored from MPIE");
    @(negedge clk);
    mret = 1;
    #1 expect_eq(mepc_out, 32'h00000444, "mepc_out for MRET");
    @(posedge clk); #1;
    idle;
    csr_addr = `CSR_MSTATUS; #1 expect_eq(csr_rdata, 32'h00001888, "MIE restored by MRET");

    // ---------------- CSR write suppressed when trapping ----------------
    tb_test("CSR write suppressed by a trap",
            "CSRRW mscratch <- 0 in the same cycle as an ECALL exception",
            "mscratch keeps 26 (the trapping instruction must not write)");
    @(negedge clk);
    csr_en = 1; csr_funct3 = RW; csr_addr = `CSR_MSCRATCH; csr_zimm = 1; rs1_data = 32'h0;
    exception = 1; exc_cause = `EXC_ECALL_M;
    @(posedge clk); #1;
    idle;
    csr_addr = `CSR_MSCRATCH; #1 expect_eq(csr_rdata, 32'd26, "no CSR write on trap");
    @(negedge clk); mret = 1; @(posedge clk); #1; idle;     // MIE back on

    // ---------------- interrupts ----------------
    tb_test("Interrupt enable masks and irq_allow",
            "external interrupt with mie = 0; then mie = 0xFFFFFFFF; irq_allow 0 / 1",
            "masked while MEIE = 0; only MEIE/MTIE/MSIE writable (0x888); held off by irq_allow = 0");
    @(negedge clk);
    irq_external = 1;
    tb_event("IRQ", "irq_external = 1 (mie still 0)");
    #1 expect_eq(interrupt_taken, 0, "masked by mie");
    idle;
    csr_op(RW, `CSR_MIE, 5'd1, 32'hFFFFFFFF, v);
    csr_addr = `CSR_MIE; #1 expect_eq(csr_rdata, 32'h00000888, "only MEIE/MTIE/MSIE writable");

    irq_allow = 0;
    #1 expect_eq(interrupt_taken, 0, "held off by irq_allow=0");
    irq_allow = 1;
    #1 expect_eq(interrupt_taken, 1, "external interrupt taken");

    // priority: external > software > timer
    tb_test("Interrupt priority and trap CSRs",
            "external + software + timer pending together, pc = 0x500",
            "external first (mcause 0x8000000B), mepc = 0x500, mtval = 0; then software (0x80000003) before timer");
    irq_timer = 1; irq_software = 1;
    tb_event("IRQ", "irq_timer = 1, irq_software = 1 (all three pending)");
    @(negedge clk); pc = 32'h00000500; @(posedge clk); #1;
    csr_addr = `CSR_MCAUSE; #1 expect_eq(csr_rdata, 32'h8000000B, "external has priority");
    csr_addr = `CSR_MEPC;   #1 expect_eq(csr_rdata, 32'h00000500, "mepc = interrupted pc");
    csr_addr = `CSR_MTVAL;  #1 expect_eq(csr_rdata, 32'h0,        "mtval = 0 for interrupt");
    #1 expect_eq(interrupt_taken, 0, "MIE cleared inside handler");

    @(negedge clk); mret = 1; irq_external = 0; @(posedge clk); #1; idle;
    @(negedge clk); @(posedge clk); #1;           // software taken now
    csr_addr = `CSR_MCAUSE; #1 expect_eq(csr_rdata, 32'h80000003, "software before timer");

    // vectored mode: timer -> base + 4*7
    tb_test("Vectored interrupt mode",
            "mtvec = 0x301 (base 0x300, vectored), only MTIE enabled, timer interrupt",
            "trap_target = base + 4 x cause = 0x300 + 4 x 7 = 0x31C");
    @(negedge clk); mret = 1; irq_software = 0; irq_timer = 0; @(posedge clk); #1; idle;
    csr_op(RW, `CSR_MTVEC, 5'd1, 32'h00000301, v);
    csr_op(RW, `CSR_MIE, 5'd1, 32'h00000080, v);
    irq_timer = 1;
    #1 expect_eq(trap_target, 32'h0000031C, "vectored timer target");
    irq_timer = 0;

    // ---------------- counters ----------------
    tb_test("Performance counters",
            "read mcycle before / after 10 clocks; minstret over 4 retired + 3 idle clocks",
            "mcycle advances by 10; minstret advances by 4 (retired instructions only)");
    csr_addr = `CSR_MCYCLE; #1 t0 = csr_rdata;
    repeat (10) @(posedge clk);
    #1 t1 = csr_rdata;
    $fdisplay(tb_out, "  mcycle: %0d -> %0d", t0, t1);
    expect_eq(t1 - t0, 10, "mcycle counts every clock");

    csr_addr = `CSR_MINSTRET; #1 t0 = csr_rdata;
    @(negedge clk); instr_retire = 1;
    repeat (4) @(posedge clk);
    #1 instr_retire = 0;
    repeat (3) @(posedge clk);
    #1 t1 = csr_rdata;
    $fdisplay(tb_out, "  minstret: %0d -> %0d", t0, t1);
    expect_eq(t1 - t0, 4, "minstret counts retired only");

    tb_finish;
end

endmodule
