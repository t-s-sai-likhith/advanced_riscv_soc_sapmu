# =============================================================================
# test_rv32i.s  -  Self-checking test of the complete RV32I core
#
# gp (x3) holds the current test number. On a mismatch the program jumps to
# 'fail', which reports (gp << 1) | 1 to TOHOST. If every test passes it
# writes 1 to TOHOST. The testbench watches TOHOST and prints PASS / FAIL.
#
# Register usage:
#   s0 = DMEM base, s1 = test-device base, sp = stack
#   t3, t4, t5 are reserved for the trap handler - tests never use them.
# =============================================================================

.equ DMEM,        0x20000000
.equ DEV,         0x4000F000        # testbench "device" on the external bus

# Device registers (offsets from DEV)
.equ TOHOST,      0x00              # write 1 = PASS, (n<<1)|1 = FAIL test n
.equ CONSOLE,     0x04              # write a character -> printed by testbench
.equ IRQ_EXT,     0x08              # 1 = raise irq_external, 0 = clear
.equ TIMER,       0x0C              # N = raise irq_timer after N cycles, 0 = off
.equ SCRATCH,     0x10              # plain read/write register
.equ MSIP,        0x14              # 1 = raise irq_software, 0 = clear

# DMEM bookkeeping written by the trap handler (offsets from DMEM)
.equ LAST_CAUSE,  0x100
.equ LAST_TVAL,   0x104
.equ EXT_CNT,     0x108
.equ TMR_CNT,     0x10C
.equ LAST_EPC,    0x110
.equ SW_CNT,      0x114
.equ VEC_FLAG,    0x118
.equ FIRST_CAUSE, 0x11C
.equ REARM,       0x120


# =============================================================================
# RESET
# =============================================================================
reset:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s0, DMEM
    li   s1, DEV
    li   sp, 0x20001000

    # ---- banner on the console --------------------------------------------
    li   a0, 'R'
    sw   a0, CONSOLE(s1)
    li   a0, 'V'
    sw   a0, CONSOLE(s1)
    li   a0, '3'
    sw   a0, CONSOLE(s1)
    li   a0, '2'
    sw   a0, CONSOLE(s1)
    li   a0, 'I'
    sw   a0, CONSOLE(s1)
    li   a0, '\n'
    sw   a0, CONSOLE(s1)


# =============================================================================
# R-TYPE ALU
# =============================================================================
    li   gp, 1                          # ADD
    li   a0, 15
    li   a1, 27
    add  a2, a0, a1
    li   t6, 42
    bne  a2, t6, fail

    li   gp, 2                          # ADD overflow wraps
    li   a0, 0x7FFFFFFF
    li   a1, 1
    add  a2, a0, a1
    li   t6, 0x80000000
    bne  a2, t6, fail

    li   gp, 3                          # SUB
    li   a0, 5
    li   a1, 7
    sub  a2, a0, a1
    li   t6, -2
    bne  a2, t6, fail

    li   gp, 4                          # AND
    li   a0, 0xF0F0F0F0
    li   a1, 0x0FF00FF0
    and  a2, a0, a1
    li   t6, 0x00F000F0
    bne  a2, t6, fail

    li   gp, 5                          # OR
    or   a2, a0, a1
    li   t6, 0xFFF0FFF0
    bne  a2, t6, fail

    li   gp, 6                          # XOR
    xor  a2, a0, a1
    li   t6, 0xFF00FF00
    bne  a2, t6, fail

    li   gp, 7                          # SLL uses only rs2[4:0] (33 -> 1)
    li   a0, 3
    li   a1, 33
    sll  a2, a0, a1
    li   t6, 6
    bne  a2, t6, fail

    li   gp, 8                          # SRL
    li   a0, 0x80000000
    li   a1, 31
    srl  a2, a0, a1
    li   t6, 1
    bne  a2, t6, fail

    li   gp, 9                          # SRA keeps the sign
    li   a1, 4
    sra  a2, a0, a1
    li   t6, 0xF8000000
    bne  a2, t6, fail

    li   gp, 10                         # SLT signed: -1 < 1
    li   a0, -1
    li   a1, 1
    slt  a2, a0, a1
    li   t6, 1
    bne  a2, t6, fail

    li   gp, 11                         # SLTU: 0xFFFFFFFF < 1 is false
    sltu a2, a0, a1
    bnez a2, fail


