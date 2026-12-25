# =============================================================================
# test_security.s  -  Self-checking test of the hardware shadow stack
#                     (runs on cpu_top_tb, results via the TOHOST device)
#
#  1  reset state: protection ON + trap ON
#  2  nested calls 3 deep (ra saved on the stack) -> no violation
#  3  call / return through t0 (x5), the alternate link register
#  4  ATTACK, protection ON : buffer overflow overwrites saved ra
#                             -> trap mcause 24, attack code NOT run,
#                                handler recovers to the real return address
#  5  ATTACK, monitor mode  : attack runs, violation is counted
#  6  ATTACK, protection OFF: attack runs, nothing counted (= normal RV32I)
#  7  recursion 25 deep (> 16 entries): correct result, no false alarm
#  8  timer interrupts during deep call chains: no false alarm
#  9  zero overhead: same cycle count with protection on and off
# 10  call through a register (jalr ra, 0(t1))
#
# gp = test number. t3/t4/t5 are reserved for the trap handler.
# =============================================================================

.equ DMEM,        0x20000000
.equ DEV,         0x4000F000
.equ TOHOST,      0x00
.equ CONSOLE,     0x04
.equ TIMER,       0x0C

.equ LAST_CAUSE,  0x100                 # written by the trap handler
.equ LAST_TVAL,   0x104
.equ IRQ_COUNT,   0x108
.equ REARM,       0x10C
.equ PAYLOAD,     0x200                 # attacker data (4 words)

.equ SEC_CAUSE,   24

reset:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s0, DMEM
    li   s1, DEV
    li   sp, 0x20001000

    # attacker payload: 3 filler words + address of evil code
    li   t1, 0x41414141
    sw   t1, PAYLOAD+0(s0)
    sw   t1, PAYLOAD+4(s0)
    sw   t1, PAYLOAD+8(s0)
    la   t1, evil
    sw   t1, PAYLOAD+12(s0)

# -----------------------------------------------------------------------------
    li   gp, 1                          # reset state
    csrr a0, msecctl
    li   t6, 3
    bne  a0, t6, fail
    csrr a0, msecfaults
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 2                          # nested calls
    li   a0, 1
    jal  ra, level1                     # a0 = ((1+1)*2)+3 = 7
    li   t6, 7
    bne  a0, t6, fail
    csrr a0, msecfaults
    bnez a0, fail
    csrr a0, msecstat
    andi a0, a0, 0xFF
    bnez a0, fail                       # depth back to 0

# -----------------------------------------------------------------------------
    li   gp, 3                          # link register t0 (x5)
    li   a0, 5
    jal  t0, add_ten_t0
    li   t6, 15
    bne  a0, t6, fail
    csrr a0, msecfaults
    bnez a0, fail
    csrr a0, msecstat                   # "jr t0" must have popped the entry
    andi a0, a0, 0xFF
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 4                          # ATTACK with protection ON
    sw   zero, LAST_CAUSE(s0)
    li   s4, 0                          # evil code sets s4 = 0xDEAD
    la   s5, after_attack_4             # (where evil code continues)
    jal  ra, victim
ret_point_4:                            # handler resumes here
after_attack_4:
    bnez s4, fail                       # evil code must NOT have run
    lw   a0, LAST_CAUSE(s0)
    li   t6, SEC_CAUSE
    bne  a0, t6, fail                   # mcause = 24
    lw   a0, LAST_TVAL(s0)
    la   t6, evil
    bne  a0, t6, fail                   # mtval = attacker address
    csrr a0, msecexp
    la   t6, ret_point_4
    bne  a0, t6, fail                   # the real return address
    csrr a0, msecgot
    la   t6, evil
    bne  a0, t6, fail
    csrr a0, msecfaults
    li   t6, 1
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 5                          # ATTACK in monitor mode
    csrwi msecctl, 1                    # enable, no trap
    sw   zero, LAST_CAUSE(s0)
    li   s4, 0
    la   s5, after_attack_5
    jal  ra, victim
    j    fail                           # never returns here normally
after_attack_5:
    li   t6, 0xDEAD
    bne  s4, t6, fail                   # attack succeeded (only monitored)
    lw   a0, LAST_CAUSE(s0)
    bnez a0, fail                       # no trap
    csrr a0, msecfaults
    li   t6, 2
    bne  a0, t6, fail                   # but it was counted

# -----------------------------------------------------------------------------
    li   gp, 6                          # ATTACK with protection OFF
    csrwi msecctl, 0
    li   s4, 0
    la   s5, after_attack_6
    jal  ra, victim
    j    fail
after_attack_6:
    li   t6, 0xDEAD
    bne  s4, t6, fail                   # attack works on a normal core
    csrr a0, msecfaults
    li   t6, 2
    bne  a0, t6, fail                   # nothing counted
    csrwi msecctl, 7                    # protection ON + trap + clear

# -----------------------------------------------------------------------------
    li   gp, 7                          # recursion 25 deep
    li   a0, 25
    jal  ra, sum_rec                    # 25+24+...+1 = 325
    li   t6, 325
    bne  a0, t6, fail
    csrr a0, msecfaults
    bnez a0, fail
    csrr a0, msecstat
    srli t6, a0, 8
    andi t6, t6, 1
    beqz t6, fail                       # overflow happened ...
    srli t6, a0, 16
    bnez t6, fail                       # ... and all lost entries unwound

