# =============================================================================
# test_sapmu.s  -  Self-checking test of the SAPMU (adaptive power / reliability
#                  manager) on the CPU  (cpu_top_tb, LOW_POWER = 1, SAPMU = 1)
#
#  1  reset values of the SAPMU CSRs (policy off, status = original CPU)
#  2  the read-only status CSR cannot be written (illegal instruction)
#  3  enable: NORMAL, DIV_N = 2 visible in mapstat
#  4  NORMAL runs at clk/4: the core clock is stopped 3 of 4 cycles (mlpgated)
#  5  RISK 1 -> WARNING, DIV_W = 1: fewer stopped cycles than NORMAL
#  6  RISK 2 -> CRITICAL: full rate, not one stopped cycle
#  7  CRITICAL: WFI does not sleep (CRIT_SLEEP = 0)
#  8  back to NORMAL: WFI sleeps again (a past fault does not block sleep)
#  9  safety event while asleep with NO interrupt enabled: the SAPMU wakes the
#     core (CRITICAL, flag ESTOP, reason 6), no interrupt is taken
# 10  correctable ECC error: data corrected (as before), ECC warning policy
#     (threshold 1) -> WARNING, reason 2; acknowledge -> NORMAL
# 11  uncorrectable ECC error: exception 26 still taken, meccunc counts,
#     SAPMU -> CRITICAL (flag ECC_UNC, reason 4)
# 12  shadow-stack violation: exception 24 still taken and recovered,
#     SAPMU -> CRITICAL (flag SEC, reason 5)
# 13  timer interrupt while running at clk/4 (NORMAL): taken, mcause = timer
# 14  hardware critical wins over software risk, risk cannot leave CRITICAL
# 15  mode-cycle counters run, maptrans = transitions counted by this program
# 16  disable from WARNING: mapstat = original CPU again (reason 8)
# 17  LOCK: EN / LOCK / mapcfg frozen until reset, RISK still writable
#
# gp = test number, s11 = transitions expected. t3/t4/t5: trap handler.
# =============================================================================

.equ DMEM,        0x20000000
.equ DEV,         0x4000F000
.equ TOHOST,      0x00
.equ TIMER,       0x0C
.equ MSIP,        0x14
.equ SAFETY,      0x1C

.equ IRQ_COUNT,   0x100
.equ LAST_CAUSE,  0x104
.equ EXC_COUNT,   0x108
.equ ECC_WORD,    0x200

reset:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s0, DMEM
    li   s1, DEV
    li   t0, 0x888
    csrw mie, t0
    li   s11, 0

# -----------------------------------------------------------------------------
    li   gp, 1                          # reset values
    csrr a0, mapctl
    bnez a0, fail
    csrr a0, mapcfg
    li   t6, 0x10
    bne  a0, t6, fail
    csrr a0, mapstat
    li   t6, 0x10                       # NORMAL, DIV 0 (= mlpctl), sleep allowed
    bne  a0, t6, fail
    csrr a0, maptrans
    bnez a0, fail
    csrr a0, mapcycn
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 2                          # mapstat is read-only
    lw   s2, EXC_COUNT(s0)
    csrw mapstat, zero                  # illegal instruction (skipped by the handler)
    lw   a0, EXC_COUNT(s0)
    sub  a0, a0, s2
    li   t6, 1
    bne  a0, t6, fail
    lw   a0, LAST_CAUSE(s0)
    li   t6, 2
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 3                          # enable
    li   t0, 0x16                       # DIV_N 2, DIV_W 1, WARN_SLEEP
    csrw mapcfg, t0
    csrwi mapctl, 1                     # EN, RISK 0
    csrr a0, mapstat
    li   t6, 0x38                       # EN | sleep | DIV 2 | NORMAL
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 4                          # NORMAL = clk / 4
    jal  ra, gated_loop
    mv   s2, a0
    li   t6, 550                        # 200 core cycles x 3 stopped cycles
    bltu a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 5                          # WARNING = clk / 2
    csrwi mapctl, 5                     # RISK 1
    addi s11, s11, 1
    csrr a0, mapstat
    andi a1, a0, 0xF
    li   t6, 0x5                        # DIV 1, WARNING
    bne  a1, t6, fail
    srli a1, a0, 12
    andi a1, a1, 0xF
    li   t6, 1                          # reason: risk
    bne  a1, t6, fail
    jal  ra, gated_loop
    mv   s3, a0
    li   t6, 150
    bltu a0, t6, fail
    bgeu a0, s2, fail                   # fewer stopped cycles than NORMAL

# -----------------------------------------------------------------------------
    li   gp, 6                          # CRITICAL = full rate
    csrwi mapctl, 9                     # RISK 2
    addi s11, s11, 1
    csrr a0, mapstat
    andi a1, a0, 0x1F
    li   t6, 0x02                       # DIV 0, CRITICAL, no sleep
    bne  a1, t6, fail
    jal  ra, gated_loop
    bnez a0, fail                       # not a single stopped cycle