# =============================================================================
# I-TYPE ALU
# =============================================================================
    li   gp, 12                         # ADDI negative
    li   a0, 100
    addi a2, a0, -200
    li   t6, -100
    bne  a2, t6, fail

    li   gp, 13                         # SLTI
    li   a0, -5
    slti a2, a0, -4
    li   t6, 1
    bne  a2, t6, fail

    li   gp, 14                         # SLTIU: imm -1 = 0xFFFFFFFF
    li   a0, 5
    sltiu a2, a0, -1
    li   t6, 1
    bne  a2, t6, fail

    li   gp, 15                         # XORI -1 = NOT
    li   a0, 0x0F0F0F0F
    xori a2, a0, -1
    li   t6, 0xF0F0F0F0
    bne  a2, t6, fail

    li   gp, 16                         # ORI
    li   a0, 0x100
    ori  a2, a0, 0x0FF
    li   t6, 0x1FF
    bne  a2, t6, fail

    li   gp, 17                         # ANDI
    li   a0, 0x12345678
    andi a2, a0, 0x7FF
    li   t6, 0x678
    bne  a2, t6, fail

    li   gp, 18                         # SLLI
    li   a0, 1
    slli a2, a0, 20
    li   t6, 0x100000
    bne  a2, t6, fail

    li   gp, 19                         # SRLI
    li   a0, 0xF0000000
    srli a2, a0, 28
    li   t6, 0xF
    bne  a2, t6, fail

    li   gp, 20                         # SRAI
    srai a2, a0, 28
    li   t6, -1
    bne  a2, t6, fail


# =============================================================================
# U-TYPE
# =============================================================================
    li   gp, 21                         # LUI
    lui  a0, 0xABCDE
    li   t6, 0xABCDE000
    bne  a0, t6, fail

    li   gp, 22                         # AUIPC = PC + (imm << 12)
auipc_here:
    auipc a0, 1
    la   t6, auipc_here
    li   t2, 0x1000
    add  t6, t6, t2
    bne  a0, t6, fail

    li   gp, 23                         # x0 is hardwired to zero
    addi x0, x0, 5
    lui  x0, 0xFFFFF
    mv   a0, x0
    bnez a0, fail


# =============================================================================
# LOADS / STORES (DMEM)
# =============================================================================
    li   gp, 24                         # SW / LW
    li   a0, 0xDEADBEEF
    sw   a0, 0(s0)
    lw   a1, 0(s0)
    bne  a0, a1, fail

    li   gp, 25                         # SB writes one byte lane
    sw   zero, 4(s0)
    li   a0, 0xAB
    sb   a0, 6(s0)
    lw   a1, 4(s0)
    li   t6, 0x00AB0000
    bne  a1, t6, fail

    li   gp, 26                         # SH writes upper half
    sw   zero, 8(s0)
    li   a0, 0x1234
    sh   a0, 10(s0)
    lw   a1, 8(s0)
    li   t6, 0x12340000
    bne  a1, t6, fail

    li   gp, 27                         # LB sign-extends
    li   a0, 0x80FF7F01
    sw   a0, 12(s0)
    lb   a1, 13(s0)
    li   t6, 0x7F
    bne  a1, t6, fail
    lb   a1, 14(s0)
    li   t6, -1
    bne  a1, t6, fail
    lb   a1, 15(s0)
    li   t6, 0xFFFFFF80
    bne  a1, t6, fail

    li   gp, 28                         # LBU zero-extends
    lbu  a1, 15(s0)
    li   t6, 0x80
    bne  a1, t6, fail

    li   gp, 29                         # LH sign-extends
    lh   a1, 14(s0)
    li   t6, 0xFFFF80FF
    bne  a1, t6, fail
    lh   a1, 12(s0)
    li   t6, 0x7F01
    bne  a1, t6, fail

    li   gp, 30                         # LHU zero-extends
    lhu  a1, 14(s0)
    li   t6, 0x80FF
    bne  a1, t6, fail

    li   gp, 31                         # negative offsets
    addi a2, s0, 16
    li   a0, 0x5A5A1234
    sw   a0, -4(a2)
    lw   a1, 12(s0)
    bne  a0, a1, fail


