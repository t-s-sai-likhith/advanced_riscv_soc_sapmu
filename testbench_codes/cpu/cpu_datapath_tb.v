`timescale 1ns / 1ps

// ============================================================
// UNIT TEST: cpu_datapath  (driven by the real cpu_control)
//
// The testbench plays the role of instruction memory and data
// memory, runs a short program and checks the register file:
//
//   0x00  addi x1, x0, 10
//   0x04  addi x2, x0, 20
//   0x08  add  x3, x1, x2         x3 = 30
//   0x0C  sw   x3, 0(x0)          mem[0] = 30
//   0x10  lw   x4, 0(x0)          x4 = 30
//   0x14  beq  x3, x4, skip       taken
//   0x18  addi x5, x0, 1          skipped -> x5 stays 0
//   0x1C  skip: addi x6, x0, 7
//   0x20  sub  x7, x1, x2         x7 = -10
//   0x24  jal  x8, end            x8 = 0x28
//   0x28  addi x9, x0, 1          skipped
//   0x2C  end: jal x0, end        loop forever
//
// The program is short, so the console shows a cycle-by-cycle
// execution trace (PC, instruction, register / memory write,
// branch decision) - this is the clearest way to see the
// datapath working.
// ============================================================

module cpu_datapath_tb;

`include "tb_report.vh"

reg clk = 0;
reg reset;

always #5 clk = ~clk;

// ------------------------------------------------------------
// Program (instruction memory model)
// ------------------------------------------------------------

reg [31:0] program [0:11];
reg [8*24-1:0] asm [0:11];

initial begin
    program[0]  = 32'h00a00093;  asm[0]  = "addi x1, x0, 10";
    program[1]  = 32'h01400113;  asm[1]  = "addi x2, x0, 20";
    program[2]  = 32'h002081b3;  asm[2]  = "add  x3, x1, x2";
    program[3]  = 32'h00302023;  asm[3]  = "sw   x3, 0(x0)";
    program[4]  = 32'h00002203;  asm[4]  = "lw   x4, 0(x0)";
    program[5]  = 32'h00418463;  asm[5]  = "beq  x3, x4, skip";
    program[6]  = 32'h00100293;  asm[6]  = "addi x5, x0, 1";
    program[7]  = 32'h00700313;  asm[7]  = "skip: addi x6, x0, 7";
    program[8]  = 32'h402083b3;  asm[8]  = "sub  x7, x1, x2";
    program[9]  = 32'h0080046f;  asm[9]  = "jal  x8, end";
    program[10] = 32'h00100493;  asm[10] = "addi x9, x0, 1";
    program[11] = 32'h0000006f;  asm[11] = "end: jal x0, end";
end

wire [31:0] imem_addr;
wire [31:0] instruction = program[imem_addr[5:2]];

// ------------------------------------------------------------
// Data memory model (one word is enough for this program)
// ------------------------------------------------------------

reg  [31:0] mem_word;
wire [31:0] dbus_addr, dbus_wdata;
wire [3:0]  dbus_wstrb;
wire        dbus_we, dbus_re;

always @(posedge clk)
    if (dbus_we) mem_word <= dbus_wdata;

// ------------------------------------------------------------
// Control unit + datapath
// ------------------------------------------------------------

wire        RegWrite, ALUSrcA, ALUSrc, MemRead, MemWrite, Branch;
wire [3:0]  ALUControl;
wire [2:0]  WBSelect;
wire [1:0]  PCSelect;
wire        CsrEnable, IsEcall, IsEbreak, IsMret, IllegalInstr;

wire IsWfi;
wire IsCustom;

cpu_control ctrl (
    .instruction(instruction),
    .RegWrite(RegWrite), .ALUSrcA(ALUSrcA), .ALUSrc(ALUSrc),
    .MemRead(MemRead), .MemWrite(MemWrite), .Branch(Branch),
    .ALUControl(ALUControl), .WBSelect(WBSelect), .PCSelect(PCSelect),
    .CsrEnable(CsrEnable), .IsEcall(IsEcall), .IsEbreak(IsEbreak),
    .IsMret(IsMret), .IsWfi(IsWfi), .IsCustom(IsCustom), .IllegalInstr(IllegalInstr)
);

wire [31:0] current_pc, alu_result, immediate, write_back_data;
wire        branch_taken, reg_write_en, trap_taken, instr_retired;