# -----------------------------------------------------------------------------
    li   gp, 7                          # CRITICAL: WFI does not sleep
    csrsi mlpctl, 1                     # SLEEP_EN
    csrr s2, mlpsleep
    li   t0, 100
    sw   t0, TIMER(s1)
    wfi
    csrr a0, mlpsleep
    sw   zero, TIMER(s1)
    bne  a0, s2, fail

# -----------------------------------------------------------------------------
    li   gp, 8                          # NORMAL: sleep allowed again
    csrwi mapctl, 1
    addi s11, s11, 1
    csrr s2, mlpsleep
    li   t0, 200
    sw   t0, TIMER(s1)
    wfi
    csrr a0, mlpsleep
    sw   zero, TIMER(s1)
    sub  a0, a0, s2
    li   t6, 100
    bltu a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 9                          # safety event wakes the sleeping core
    csrr s2, mlpsleep
    csrr s3, mlpwake
    lw   s4, IRQ_COUNT(s0)
    li   t0, (300 << 1)
    sw   t0, SAFETY(s1)                 # safety event in 300 cycles
    wfi                                 # MIE = 0: only the SAPMU can wake us
    addi s11, s11, 1
    csrr a0, mlpsleep
    sub  a0, a0, s2
    li   t6, 200
    bltu a0, t6, fail                   # really slept
    csrr a0, mlpwake
    sub  a0, a0, s3
    li   t6, 1
    bne  a0, t6, fail                   # one wake-up
    lw   a0, IRQ_COUNT(s0)
    bne  a0, s4, fail                   # no interrupt
    csrr a0, mapstat
    andi a1, a0, 3
    li   t6, 2
    bne  a1, t6, fail                   # CRITICAL
    srli a1, a0, 8
    andi a1, a1, 0xFF
    li   t6, 0x68                       # reason 6, flag ESTOP
    bne  a1, t6, fail
    csrwi mapack, 8                     # source still active: stays
    csrr a0, mapstat
    andi a1, a0, 3
    li   t6, 2
    bne  a1, t6, fail
    sw   zero, SAFETY(s1)               # source handled
    csrwi mapack, 8
    addi s11, s11, 1
    csrr a0, mapstat
    andi a1, a0, 3
    bnez a1, fail                       # NORMAL
    csrci mlpctl, 1

# -----------------------------------------------------------------------------
    li   gp, 10                         # correctable ECC -> WARNING
    li   t0, 0x116                      # ECC_THR 1
    csrw mapcfg, t0
    csrr s2, mecccorr
    li   t1, 0x5A5AC3C3
    csrwi meccinj, 1
    sw   t1, ECC_WORD(s0)               # stored with a 1-bit error
    lw   a0, ECC_WORD(s0)               # corrected on the fly
    bne  a0, t1, fail
    addi s11, s11, 1
    csrr a0, mecccorr
    sub  a0, a0, s2
    li   t6, 1
    bne  a0, t6, fail
    csrr a0, mapstat
    andi a1, a0, 3
    li   t6, 1
    bne  a1, t6, fail                   # WARNING
    srli a1, a0, 8
    li   t6, 0x0121                     # count 1, reason 2, flag ECC_WARN
    bne  a1, t6, fail
    csrwi mapack, 1
    addi s11, s11, 1
    csrr a0, mapstat
    andi a1, a0, 3
    bnez a1, fail

# -----------------------------------------------------------------------------
    li   gp, 11                         # uncorrectable ECC -> exception + CRITICAL
    csrr s2, meccunc
    lw   s3, EXC_COUNT(s0)
    csrwi meccinj, 2
    sw   t1, ECC_WORD(s0)               # 2-bit error
    lw   a0, ECC_WORD(s0)               # exception 26 (skipped)
    addi s11, s11, 1
    lw   a0, LAST_CAUSE(s0)
    li   t6, 26
    bne  a0, t6, fail
    lw   a0, EXC_COUNT(s0)
    sub  a0, a0, s3
    li   t6, 1
    bne  a0, t6, fail
    csrr a0, meccunc
    sub  a0, a0, s2
    li   t6, 1
    bne  a0, t6, fail
    csrr a0, mapstat
    andi a1, a0, 3
    li   t6, 2
    bne  a1, t6, fail
    srli a1, a0, 8
    andi a1, a1, 0xFF
    li   t6, 0x42                       # reason 4, flag ECC_UNC
    bne  a1, t6, fail
    sw   zero, ECC_WORD(s0)             # overwrite the bad word
    csrwi mapack, 2
    addi s11, s11, 1