# =============================================================================
# BRANCHES
# =============================================================================
    li   gp, 32                         # BEQ
    li   a0, 5
    li   a1, 5
    beq  a0, a1, t32_ok
    j    fail
t32_ok:
    li   a1, 6
    beq  a0, a1, fail

    li   gp, 33                         # BNE
    bne  a0, a1, t33_ok
    j    fail
t33_ok:
    li   a1, 5
    bne  a0, a1, fail

    li   gp, 34                         # BLT signed
    li   a0, -1
    li   a1, 1
    blt  a0, a1, t34_ok
    j    fail
t34_ok:
    blt  a1, a0, fail

    li   gp, 35                         # BGE signed (incl. equal)
    bge  a1, a0, t35_a
    j    fail
t35_a:
    bge  a0, a1, fail
    bge  a0, a0, t35_b
    j    fail
t35_b:

    li   gp, 36                         # BLTU: 1 < 0xFFFFFFFF
    bltu a1, a0, t36_ok
    j    fail
t36_ok:
    bltu a0, a1, fail

    li   gp, 37                         # BGEU
    bgeu a0, a1, t37_ok
    j    fail
t37_ok:
    bgeu a1, a0, fail

    li   gp, 38                         # backward branch loop: 1+..+10 = 55
    li   a0, 0
    li   a1, 10
t38_loop:
    add  a0, a0, a1
    addi a1, a1, -1
    bnez a1, t38_loop
    li   t6, 55
    bne  a0, t6, fail


# =============================================================================
# JUMPS
# =============================================================================
    li   gp, 39                         # JAL + RET
    li   a0, 7
    li   a1, 8
    jal  ra, func_add
t39_ret:
    li   t6, 15
    bne  a0, t6, fail
    la   t6, t39_ret
    bne  ra, t6, fail

    li   gp, 40                         # JALR clears bit 0 of target
    li   a0, 1
    li   a1, 2
    la   t0, func_add
    jalr ra, 1(t0)
    li   t6, 3
    bne  a0, t6, fail

    li   gp, 41                         # JAL link into any rd
    jal  a2, t41_tgt
t41_after:
    j    fail
t41_tgt:
    la   t6, t41_after
    bne  a2, t6, fail

    li   gp, 42                         # FENCE / FENCE.I / WFI act as NOPs
    li   a0, 1
    fence
    fence.i
    wfi
    addi a0, a0, 1
    li   t6, 2
    bne  a0, t6, fail


# =============================================================================
# CSR INSTRUCTIONS
# =============================================================================
    li   gp, 43                         # CSRRW / CSRR
    li   a0, 0x12345678
    csrw mscratch, a0
    csrr a1, mscratch
    bne  a0, a1, fail

    li   gp, 44                         # CSRRS returns old value, sets bits
    li   a0, 0xF0
    csrrs a1, mscratch, a0
    li   t6, 0x12345678
    bne  a1, t6, fail
    csrr a1, mscratch
    li   t6, 0x123456F8
    bne  a1, t6, fail

    li   gp, 45                         # CSRRC clears bits
    li   a0, 0xFF
    csrrc a1, mscratch, a0
    csrr a1, mscratch
    li   t6, 0x12345600
    bne  a1, t6, fail

    li   gp, 46                         # immediate forms
    csrrwi a1, mscratch, 21
    li   t6, 0x12345600
    bne  a1, t6, fail
    csrsi mscratch, 10                  # 21 | 10 = 31
    csrci mscratch, 5                   # 31 & ~5 = 26
    csrr a1, mscratch
    li   t6, 26
    bne  a1, t6, fail

    li   gp, 47                         # misa = RV32I, mhartid = 0
    csrr a0, misa
    li   t6, 0x40000100
    bne  a0, t6, fail
    csrr a0, mhartid
    bnez a0, fail

    li   gp, 48                         # mcycle: one cycle per instruction
    csrr a0, mcycle
    nop
    nop
    csrr a1, mcycle
    sub  a2, a1, a0
    li   t6, 3
    bne  a2, t6, fail

    li   gp, 49                         # minstret
    csrr a0, minstret
    nop
    nop
    csrr a1, minstret
    sub  a2, a1, a0
    li   t6, 3
    bne  a2, t6, fail


# =============================================================================
# EXCEPTIONS  (handler records mcause / mtval / mepc, then skips the
#              faulting instruction)
# =============================================================================
    li   gp, 50                         # ECALL -> cause 11, mepc = ecall
t50_ecall:
    ecall
    lw   a0, LAST_CAUSE(s0)
    li   t6, 11
    bne  a0, t6, fail
    lw   a0, LAST_EPC(s0)
    la   t6, t50_ecall
    bne  a0, t6, fail

    li   gp, 51                         # EBREAK -> cause 3, mtval = pc
t51_ebreak:
    ebreak
    lw   a0, LAST_CAUSE(s0)
    li   t6, 3
    bne  a0, t6, fail
    lw   a0, LAST_TVAL(s0)
    la   t6, t51_ebreak
    bne  a0, t6, fail

    li   gp, 52                         # undefined custom-0 encoding (funct3 = 7) is illegal
    .word 0x0000700B
    lw   a0, LAST_CAUSE(s0)
    li   t6, 2
    bne  a0, t6, fail
    lw   a0, LAST_TVAL(s0)
    li   t6, 0x0000700B
    bne  a0, t6, fail

    li   gp, 53                         # all-zero word is illegal
    sw   zero, LAST_CAUSE(s0)
    .word 0x00000000
    lw   a0, LAST_CAUSE(s0)
    li   t6, 2
    bne  a0, t6, fail

    li   gp, 54                         # write to read-only CSR is illegal
    sw   zero, LAST_CAUSE(s0)
    li   a0, 5
    csrw mhartid, a0
    lw   a0, LAST_CAUSE(s0)
    li   t6, 2
    bne  a0, t6, fail
    li   a0, 77                         # unknown CSR: illegal, rd untouched
    csrr a0, 0x7FF
    li   t6, 77
    bne  a0, t6, fail

    li   gp, 55                         # misaligned LW -> cause 4, rd untouched
    li   a0, 0x55
    addi a1, s0, 2
    lw   a0, 0(a1)
    li   t6, 0x55
    bne  a0, t6, fail
    lw   a0, LAST_CAUSE(s0)
    li   t6, 4
    bne  a0, t6, fail
    lw   a0, LAST_TVAL(s0)
    bne  a0, a1, fail

    li   gp, 56                         # misaligned SH -> cause 6, no write
    sw   zero, 0x20(s0)
    li   a0, -1
    sh   a0, 0x21(s0)
    lw   a1, 0x20(s0)
    bnez a1, fail
    lw   a0, LAST_CAUSE(s0)
    li   t6, 6
    bne  a0, t6, fail

    li   gp, 57                         # misaligned SW -> cause 6
    sw   zero, LAST_CAUSE(s0)
    sw   a0, 0x22(s0)
    lw   a0, LAST_CAUSE(s0)
    li   t6, 6
    bne  a0, t6, fail

    li   gp, 58                         # jump to non-word target -> cause 0
    la   a0, t58_target
    addi a0, a0, 2
    li   a1, 99
    jalr a1, 0(a0)                      # traps; link register NOT written
    li   t6, 99
    bne  a1, t6, fail
    lw   a2, LAST_CAUSE(s0)
    bnez a2, fail
    lw   a2, LAST_TVAL(s0)
    bne  a2, a0, fail
    j    t58_done
t58_target:
    j    fail
t58_done:

    li   gp, 59                         # mstatus.MPP reads as machine mode
    csrr a0, mstatus
    li   t6, 0x1800
    and  a0, a0, t6
    bne  a0, t6, fail


# =============================================================================
# EXTERNAL BUS WITH WAIT STATES (core must stall)
# =============================================================================
    li   gp, 60                         # peripheral write / read back
    li   a0, 0xCAFEBABE
    sw   a0, SCRATCH(s1)
    lw   a1, SCRATCH(s1)
    bne  a0, a1, fail

    li   gp, 61                         # LW to device takes 1 + 2 wait cycles
    csrr a0, mcycle
    lw   a1, SCRATCH(s1)
    csrr a2, mcycle
    sub  a2, a2, a0
    li   t6, 4
    bne  a2, t6, fail
    csrr a0, minstret                   # but retires only one instruction
    lw   a1, SCRATCH(s1)
    csrr a2, minstret
    sub  a2, a2, a0
    li   t6, 2
    bne  a2, t6, fail