cpu_datapath dut (
    .clk(clk), .reset(reset),
    .imem_addr(imem_addr), .instruction(instruction),
    .dbus_addr(dbus_addr), .dbus_wdata(dbus_wdata), .dbus_wstrb(dbus_wstrb),
    .dbus_we(dbus_we), .dbus_re(dbus_re), .dbus_rdata(mem_word), .dbus_ready(1'b1),
    .irq_external(1'b0), .irq_timer(1'b0), .irq_software(1'b0),
    .RegWrite(RegWrite), .ALUSrcA(ALUSrcA), .ALUSrc(ALUSrc),
    .MemRead(MemRead), .MemWrite(MemWrite), .Branch(Branch),
    .ALUControl(ALUControl), .WBSelect(WBSelect), .PCSelect(PCSelect),
    .CsrEnable(CsrEnable), .IsEcall(IsEcall), .IsEbreak(IsEbreak),
    .IsMret(IsMret), .IsWfi(IsWfi), .IsCustom(IsCustom), .IllegalInstr(IllegalInstr),
    .cg_en(1'b1), .iso_en(1'b1), .lp_csr_hit(1'b0), .lp_csr_rdata(32'b0),
    .current_pc(current_pc), .alu_result(alu_result), .immediate(immediate),
    .write_back_data(write_back_data), .branch_taken(branch_taken),
    .reg_write_en(reg_write_en), .trap_taken(trap_taken), .instr_retired(instr_retired)
);

// ------------------------------------------------------------
// Execution trace: one line per executed instruction (sampled
// just before the clock edge that completes it)
// ------------------------------------------------------------
integer cyc = 0;
always @(reset)
    tb_event("RESET", reset ? "reset asserted (PC -> 0)" : "reset released - execution starts");

always @(negedge clk) if (!reset) begin
    cyc = cyc + 1;
    $fdisplay(tb_out, "  [%t] cycle %2d  PC=0x%02h  %08h  %s%0s%0s%0s%0s",
              $time, cyc, current_pc[7:0], instruction, asm[current_pc[5:2]],
              reg_write_en ? "" : "",
              (reg_write_en && instruction[11:7] != 0) ? "   -> reg write" : "",
              dbus_we ? "   -> memory write" : "",
              (Branch && branch_taken) ? "   -> branch TAKEN" : (Branch ? "   -> branch not taken" : ""));
    if (reg_write_en && instruction[11:7] != 0)
        $fdisplay(tb_out, "                                x%0d <= 0x%08h (%0d)", instruction[11:7], write_back_data, $signed(write_back_data));
    if (dbus_we)
        $fdisplay(tb_out, "                                mem[0x%08h] <= 0x%08h (%0d)", dbus_addr, dbus_wdata, dbus_wdata);
    if (dbus_re)
        $fdisplay(tb_out, "                                load from 0x%08h returns 0x%08h", dbus_addr, mem_word);
end

// ------------------------------------------------------------
// Checks
// ------------------------------------------------------------
reg [8*120-1:0] msg;

task expect_reg;
    input [4:0]  r;
    input [31:0] expected;
    input [8*40-1:0] why;
    begin
        $sformat(msg, "x%0d %0s", r, why);
        tb_check_eq(msg, dut.regfile_unit.registers[r], expected);
    end
endtask

initial begin
    tb_begin("cpu_datapath_tb", "cpu_datapath + cpu_control",
             "the single-cycle datapath runs a 12-instruction program (ALU ops, store, load, taken branch, JAL with link, endless loop); the register file, the memory word and the final PC are checked");
    tb_watchdog(100000);

    reset = 1;
    @(negedge clk); @(negedge clk);
    reset = 0;

    tb_test("Program execution trace",
            "12-instruction program fed by the testbench instruction memory, 15 clock cycles",
            "every instruction executes in one cycle; the branch and the JAL skip one instruction each");
    repeat (15) @(posedge clk);
    #1;
    tb_note("execution stopped after 15 cycles (the program ends in 'end: jal x0, end')");

    tb_test("Architectural state after the program",
            "register file, data word and PC after 15 cycles",
            "x1=10 x2=20 x3=30 x4=30 x5=0 x6=7 x7=-10 x8=0x28 x9=0, memory word = 30, PC = 0x2C");
    expect_reg(1, 32'd10,          "(addi)");
    expect_reg(2, 32'd20,          "(addi)");
    expect_reg(3, 32'd30,          "(add x1 + x2)");
    expect_reg(4, 32'd30,          "(lw of the stored word)");
    expect_reg(5, 32'd0,           "(skipped by BEQ)");
    expect_reg(6, 32'd7,           "(branch target)");
    expect_reg(7, 32'hFFFFFFF6,    "(10 - 20 = -10)");
    expect_reg(8, 32'h00000028,    "(JAL link address)");
    expect_reg(9, 32'd0,           "(skipped by JAL)");
    tb_check_eq("memory word (sw x3)", mem_word, 32'd30);
    tb_check_eq("PC (spinning at 'end')", current_pc, 32'h2C);

    tb_finish;
end

endmodule
