# =============================================================================
# test_pmp.s  -  Self-checking test of the memory protection (PMP)
#                (runs on cpu_top_tb, PMP = 1)
#
#  1  reset values: pmpcfg0 = pmpaddr0..3 = 0
#  2  WARL: bits 6:5 read as 0, W without R is stored as 0
#  3  an UNLOCKED entry does not restrict machine mode
#  4  priority: the lowest-numbered matching entry decides
#     (unlocked entry 0 in front of locked entry 1 -> allowed)
#  5  locked NA4 entry, no permissions: load -> cause 5, store -> cause 7,
#     mtval = address, memory unchanged
#  6  locked NAPOT entry, read-only 64 bytes: loads work, SW / SH / SB -> cause 7
#  7  misaligned store into the region: misaligned (6) wins over access fault
#  8  locked TOR entry over a code routine, no permissions: reading the code
#     -> cause 5, jumping into it -> instruction access fault (cause 1,
#     mtval = target), code outside the region still runs
#  9  lock rules: locked pmpcfg bytes and pmpaddr registers ignore writes,
#     the pmpaddr below a locked TOR entry is frozen too, an unlocked
#     pmpcfg byte can still be written
#
# gp = test number. t3/t4/t5 are reserved for the trap handler,
# s5 = where to continue after an instruction access fault.
# =============================================================================

.equ DMEM,        0x20000000
.equ DEV,         0x4000F000
.equ TOHOST,      0x00

.equ LAST_CAUSE,  0x100                 # written by the trap handler
.equ LAST_TVAL,   0x104
.equ RO_AREA,     0x400                 # 64-byte read-only region (entry 0)
.equ WORD_X,      0x500                 # no-access word (entry 1)

reset:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s0, DMEM
    li   s1, DEV

# -----------------------------------------------------------------------------
    li   gp, 1                          # reset values
    csrr a0, pmpcfg0
    bnez a0, fail
    csrr a0, pmpaddr0
    bnez a0, fail
    csrr a0, pmpaddr3
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 2                          # WARL
    li   t0, 0x027F7F7F                 # byte 3 = W only, bytes 0..2 = all bits but L
    csrw pmpcfg0, t0
    csrr a0, pmpcfg0
    li   t6, 0x001F1F1F
    bne  a0, t6, fail
    csrw pmpcfg0, zero

# -----------------------------------------------------------------------------
    li   gp, 3                          # unlocked entry: no effect on M-mode
    li   t0, (DMEM + WORD_X) >> 2
    csrw pmpaddr1, t0
    li   t0, 0x1000                     # entry 1: NA4, no permissions, NOT locked
    csrw pmpcfg0, t0
    li   t1, 0x12345678
    sw   t1, WORD_X(s0)
    lw   a0, WORD_X(s0)
    bne  a0, t1, fail
    sw   zero, LAST_CAUSE(s0)
    lw   a0, LAST_CAUSE(s0)
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 4                          # priority: unlocked entry 0 matches first
    li   t0, ((DMEM + WORD_X) >> 2) | 0x1F
    csrw pmpaddr0, t0                   # entry 0: NAPOT 256 bytes around WORD_X
    li   t0, 0x901F                     # entry 1: NA4 LOCKED, no perm; entry 0: NAPOT RWX
    csrw pmpcfg0, t0
    lw   a0, WORD_X(s0)
    bne  a0, t1, fail                   # allowed by entry 0
    lw   a0, LAST_CAUSE(s0)
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 5                          # locked NA4, no permissions
    li   t0, 0x9000                     # entry 0 OFF -> entry 1 decides
    csrw pmpcfg0, t0
    lw   a0, WORD_X(s0)                 # -> load access fault
    lw   a1, LAST_CAUSE(s0)
    li   t6, 5
    bne  a1, t6, fail
    lw   a1, LAST_TVAL(s0)
    addi t6, s0, WORD_X
    bne  a1, t6, fail
    sw   zero, LAST_CAUSE(s0)
    li   t2, 0xBAD
    sw   t2, WORD_X(s0)                 # -> store access fault
    lw   a1, LAST_CAUSE(s0)
    li   t6, 7
    bne  a1, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 6                          # locked NAPOT read-only region
    li   t1, 0x0BADC0DE
    sw   t1, RO_AREA+8(s0)              # (not protected yet)
    li   t0, ((DMEM + RO_AREA) >> 2) | 0x7
    csrw pmpaddr0, t0                   # 64 bytes at RO_AREA
    li   t0, 0x9099                     # entry 0: L | NAPOT | R ; entry 1 unchanged
    csrw pmpcfg0, t0
    lw   a0, RO_AREA+8(s0)
    bne  a0, t1, fail                   # reading allowed
    sw   zero, LAST_CAUSE(s0)
    sw   zero, RO_AREA+8(s0)
    lw   a1, LAST_CAUSE(s0)
    li   t6, 7
    bne  a1, t6, fail
    sw   zero, LAST_CAUSE(s0)
    sh   zero, RO_AREA+60(s0)
    lw   a1, LAST_CAUSE(s0)
    li   t6, 7
    bne  a1, t6, fail
    sw   zero, LAST_CAUSE(s0)
    sb   zero, RO_AREA+63(s0)
    lw   a1, LAST_CAUSE(s0)
    li   t6, 7
    bne  a1, t6, fail
    lw   a0, RO_AREA+8(s0)
    bne  a0, t1, fail                   # memory unchanged
    sw   zero, LAST_CAUSE(s0)
    sw   zero, RO_AREA+64(s0)           # first word after the region: allowed
    lw   a1, LAST_CAUSE(s0)
    bnez a1, fail

