`timescale 1ns / 1ps

// ============================================================
// CPU CONTROL UNIT
//
// main_control  : opcode-level decode + illegal detection
// alu_control   : funct3/funct7 -> ALU operation
// ============================================================

module cpu_control #(

    parameter CUSTOM_EXT = 1

) (

    input  wire [31:0] instruction,

    output wire        RegWrite,
    output wire        ALUSrcA,
    output wire        ALUSrc,

    output wire        MemRead,
    output wire        MemWrite,

    output wire        Branch,

    output wire [3:0]  ALUControl,

    output wire [2:0]  WBSelect,
    output wire [1:0]  PCSelect,

    output wire        CsrEnable,
    output wire        IsEcall,
    output wire        IsEbreak,
    output wire        IsMret,
    output wire        IsWfi,
    output wire        IsCustom,
    output wire        IllegalInstr

);

wire [1:0] ALUOp;

main_control #(

    .CUSTOM_EXT (CUSTOM_EXT)

) main_control_inst (

    .instruction  (instruction),

    .RegWrite     (RegWrite),
    .ALUSrcA      (ALUSrcA),
    .ALUSrc       (ALUSrc),

    .MemRead      (MemRead),
    .MemWrite     (MemWrite),

    .Branch       (Branch),

    .WBSelect     (WBSelect),
    .PCSelect     (PCSelect),
    .ALUOp        (ALUOp),

    .CsrEnable    (CsrEnable),
    .IsEcall      (IsEcall),
    .IsEbreak     (IsEbreak),
    .IsMret       (IsMret),
    .IsWfi        (IsWfi),
    .IsCustom     (IsCustom),
    .IllegalInstr (IllegalInstr)

);

alu_control alu_control_inst (

    .ALUOp      (ALUOp),
    .funct3     (instruction[14:12]),
    .funct7     (instruction[31:25]),

    .ALUControl (ALUControl)

);

endmodule