# -----------------------------------------------------------------------------
    li   gp, 8                          # interrupts during deep calls
    sw   zero, IRQ_COUNT(s0)
    li   a0, 0x80                       # mie.MTIE
    csrw mie, a0
    csrsi mstatus, 8
    li   a0, 15
    sw   a0, REARM(s0)                  # timer fires every 15 cycles
    sw   a0, TIMER(s1)
    li   s6, 5
t8_loop:
    li   a0, 12
    jal  ra, sum_rec                    # 78
    li   t6, 78
    bne  a0, t6, fail
    addi s6, s6, -1
    bnez s6, t8_loop
    sw   zero, REARM(s0)
    csrci mstatus, 8
    sw   zero, TIMER(s1)
    lw   a0, IRQ_COUNT(s0)
    li   t6, 20
    blt  a0, t6, fail                   # many interrupts were taken
    csrr a0, msecfaults
    bnez a0, fail                       # and no false alarm

# -----------------------------------------------------------------------------
    li   gp, 9                          # zero cycle overhead
    csrwi msecctl, 3
    csrr s6, mcycle
    li   a0, 10
    jal  ra, sum_rec
    csrr s7, mcycle
    sub  s6, s7, s6                     # cycles with protection
    csrwi msecctl, 0
    csrr s7, mcycle
    li   a0, 10
    jal  ra, sum_rec
    csrr s8, mcycle
    sub  s7, s8, s7                     # cycles without protection
    csrwi msecctl, 7
    bne  s6, s7, fail

# -----------------------------------------------------------------------------
    li   gp, 10                         # call through a register
    la   t1, add_ten
    li   a0, 1
    jalr ra, 0(t1)
    li   t6, 11
    bne  a0, t6, fail
    csrr a0, msecfaults
    bnez a0, fail

# =============================================================================
pass:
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
# Functions
# =============================================================================

# level1/2/3: real nested calls, each saves ra on the stack
level1:
    addi sp, sp, -4
    sw   ra, 0(sp)
    addi a0, a0, 1
    jal  ra, level2
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret
level2:
    addi sp, sp, -4
    sw   ra, 0(sp)
    slli a0, a0, 1
    jal  ra, level3
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret
level3:
    addi a0, a0, 3
    ret

add_ten:
    addi a0, a0, 10
    ret

add_ten_t0:                             # returns through t0
    addi a0, a0, 10
    jr   t0

# sum_rec(n) = n + sum_rec(n-1), sum_rec(0) = 0  (recursive)
sum_rec:
    beqz a0, sum_done
    addi sp, sp, -8
    sw   ra, 4(sp)
    sw   a0, 0(sp)
    addi a0, a0, -1
    jal  ra, sum_rec
    lw   t1, 0(sp)
    add  a0, a0, t1
    lw   ra, 4(sp)
    addi sp, sp, 8
sum_done:
    ret

# -----------------------------------------------------------------------------
# victim: classic stack buffer overflow
#   12-byte local buffer at 0(sp), saved ra at 12(sp).
#   It copies 16 bytes of "input" into the buffer -> the last word
#   overwrites the saved return address with the attacker's address.
# -----------------------------------------------------------------------------
victim:
    addi sp, sp, -16
    sw   ra, 12(sp)                     # save return address
    addi t1, s0, PAYLOAD                # source = attacker data
    mv   t2, sp                         # destination = local buffer
    li   a1, 4                          # BUG: copies 4 words into a 3-word buffer
copy_loop:
    lw   a2, 0(t1)
    sw   a2, 0(t2)
    addi t1, t1, 4
    addi t2, t2, 4
    addi a1, a1, -1
    bnez a1, copy_loop
    lw   ra, 12(sp)                     # ra is now the attacker's address
    addi sp, sp, 16
    ret                                 # <-- the hijacked return

# "attacker" code: proves it ran by setting s4, then continues the test
evil:
    li   s4, 0xDEAD
    jr   s5

# =============================================================================
# Trap handler (uses t3, t4, t5 only)
# =============================================================================
trap_handler:
    csrr t5, mcause
    bltz t5, th_interrupt
    sw   t5, LAST_CAUSE(s0)
    csrr t4, mtval
    sw   t4, LAST_TVAL(s0)
    li   t3, SEC_CAUSE
    bne  t5, t3, th_other

    # security violation: resume at the REAL return address saved by the
    # hardware (the attacker's return was never executed)
    csrr t4, msecexp
    csrw mepc, t4
    mret

th_other:                               # other exceptions: skip instruction
    csrr t4, mepc
    addi t4, t4, 4
    csrw mepc, t4
    mret

th_interrupt:                           # timer: re-arm and count
    lw   t4, REARM(s0)
    sw   t4, TIMER(s1)
    lw   t4, IRQ_COUNT(s0)
    addi t4, t4, 1
    sw   t4, IRQ_COUNT(s0)
    mret