# =============================================================================
# INTERRUPTS
# =============================================================================
    li   gp, 62                         # external interrupt
    sw   zero, EXT_CNT(s0)
    li   a0, 0x800                      # mie.MEIE
    csrw mie, a0
    csrsi mstatus, 8                    # mstatus.MIE = 1
    li   a0, 1
    sw   a0, IRQ_EXT(s1)
    li   a1, 100
t62_wait:
    lw   a2, EXT_CNT(s0)
    bnez a2, t62_got
    addi a1, a1, -1
    bnez a1, t62_wait
    j    fail
t62_got:
    li   t6, 1
    bne  a2, t6, fail
    lw   a0, LAST_CAUSE(s0)
    li   t6, 0x8000000B
    bne  a0, t6, fail
    csrr a0, mstatus                    # MRET restored MIE = 1
    andi a0, a0, 8
    beqz a0, fail

    li   gp, 63                         # timer interrupt
    sw   zero, TMR_CNT(s0)
    li   a0, 0x80                       # mie.MTIE
    csrw mie, a0
    li   a0, 30
    sw   a0, TIMER(s1)
    li   a1, 200
t63_wait:
    lw   a2, TMR_CNT(s0)
    bnez a2, t63_got
    addi a1, a1, -1
    bnez a1, t63_wait
    j    fail
t63_got:
    lw   a0, LAST_CAUSE(s0)
    li   t6, 0x80000007
    bne  a0, t6, fail

    li   gp, 64                         # software interrupt
    sw   zero, SW_CNT(s0)
    li   a0, 0x8                        # mie.MSIE
    csrw mie, a0
    li   a0, 1
    sw   a0, MSIP(s1)
    nop
    nop
    lw   a2, SW_CNT(s0)
    li   t6, 1
    bne  a2, t6, fail
    lw   a0, LAST_CAUSE(s0)
    li   t6, 0x80000003
    bne  a0, t6, fail

    li   gp, 65                         # masked interrupt stays pending
    csrci mstatus, 8                    # MIE = 0
    sw   zero, EXT_CNT(s0)
    li   a0, 0x800
    csrw mie, a0
    li   a0, 1
    sw   a0, IRQ_EXT(s1)
    li   a1, 20
t65_delay:
    addi a1, a1, -1
    bnez a1, t65_delay
    lw   a2, EXT_CNT(s0)
    bnez a2, fail                       # not taken while masked
    csrr a0, mip
    li   t6, 0x800
    and  a0, a0, t6
    beqz a0, fail                       # but visible in mip.MEIP
    csrsi mstatus, 8                    # enable -> taken immediately
    nop
    lw   a2, EXT_CNT(s0)
    li   t6, 1
    bne  a2, t6, fail

    li   gp, 66                         # priority: external before timer
    csrci mstatus, 8
    sw   zero, FIRST_CAUSE(s0)
    sw   zero, EXT_CNT(s0)
    sw   zero, TMR_CNT(s0)
    li   a0, 0x880
    csrw mie, a0
    li   a0, 1
    sw   a0, TIMER(s1)
    sw   a0, IRQ_EXT(s1)
    nop
    nop
    csrsi mstatus, 8                    # both pending -> 2 interrupts
    nop
    nop
    lw   a0, FIRST_CAUSE(s0)
    li   t6, 0x8000000B
    bne  a0, t6, fail
    lw   a0, EXT_CNT(s0)
    li   t6, 1
    bne  a0, t6, fail
    lw   a0, TMR_CNT(s0)
    bne  a0, t6, fail

    li   gp, 67                         # vectored mtvec: ext irq -> base + 4*11
    sw   zero, VEC_FLAG(s0)
    la   a0, vec_table
    ori  a0, a0, 1
    csrw mtvec, a0
    li   a0, 0x800
    csrw mie, a0
    li   a0, 1
    sw   a0, IRQ_EXT(s1)
    nop
    nop
    lw   a0, VEC_FLAG(s0)
    li   t6, 1
    bne  a0, t6, fail
    la   a0, trap_handler               # back to direct mode
    csrw mtvec, a0

    li   gp, 68                         # stress: periodic timer interrupts
    sw   zero, TMR_CNT(s0)              # while running a loop with
    li   a0, 0x80                       # peripheral (wait-state) accesses
    csrw mie, a0
    li   a0, 7
    sw   a0, REARM(s0)                  # handler re-arms timer each time
    sw   a0, TIMER(s1)
    li   a0, 0                          # sum = 0
    li   a1, 100                        # i = 100
