`ifndef CPU_PARAMETERS_VH
`define CPU_PARAMETERS_VH

// ============================================================
// CPU PARAMETERS
// ============================================================

`define XLEN            32
`define INSTR_WIDTH     32
`define REG_COUNT       32
`define REG_ADDR_WIDTH  5

`define RESET_PC        32'h00000000


// ============================================================
// MEMORY MAP
// ============================================================

`define IMEM_BASE       32'h00000000    // Instruction memory (ROM)
`define DMEM_BASE       32'h20000000    // Data memory (RAM)
`define PERIPH_BASE     32'h40000000    // APB peripherals (Phase 2+)

`define DMEM_BASE_NIBBLE 4'h2           // addr[31:28] of DMEM region


// ============================================================
// RV32I OPCODES
// ============================================================

`define OPCODE_RTYPE    7'b0110011      // ADD, SUB, AND ...
`define OPCODE_ITYPE    7'b0010011      // ADDI, SLTI, SLLI ...
`define OPCODE_LOAD     7'b0000011      // LB, LH, LW, LBU, LHU
`define OPCODE_STORE    7'b0100011      // SB, SH, SW
`define OPCODE_BRANCH   7'b1100011      // BEQ, BNE, BLT ...
`define OPCODE_JAL      7'b1101111
`define OPCODE_JALR     7'b1100111
`define OPCODE_LUI      7'b0110111
`define OPCODE_AUIPC    7'b0010111
`define OPCODE_MISC_MEM 7'b0001111      // FENCE, FENCE.I
`define OPCODE_SYSTEM   7'b1110011      // ECALL, EBREAK, MRET, WFI, CSR*

// Reserved by the RISC-V spec for custom extensions:
// our application-specific instructions (custom_unit.v)
`define OPCODE_CUSTOM0  7'b0001011


// ============================================================
// FIXED SYSTEM INSTRUCTION ENCODINGS
// ============================================================

`define INSTR_ECALL     32'h00000073
`define INSTR_EBREAK    32'h00100073
`define INSTR_MRET      32'h30200073
`define INSTR_WFI       32'h10500073


// ============================================================
// ALU CONTROL
// ============================================================

`define ALU_ADD         4'b0000
`define ALU_SUB         4'b0001
`define ALU_AND         4'b0010
`define ALU_OR          4'b0011
`define ALU_XOR         4'b0100
`define ALU_SLL         4'b0101
`define ALU_SRL         4'b0110
`define ALU_SRA         4'b0111
`define ALU_SLT         4'b1000
`define ALU_SLTU        4'b1001


// ============================================================
// ALU OPERATION SELECT
// Main Control -> ALU Control
// ============================================================

`define ALUOP_ADD       2'b00
`define ALUOP_BRANCH    2'b01
`define ALUOP_RTYPE     2'b10
`define ALUOP_ITYPE     2'b11


// ============================================================
// WRITE-BACK SELECT
// ============================================================

`define WB_ALU          3'b000
`define WB_MEM          3'b001
`define WB_PC4          3'b010
`define WB_IMM          3'b011
`define WB_CSR          3'b100
`define WB_CUSTOM       3'b101      // custom instruction unit


// ============================================================
// NEXT-PC SELECT
// ============================================================

`define PC_PLUS4        2'b00
`define PC_BRANCH       2'b01
`define PC_JAL          2'b10
`define PC_JALR         2'b11


// ============================================================
// LOAD / STORE WIDTH (funct3)
// ============================================================

`define F3_BYTE         3'b000
`define F3_HALF         3'b001
`define F3_WORD         3'b010
`define F3_BYTE_U       3'b100
`define F3_HALF_U       3'b101


// ============================================================
// CSR ADDRESSES (Machine mode)
// ============================================================

`define CSR_MSTATUS     12'h300
`define CSR_MISA        12'h301
`define CSR_MIE         12'h304
`define CSR_MTVEC       12'h305
`define CSR_MSCRATCH    12'h340
`define CSR_MEPC        12'h341
`define CSR_MCAUSE      12'h342
`define CSR_MTVAL       12'h343
`define CSR_MIP         12'h344
`define CSR_MCYCLE      12'hB00
`define CSR_MINSTRET    12'hB02
`define CSR_MCYCLEH     12'hB80
`define CSR_MINSTRETH   12'hB82
`define CSR_CYCLE       12'hC00
`define CSR_INSTRET     12'hC02
`define CSR_CYCLEH      12'hC80
`define CSR_INSTRETH    12'hC82
`define CSR_MVENDORID   12'hF11
`define CSR_MARCHID     12'hF12
`define CSR_MIMPID      12'hF13
`define CSR_MHARTID     12'hF14

// ------------------------------------------------------------
// Security unit (hardware shadow stack) - custom CSRs
// 0x7C0-0x7FF = custom read/write, 0xFC0-0xFFF = custom read-only
// (address ranges reserved for custom use by the RISC-V spec)
// ------------------------------------------------------------
`define CSR_MSECCTL     12'h7C0     // RW : [0] enable [1] trap_on_fault [2] clear (W1)
`define CSR_MSECSTAT    12'hFC0     // RO : [7:0] depth  [8] overflowed  [31:16] lost entries
`define CSR_MSECFAULTS  12'hFC1     // RO : number of violations detected
`define CSR_MSECEXP     12'hFC2     // RO : expected return address (last violation)
`define CSR_MSECGOT     12'hFC3     // RO : attempted return address (last violation)