# -----------------------------------------------------------------------------
    li   gp, 12                         # shadow-stack violation -> exception + CRITICAL
    lw   s3, EXC_COUNT(s0)
    jal  ra, victim                     # return address corrupted -> cause 24
    addi s11, s11, 1
    lw   a0, LAST_CAUSE(s0)
    li   t6, 24
    bne  a0, t6, fail
    lw   a0, EXC_COUNT(s0)
    sub  a0, a0, s3
    li   t6, 1
    bne  a0, t6, fail
    csrr a0, mapstat
    andi a1, a0, 3
    li   t6, 2
    bne  a1, t6, fail
    srli a1, a0, 8
    andi a1, a1, 0xFF
    li   t6, 0x54                       # reason 5, flag SEC
    bne  a1, t6, fail
    csrwi mapack, 4
    addi s11, s11, 1

# -----------------------------------------------------------------------------
    li   gp, 13                         # interrupt at clk / 4
    lw   s2, IRQ_COUNT(s0)
    li   t0, 80
    sw   t0, TIMER(s1)
    csrsi mstatus, 8
wait_13:
    lw   a0, IRQ_COUNT(s0)
    beq  a0, s2, wait_13
    csrci mstatus, 8
    lw   a0, LAST_CAUSE(s0)
    li   t6, 0x80000007
    bne  a0, t6, fail
    csrr a0, mapstat
    andi a1, a0, 0xF
    li   t6, 0x8                        # still NORMAL, DIV 2
    bne  a1, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 14                         # hardware critical wins over software risk
    csrwi mapctl, 5                     # RISK 1 -> WARNING
    addi s11, s11, 1
    jal  ra, victim                     # SEC -> CRITICAL
    addi s11, s11, 1
    csrwi mapctl, 1                     # RISK 0: must stay CRITICAL
    csrr a0, mapstat
    andi a1, a0, 3
    li   t6, 2
    bne  a1, t6, fail
    csrwi mapack, 4
    addi s11, s11, 1
    csrr a0, mapstat
    andi a1, a0, 3
    bnez a1, fail

# -----------------------------------------------------------------------------
    li   gp, 15                         # counters
    csrr a0, mapcycn
    beqz a0, fail
    csrr a0, mapcycw
    beqz a0, fail
    csrr a0, mapcycc
    beqz a0, fail
    csrr a0, maptrans
    bne  a0, s11, fail

# -----------------------------------------------------------------------------
    li   gp, 16                         # disable (from WARNING: a real transition)
    csrwi mapctl, 5                     # RISK 1 -> WARNING
    csrwi mapctl, 0                     # disable -> NORMAL
    csrr a0, mapstat
    li   t6, 0x8010                     # reason 8, sleep allowed, DIV 0, EN 0
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 17                         # LOCK
    csrwi mapctl, 3                     # EN | LOCK
    csrwi mapctl, 4                     # try EN = 0, RISK 1
    csrr a0, mapctl
    li   t6, 7                          # EN, LOCK stay, RISK 1 accepted
    bne  a0, t6, fail
    csrwi mapcfg, 0
    csrr a0, mapcfg
    li   t6, 0x116
    bne  a0, t6, fail                   # frozen
    csrwi mapctl, 0                     # RISK 0

    j    all_passed

# =============================================================================
gated_loop:                             # a0 = stopped core-clock cycles of 100 iterations
    csrr t1, mlpgated
    li   t0, 100
gl_1:
    addi t0, t0, -1
    bnez t0, gl_1
    csrr a0, mlpgated
    sub  a0, a0, t1
    ret

victim:                                 # corrupts its return address
    addi ra, ra, 8
    ret

all_passed:
    li   a0, 1
    sw   a0, TOHOST(s1)
pass_loop:
    j    pass_loop

fail:
    csrwi mapctl, 0
    slli a0, gp, 1
    ori  a0, a0, 1
    sw   a0, TOHOST(s1)
fail_loop:
    j    fail_loop

# =============================================================================
# trap handler
#   interrupt : count, stop the timer and MSIP
#   exception : count, record cause; 24 -> resume at the real return address
#               (msecexp), others -> skip the instruction
# =============================================================================
trap_handler:
    csrr t5, mcause
    sw   t5, LAST_CAUSE(s0)
    bgez t5, th_exception
    lw   t4, IRQ_COUNT(s0)
    addi t4, t4, 1
    sw   t4, IRQ_COUNT(s0)
    sw   zero, TIMER(s1)
    sw   zero, MSIP(s1)
    mret
th_exception:
    lw   t4, EXC_COUNT(s0)
    addi t4, t4, 1
    sw   t4, EXC_COUNT(s0)
    li   t4, 24
    beq  t5, t4, th_sec
    csrr t4, mepc
    addi t4, t4, 4
    csrw mepc, t4
    mret
th_sec:
    csrr t4, msecexp
    csrw mepc, t4
    mret