t68_loop:
    add  a0, a0, a1
    sw   a0, SCRATCH(s1)
    lw   a2, SCRATCH(s1)
    bne  a2, a0, fail
    addi a1, a1, -1
    bnez a1, t68_loop
    sw   zero, REARM(s0)
    csrci mstatus, 8
    sw   zero, TIMER(s1)
    li   t6, 5050
    bne  a0, t6, fail
    lw   a0, TMR_CNT(s0)
    li   t6, 10
    blt  a0, t6, fail                   # many interrupts were taken


# =============================================================================
# ALL TESTS PASSED
# =============================================================================
pass:
    li   a0, 'O'
    sw   a0, CONSOLE(s1)
    li   a0, 'K'
    sw   a0, CONSOLE(s1)
    li   a0, '\n'
    sw   a0, CONSOLE(s1)
    li   a0, 1
    sw   a0, TOHOST(s1)
pass_loop:
    j    pass_loop

fail:
    slli a0, gp, 1
    ori  a0, a0, 1
    sw   a0, TOHOST(s1)
fail_loop:
    j    fail_loop


# =============================================================================
# SUBROUTINES
# =============================================================================
func_add:
    add  a0, a0, a1
    ret


# =============================================================================
# TRAP HANDLER  (direct mode; uses only t3, t4, t5)
# =============================================================================
trap_handler:
    csrr t5, mcause
    sw   t5, LAST_CAUSE(s0)
    lw   t4, FIRST_CAUSE(s0)
    bnez t4, th_not_first
    sw   t5, FIRST_CAUSE(s0)
th_not_first:
    csrr t4, mtval
    sw   t4, LAST_TVAL(s0)
    csrr t4, mepc
    sw   t4, LAST_EPC(s0)
    bltz t5, th_interrupt               # mcause[31] = 1 -> interrupt

    addi t4, t4, 4                      # exception: skip the instruction
    csrw mepc, t4
    mret

th_interrupt:
    andi t5, t5, 31
    li   t4, 11
    beq  t5, t4, th_ext
    li   t4, 7
    beq  t5, t4, th_timer
    li   t4, 3
    beq  t5, t4, th_soft
    j    fail

th_ext:
    sw   zero, IRQ_EXT(s1)              # acknowledge at the source
    lw   t4, EXT_CNT(s0)
    addi t4, t4, 1
    sw   t4, EXT_CNT(s0)
    mret

th_timer:
    lw   t4, REARM(s0)                  # 0 = stop, N = fire again in N cycles
    sw   t4, TIMER(s1)
    lw   t4, TMR_CNT(s0)
    addi t4, t4, 1
    sw   t4, TMR_CNT(s0)
    mret

th_soft:
    sw   zero, MSIP(s1)
    lw   t4, SW_CNT(s0)
    addi t4, t4, 1
    sw   t4, SW_CNT(s0)
    mret


# =============================================================================
# VECTOR TABLE (mtvec MODE = 1): entry n at base + 4*n
# =============================================================================
vec_table:
    j    trap_handler                   # 0  exceptions
    j    trap_handler                   # 1
    j    trap_handler                   # 2
    j    trap_handler                   # 3  software
    j    trap_handler                   # 4
    j    trap_handler                   # 5
    j    trap_handler                   # 6
    j    trap_handler                   # 7  timer
    j    trap_handler                   # 8
    j    trap_handler                   # 9
    j    trap_handler                   # 10
    j    vec_ext                        # 11 external

vec_ext:
    li   t3, 1
    sw   t3, VEC_FLAG(s0)
    j    trap_handler