// ------------------------------------------------------------
// Low-power CPU (LOW_POWER = 1) - see cpu_power_ctrl.v
// ------------------------------------------------------------
`define CSR_MCOUNTINHIBIT 12'h320   // RW : [0] CY stop mcycle  [2] IR stop minstret (standard CSR)
`define CSR_MLPCTL      12'h7C1     // RW : [0] SLEEP_EN [1] CG_EN [2] ISO_EN [5:4] DIV
`define CSR_MLPSLEEP    12'hFC4     // RO : clock cycles spent asleep (WFI)
`define CSR_MLPWAKE     12'hFC5     // RO : number of wake-ups
`define CSR_MLPGATED    12'hFC6     // RO : clock cycles with the core clock stopped (sleep + divider)

// ------------------------------------------------------------
// Fault tolerance: SEC-DED ECC (ECC = 1) - see reg_file.v, data_mem.v
// ------------------------------------------------------------
`define CSR_MECCINJ     12'h7C2     // RW : [1:0] inject 1 / 2 bit errors into the next DMEM store
`define CSR_MECCCORR    12'hFC7     // RO : single-bit errors corrected (register file + DMEM)
`define CSR_MECCUNC     12'hFC8     // RO : uncorrectable errors detected (exceptions 25 / 26)

// ------------------------------------------------------------
// Memory protection: PMP, standard RISC-V subset (PMP = 1) - pmp_unit.v
// ------------------------------------------------------------
`define CSR_PMPCFG0     12'h3A0     // RW : 4 entries x [7] L [4:3] A [2] X [1] W [0] R
`define CSR_PMPADDR0    12'h3B0     // RW : pmpaddr0..3 = 0x3B0..0x3B3 (address >> 2)
`define CSR_MPMPPOL     12'h7C8     // RW : project extension [0] DENY_DATA [1] DENY_EXEC [7] LOCK

// ------------------------------------------------------------
// SAPMU: safety-aware adaptive power / reliability manager (SAPMU = 1)
// adaptive_power_ctrl.v (inside cpu_power_ctrl)
// ------------------------------------------------------------
`define CSR_MAPCTL      12'h7C3     // RW : [0] EN [1] LOCK [3:2] RISK
`define CSR_MAPCFG      12'h7C4     // RW : [1:0] DIV_N [3:2] DIV_W [4] WARN_SLEEP [5] CRIT_SLEEP
                                    //      [15:8] ECC_THR [31:16] ECC_WIN (x16 cycles)
`define CSR_MAPNPER     12'h7C5     // RW : normal sampling period (timer reload)
`define CSR_MAPWPER     12'h7C6     // RW : warning / critical sampling period
`define CSR_MAPACK      12'h7C7     // W1 : clear sticky flags [0] ECC_WARN [1] ECC_UNC [2] SEC [3] ESTOP
`define CSR_MAPSTAT     12'hFC9     // RO : mode, effective DIV, flags, reason, ECC count
`define CSR_MAPCYCN     12'hFCA     // RO : cycles in NORMAL
`define CSR_MAPCYCW     12'hFCB     // RO : cycles in WARNING
`define CSR_MAPCYCC     12'hFCC     // RO : cycles in CRITICAL
`define CSR_MAPTRANS    12'hFCD     // RO : number of mode transitions


// ============================================================
// TRAP CAUSES (mcause)
// ============================================================

// Exceptions (mcause[31] = 0)
`define EXC_INSTR_MISALIGNED    5'd0
`define EXC_INSTR_ACCESS        5'd1    // PMP: fetch not allowed
`define EXC_ILLEGAL_INSTR       5'd2
`define EXC_BREAKPOINT          5'd3
`define EXC_LOAD_MISALIGNED     5'd4
`define EXC_LOAD_ACCESS         5'd5    // PMP: load not allowed
`define EXC_STORE_MISALIGNED    5'd6
`define EXC_STORE_ACCESS        5'd7    // PMP: store not allowed
`define EXC_ECALL_M             5'd11
`define EXC_SECURITY            5'd24   // return-address violation
`define EXC_ECC_REG             5'd25   // uncorrectable error in a register (mtval = reg number)
`define EXC_ECC_MEM             5'd26   // uncorrectable error in data memory (mtval = address)
                                        // (24-31: reserved for custom use)

// Interrupts (mcause[31] = 1)
`define IRQ_M_SOFTWARE          5'd3
`define IRQ_M_TIMER             5'd7
`define IRQ_M_EXTERNAL          5'd11

`endif