# -----------------------------------------------------------------------------
    li   gp, 7                          # misaligned beats access fault
    sw   zero, RO_AREA+2(s0)
    lw   a1, LAST_CAUSE(s0)
    li   t6, 6
    bne  a1, t6, fail
    sw   zero, LAST_CAUSE(s0)

# -----------------------------------------------------------------------------
    li   gp, 8                          # locked TOR region over code
    la   t0, forbidden
    srli t0, t0, 2
    csrw pmpaddr2, t0                   # entry 2: OFF, lower bound of entry 3
    la   t0, forbidden_end
    srli t0, t0, 2
    csrw pmpaddr3, t0
    li   t0, 0x88009099                 # entry 3: L | TOR, no permissions
    csrw pmpcfg0, t0
    la   t2, forbidden
    lw   a0, 0(t2)                      # read the code -> load access fault
    lw   a1, LAST_CAUSE(s0)
    li   t6, 5
    bne  a1, t6, fail
    la   s5, after_jump                 # continue here after the fetch fault
    li   a0, 0
    jalr zero, 0(t2)                    # jump into the protected code
    j    fail                           # (never reached)
after_jump:
    lw   a1, LAST_CAUSE(s0)
    li   t6, 1
    bne  a1, t6, fail                   # instruction access fault
    lw   a1, LAST_TVAL(s0)
    bne  a1, t2, fail                   # mtval = target
    bnez a0, fail                       # the protected code did not run

# -----------------------------------------------------------------------------
    li   gp, 9                          # lock rules
    csrr s2, pmpaddr0
    csrr s3, pmpaddr2
    li   t0, -1
    csrw pmpaddr0, t0                   # entry 0 locked
    csrw pmpaddr1, t0                   # entry 1 locked
    csrw pmpaddr2, t0                   # lower bound of locked TOR entry 3
    csrw pmpaddr3, t0                   # entry 3 locked
    csrr a0, pmpaddr0
    bne  a0, s2, fail
    csrr a0, pmpaddr2
    bne  a0, s3, fail
    csrr a0, pmpaddr3
    beq  a0, t0, fail
    li   t0, 0x00010000                 # try to clear everything; byte 2 -> R
    csrw pmpcfg0, t0
    csrr a0, pmpcfg0
    li   t6, 0x88019099                 # locked bytes 0, 1, 3 unchanged
    bne  a0, t6, fail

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

# exceptions: record cause / mtval; skip the instruction, except after an
# instruction access fault (continue at s5)
trap_handler:
    csrr t5, mcause
    sw   t5, LAST_CAUSE(s0)
    csrr t4, mtval
    sw   t4, LAST_TVAL(s0)
    li   t3, 1
    beq  t5, t3, th_fetch
    csrr t4, mepc
    addi t4, t4, 4
    csrw mepc, t4
    mret
th_fetch:
    csrw mepc, s5
    mret

# code protected by the locked TOR entry (no execute, no read)
forbidden:
    li   a0, 0xEE                       # must never run
    ret
forbidden_end:
