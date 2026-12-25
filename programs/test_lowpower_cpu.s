# =============================================================================
# test_lowpower_cpu.s  -  Self-checking test of the LOW-POWER CPU features
#                         (runs on cpu_top_tb with LOW_POWER = 1)
#
#  1  reset values: mlpctl = 0x06 (CG + ISO on), mcountinhibit = 0
#  2  mlpctl only keeps its defined bits (write 0xFF -> 0x37)
#  3  mcountinhibit.CY freezes mcycle, .IR freezes minstret, 0 restarts them
#  4  WFI with SLEEP_EN = 0 is a NOP (no sleep)
#  5  WFI sleep, MIE = 0: woken by the timer, continues after WFI (no trap),
#     the core clock really stopped (mcycle almost unchanged, mlpsleep grew)
#  6  WFI sleep, MIE = 1: woken by the timer, interrupt taken, mepc = WFI + 4
#  7  WFI with an interrupt already pending does not sleep
#  8  same results with clock gating / isolation in all 4 combinations
#  9  clock divider /2 /4 /8: same results, same core cycles (mcycle),
#     the core clock is stopped between ticks (mlpgated grows)
# 10  slow bus device accesses under the divider (bus bridge), byte / half
# 11  timer interrupt while running at clk/8
# 12  software interrupt wakes the core from sleep at clk/4
#
# gp = test number. t3/t4/t5 are reserved for the trap handler.
# =============================================================================

.equ DMEM,        0x20000000
.equ DEV,         0x4000F000
.equ TOHOST,      0x00
.equ TIMER,       0x0C
.equ SCRATCH,     0x10
.equ MSIP,        0x14

.equ IRQ_COUNT,   0x100                 # written by the trap handler
.equ LAST_CAUSE,  0x104
.equ LAST_EPC,    0x108
.equ REARM_MSIP,  0x10C                 # test 12: chain a software interrupt

reset:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s0, DMEM
    li   s1, DEV
    li   t0, 0x888
    csrw mie, t0                        # timer, software, external sources

# -----------------------------------------------------------------------------
    li   gp, 1                          # reset values
    csrr a0, mlpctl
    li   t6, 0x06
    bne  a0, t6, fail
    csrr a0, mcountinhibit
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 2                          # mlpctl WARL mask
    li   t0, 0xFF
    csrw mlpctl, t0
    csrr a0, mlpctl
    li   t6, 0x37
    bne  a0, t6, fail
    li   t0, 0x06
    csrw mlpctl, t0                     # back to: full speed, CG + ISO, no sleep

# -----------------------------------------------------------------------------
    li   gp, 3                          # counter inhibit
    csrwi mcountinhibit, 1              # CY
    csrr a0, mcycle
    nop
    nop
    csrr a1, mcycle
    bne  a0, a1, fail                   # frozen
    csrwi mcountinhibit, 4              # IR
    csrr a0, minstret
    nop
    nop
    csrr a1, minstret
    bne  a0, a1, fail                   # frozen
    csrr a2, mcycle
    csrr a3, mcycle
    beq  a2, a3, fail                   # mcycle runs again
    csrwi mcountinhibit, 0
    csrr a0, minstret
    csrr a1, minstret
    beq  a0, a1, fail                   # minstret runs again

# -----------------------------------------------------------------------------
    li   gp, 4                          # WFI = NOP without SLEEP_EN
    csrr s2, mlpsleep
    wfi
    csrr a0, mlpsleep
    bne  a0, s2, fail

# -----------------------------------------------------------------------------
    li   gp, 5                          # sleep, MIE = 0, timer wake-up
    csrr s2, mlpsleep
    csrr s3, mlpwake
    csrsi mlpctl, 1                     # SLEEP_EN
    li   t0, 200
    sw   t0, TIMER(s1)                  # timer fires in 200 cycles
    csrr s4, mcycle
    wfi                                 # ---- asleep ----
    csrr s5, mcycle
    csrci mlpctl, 1
    sw   zero, TIMER(s1)                # clear the timer interrupt
    sub  a0, s5, s4
    li   t6, 20
    bgeu a0, t6, fail                   # core clock was stopped (< 20 core cycles)
    csrr a0, mlpsleep
    sub  a0, a0, s2
    li   t6, 150
    bltu a0, t6, fail                   # slept >= 150 clock cycles
    csrr a0, mlpwake
    sub  a0, a0, s3
    li   t6, 1
    bne  a0, t6, fail                   # exactly one wake-up
    lw   a0, IRQ_COUNT(s0)
    bnez a0, fail                       # no interrupt taken (MIE = 0)

# -----------------------------------------------------------------------------
    li   gp, 6                          # sleep, MIE = 1 -> interrupt
    csrsi mlpctl, 1
    li   t0, 60
    sw   t0, TIMER(s1)
    csrsi mstatus, 8
wfi_6:
    wfi
    csrci mstatus, 8
    csrci mlpctl, 1
    lw   a0, IRQ_COUNT(s0)
    li   t6, 1
    bne  a0, t6, fail
    lw   a0, LAST_CAUSE(s0)
    li   t6, 0x80000007
    bne  a0, t6, fail                   # timer interrupt
    lw   a0, LAST_EPC(s0)
    la   t6, wfi_6
    addi t6, t6, 4
    bne  a0, t6, fail                   # mepc = instruction after WFI

# -----------------------------------------------------------------------------
    li   gp, 7                          # interrupt already pending -> no sleep
    li   t0, 1
    sw   t0, MSIP(s1)                   # software interrupt pending (MIE = 0)
    csrsi mlpctl, 1
    csrr s2, mlpsleep
    wfi
    csrr a0, mlpsleep
    csrci mlpctl, 1
    sw   zero, MSIP(s1)
    bne  a0, s2, fail

# -----------------------------------------------------------------------------
    li   gp, 8                          # CG / ISO combinations give the same result
    li   s6, 0                          # s6 = combination 0..3
    li   s7, 0                          # s7 = first checksum
t8_loop:
    slli t0, s6, 1                      # bits [2:1] = ISO, CG
    csrw mlpctl, t0
    jal  ra, workload                   # a0 = checksum
    bnez s6, t8_cmp
    mv   s7, a0
t8_cmp:
    bne  a0, s7, fail
    addi s6, s6, 1
    li   t6, 4
    bne  s6, t6, t8_loop
    li   t0, 0x06
    csrw mlpctl, t0

# -----------------------------------------------------------------------------
    li   gp, 9                          # clock divider /2 /4 /8
    csrr s4, mcycle
    jal  ra, workload
    csrr s5, mcycle
    sub  s8, s5, s4                     # core cycles at full speed
    mv   s7, a0                         # reference checksum
    li   s6, 1                          # DIV = 1..3
t9_loop:
    slli t0, s6, 4
    ori  t0, t0, 0x06
    csrr s9, mlpgated
    csrw mlpctl, t0                     # ---- core clock = clk / 2^DIV ----
    csrr s4, mcycle
    jal  ra, workload
    csrr s5, mcycle
    li   t0, 0x06
    csrw mlpctl, t0                     # ---- full speed ----
    bne  a0, s7, fail                   # same result
    sub  t1, s5, s4
    bne  t1, s8, fail                   # same number of core cycles
    csrr t2, mlpgated
    sub  t2, t2, s9
    li   t6, 0x100
    bltu t2, t6, fail                   # core clock was stopped between ticks
    addi s6, s6, 1
    li   t6, 4
    bne  s6, t6, t9_loop

# -----------------------------------------------------------------------------
    li   gp, 10                         # bus device under the divider
    li   t0, 0x26                       # DIV = 2 (clk/4)
    csrw mlpctl, t0
    li   t0, 0x12345678
    sw   t0, SCRATCH(s1)
    lw   a0, SCRATCH(s1)
    bne  a0, t0, fail
    li   t0, 0xAB
    sb   t0, SCRATCH(s1)                # byte lane 0
    lw   a0, SCRATCH(s1)
    li   t6, 0x123456AB
    bne  a0, t6, fail
    li   t0, 0x30                       # DIV = 3 (clk/8)
    csrw mlpctl, t0                     # (CG / ISO off at the same time)
    li   t0, 0xBEEF
    sh   t0, SCRATCH(s1)
    lhu  a0, SCRATCH(s1)
    li   t6, 0xBEEF
    bne  a0, t6, fail
    lw   a0, SCRATCH(s1)
    li   t6, 0x1234BEEF
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 11                         # timer interrupt at clk/8
    li   t0, 0x36
    csrw mlpctl, t0
    sw   zero, IRQ_COUNT(s0)
    li   t0, 40
    sw   t0, TIMER(s1)
    csrsi mstatus, 8
    li   t1, 0
t11_wait:
    lw   a0, IRQ_COUNT(s0)
    addi t1, t1, 1
    beqz a0, t11_wait                   # busy loop until the handler ran
    csrci mstatus, 8
    li   t6, 1
    bne  a0, t6, fail
    lw   a0, LAST_CAUSE(s0)
    li   t6, 0x80000007
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 12                         # sleep at clk/4, software interrupt from the
    li   t0, 0x27                       # timer-driven helper: timer handler sets MSIP
    csrw mlpctl, t0                     # SLEEP_EN + DIV 2
    sw   zero, IRQ_COUNT(s0)
    li   t0, 1
    sw   t0, REARM_MSIP(s0)             # handler: raise MSIP when the timer fires
    li   t0, 30
    sw   t0, TIMER(s1)
    csrsi mstatus, 8
    wfi                                 # timer wakes -> handler -> MSIP -> 2nd irq
    nop
    nop
    csrci mstatus, 8
    li   t0, 0x06
    csrw mlpctl, t0
    lw   a0, IRQ_COUNT(s0)
    li   t6, 2
    bne  a0, t6, fail                   # timer + software interrupt
    lw   a0, LAST_CAUSE(s0)
    li   t6, 0x80000003
    bne  a0, t6, fail

    j    all_passed


# =============================================================================
all_passed:
    li   a0, 1
    sw   a0, TOHOST(s1)
pass_loop:
    j    pass_loop

fail:
    li   t0, 0x06
    csrw mlpctl, t0
    slli a0, gp, 1
    ori  a0, a0, 1
    sw   a0, TOHOST(s1)
fail_loop:
    j    fail_loop

# =============================================================================
# workload: some arithmetic + memory traffic, returns a checksum in a0
#   (sum of i*i over a filled table, with shifts and XORs)
# =============================================================================
workload:
    li   a0, 0x1357
    li   t0, 0
    li   t2, 16
wl_fill:
    slli t1, t0, 2
    add  t1, t1, s0
    xor  a1, a0, t0
    sw   a1, 0x200(t1)
    slli a0, a0, 1
    xor  a0, a0, t0
    addi t0, t0, 1
    bne  t0, t2, wl_fill
    li   t0, 0
wl_sum:
    slli t1, t0, 2
    add  t1, t1, s0
    lw   a1, 0x200(t1)
    srai a2, a1, 3
    add  a0, a0, a2
    sltu a3, a0, a1
    add  a0, a0, a3
    addi t0, t0, 1
    bne  t0, t2, wl_sum
    ret

# =============================================================================
# trap handler: count interrupts, record cause / mepc
#   timer interrupt  : stop the timer; optionally raise MSIP (test 12)
#   software interrupt: clear MSIP
# =============================================================================
trap_handler:
    csrr t5, mcause
    sw   t5, LAST_CAUSE(s0)
    csrr t4, mepc
    sw   t4, LAST_EPC(s0)
    bgez t5, th_exception
    lw   t4, IRQ_COUNT(s0)
    addi t4, t4, 1
    sw   t4, IRQ_COUNT(s0)
    andi t3, t5, 0xFF
    li   t4, 7
    bne  t3, t4, th_soft
    sw   zero, TIMER(s1)                # timer: stop
    lw   t4, REARM_MSIP(s0)
    beqz t4, th_ret
    sw   zero, REARM_MSIP(s0)
    li   t4, 1
    sw   t4, MSIP(s1)                   # chain a software interrupt
    j    th_ret
th_soft:
    sw   zero, MSIP(s1)
th_ret:
    mret
th_exception:
    li   gp, 99                         # unexpected exception
    j    fail
