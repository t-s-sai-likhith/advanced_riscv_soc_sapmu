# =============================================================================
# test_wfi_isqrt.s  -  WFI / interrupt and custom-instruction (ISQRT) corner
#                      cases; self-checking AND lock-stepped with the golden model
#                      (cpu_top_tb, full CPU; no clock divider so the golden model
#                       times every cycle)
#
#  1  back-to-back custom instructions with dependencies (mac -> isqrt -> min /
#     max -> crc16), results checked against independently computed values
#  2  ISQRT latency: 17 cycles, stall released exactly once (mcycle)
#  3  interrupt pending in the FIRST cycle of an ISQRT: taken before it,
#     mepc = the isqrt, re-executed after MRET, result written once, correct
#  4  interrupt arriving DURING an ISQRT: waits until it completes,
#     mepc = isqrt + 4, result correct (no stale result)
#  5  WFI with an interrupt pending when it retires (MIE = 0): no sleep, PC + 4
#  6  WFI sleep, timer fires a few cycles after sleep begins: one wake-up,
#     one interrupt, mepc = WFI + 4
#  7  slow peripheral access (bus stall) immediately before WFI
#  8  two sources while asleep (timer, then software chained by the handler):
#     both taken exactly once, in order, nothing lost or duplicated
#  9  WFI as the target of a taken branch, sleep + wake, execution continues
#
# gp = test number. t3/t4/t5: trap handler.
# =============================================================================

.equ DMEM,        0x20000000
.equ DEV,         0x4000F000
.equ TOHOST,      0x00
.equ TIMER,       0x0C
.equ SCRATCH,     0x10
.equ MSIP,        0x14

.equ IRQ_COUNT,   0x100
.equ LAST_CAUSE,  0x104
.equ LAST_EPC,    0x108
.equ CHAIN,       0x10C                 # timer handler raises MSIP if != 0
.equ ORDER,       0x110                 # interrupt causes, shifted in

reset:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s0, DMEM
    li   s1, DEV
    li   t0, 0x888
    csrw mie, t0

# -----------------------------------------------------------------------------
    li   gp, 1                          # back-to-back custom instructions
    li   a0, 10
    li   a1, 7
    li   a2, 6
    mac  a0, a1, a2                     # 10 + 42 = 52
    mac  a0, a0, a0                     # 52 + 52*52 = 2756
    isqrt a3, a0                        # 52
    li   t0, -5
    min  a4, t0, a3                     # -5
    maxu a5, t0, a3                     # 0xFFFFFFFB
    li   t1, 0xFFFF
    li   t2, 0x31
    crc16 a6, t1, t2                    # 0x947E
    li   t6, 2756
    bne  a0, t6, fail
    li   t6, 52
    bne  a3, t6, fail
    li   t6, -5
    bne  a4, t6, fail
    bne  a5, t6, fail
    li   t6, 0x947E
    bne  a6, t6, fail
    li   t0, 12345678
    isqrt a0, t0
    isqrt a1, a0                        # back-to-back isqrt, dependent
    li   t6, 3513
    bne  a0, t6, fail
    li   t6, 59
    bne  a1, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 2                          # latency
    li   t0, 1000000
    csrr s2, mcycle
    isqrt a0, t0
    csrr s3, mcycle
    sub  s3, s3, s2
    li   t6, 18                         # 17 (isqrt) + 1 (csrr)
    bne  s3, t6, fail
    li   t6, 1000
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 3                          # interrupt in the first ISQRT cycle
    li   a0, 0
    li   t0, 1
    sw   t0, MSIP(s1)                   # pending, MIE = 0
    li   t1, 99
    csrsi mstatus, 8
isqrt_3:
    isqrt a0, t1                        # interrupt taken here first
    csrci mstatus, 8
    li   t6, 9
    bne  a0, t6, fail
    lw   a1, LAST_EPC(s0)
    la   t6, isqrt_3
    bne  a1, t6, fail                   # mepc = the isqrt (re-executed)
    lw   a1, LAST_CAUSE(s0)
    li   t6, 0x80000003
    bne  a1, t6, fail
    lw   a1, IRQ_COUNT(s0)
    li   t6, 1
    bne  a1, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 4                          # interrupt arrives during the ISQRT
    li   t1, -1                         # 0xFFFFFFFF -> 65535
    li   t0, 6
    csrsi mstatus, 8
    sw   t0, TIMER(s1)                  # fires a few cycles into the isqrt
isqrt_4:
    isqrt a0, t1
    nop
    csrci mstatus, 8
    li   t6, 65535
    bne  a0, t6, fail
    lw   a1, LAST_EPC(s0)
    la   t6, isqrt_4
    addi t6, t6, 4
    bne  a1, t6, fail                   # waited for completion
    lw   a1, IRQ_COUNT(s0)
    li   t6, 2
    bne  a1, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 5                          # WFI with an interrupt pending: no sleep
    csrsi mlpctl, 1                     # SLEEP_EN
    li   t0, 1
    sw   t0, MSIP(s1)
    csrr s2, mlpsleep
    wfi
    csrr a0, mlpsleep
    sw   zero, MSIP(s1)
    bne  a0, s2, fail
    lw   a1, IRQ_COUNT(s0)
    li   t6, 2
    bne  a1, t6, fail                   # MIE = 0: no interrupt

# -----------------------------------------------------------------------------
    li   gp, 6                          # timer just after sleep begins
    csrr s2, mlpwake
    li   t0, 5
    sw   t0, TIMER(s1)
    csrsi mstatus, 8
wfi_6:
    wfi
    csrci mstatus, 8
    lw   a1, IRQ_COUNT(s0)
    li   t6, 3
    bne  a1, t6, fail
    lw   a1, LAST_EPC(s0)
    la   t6, wfi_6
    addi t6, t6, 4
    bne  a1, t6, fail
    csrr a0, mlpwake
    sub  a0, a0, s2
    li   t6, 1
    bgtu a0, t6, fail                   # at most one wake-up (0 if it fired first)

# -----------------------------------------------------------------------------
    li   gp, 7                          # bus stall right before WFI
    li   t0, 0xABCD
    sw   t0, SCRATCH(s1)
    li   t0, 40
    sw   t0, TIMER(s1)
    csrr s2, mlpsleep
    lw   a2, SCRATCH(s1)                # slow device: stalls
    wfi
    csrr a0, mlpsleep
    sw   zero, TIMER(s1)
    li   t6, 0xABCD
    bne  a2, t6, fail
    beq  a0, s2, fail                   # it did sleep

# -----------------------------------------------------------------------------
    li   gp, 8                          # two sources while asleep
    sw   zero, ORDER(s0)
    li   t0, 1
    sw   t0, CHAIN(s0)
    lw   s2, IRQ_COUNT(s0)
    li   t0, 30
    sw   t0, TIMER(s1)
    csrsi mstatus, 8
    wfi
    nop
    nop
    nop
    csrci mstatus, 8
    lw   a1, IRQ_COUNT(s0)
    sub  a1, a1, s2
    li   t6, 2
    bne  a1, t6, fail                   # exactly two interrupts
    lw   a1, ORDER(s0)
    li   t6, 0x0703                     # timer (7) first, then software (3)
    bne  a1, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 9                          # WFI as a branch target
    li   t0, 25
    sw   t0, TIMER(s1)
    csrr s2, mlpsleep
    beqz zero, wfi_9
    j    fail
wfi_9:
    wfi
    csrr a0, mlpsleep
    sw   zero, TIMER(s1)
    beq  a0, s2, fail
    csrci mlpctl, 1

    j    all_passed

# =============================================================================
all_passed:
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
# trap handler: interrupts only
#   ORDER = (ORDER << 8) | cause; timer: stop it, chain MSIP if CHAIN != 0
# =============================================================================
trap_handler:
    csrr t5, mcause
    sw   t5, LAST_CAUSE(s0)
    csrr t4, mepc
    sw   t4, LAST_EPC(s0)
    bgez t5, fail                       # no exception expected
    lw   t4, IRQ_COUNT(s0)
    addi t4, t4, 1
    sw   t4, IRQ_COUNT(s0)
    andi t3, t5, 0xFF
    lw   t4, ORDER(s0)
    slli t4, t4, 8
    or   t4, t4, t3
    sw   t4, ORDER(s0)
    li   t4, 7
    bne  t3, t4, th_soft
    sw   zero, TIMER(s1)
    lw   t4, CHAIN(s0)
    beqz t4, th_ret
    sw   zero, CHAIN(s0)
    li   t4, 1
    sw   t4, MSIP(s1)
    j    th_ret
th_soft:
    sw   zero, MSIP(s1)
th_ret:
    mret
