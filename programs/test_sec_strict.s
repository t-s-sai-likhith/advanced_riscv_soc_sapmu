# =============================================================================
# test_sec_strict.s  -  Self-checking test of the STRICT shadow-stack overflow
#                       mode (msecctl[3]); also lock-stepped with the golden model
#
#  1  msecctl: reset 0x3, strict bit read / write, clear bit reads 0
#  2  ordinary calls / returns, nesting EXACTLY at the capacity (16): no fault
#  3  call beyond the capacity in strict trap mode: precise exception 24
#     (mepc = the call, mtval = call target, rd NOT written, no push),
#     msecstat strict-overflow bits, msecexp / msecgot; the handler drops to
#     compatible mode and retries -> the program completes correctly
#  4  after that recovery all returns are accepted, stack empty again
#  5  strict mode: a return with an empty shadow stack whose entries were lost
#     in compatible mode is a violation (not silently accepted)
#  6  strict + monitor mode: overflow only counted, the call executes
#  7  mismatched return in strict trap mode: normal violation (bit 10 = 0)
#  8  compatible mode unchanged: deep recursion, no fault
#  9  clear bit resets the overflow status
# 10  no cycle overhead: the same recursion takes the same mcycle count in
#     strict and in compatible mode
#
# gp = test number. t3/t4/t5 + DMEM words: trap handler.
# =============================================================================

.equ DMEM,        0x20000000
.equ DEV,         0x4000F000
.equ TOHOST,      0x00

.equ SEC_COUNT,   0x100                 # cause-24 traps
.equ OVF_COUNT,   0x104                 # of which strict overflows
.equ H_EPC,       0x108                 # recorded by the handler (overflow)
.equ H_TVAL,      0x10C
.equ H_RA,        0x110
.equ H_EXP,       0x114
.equ H_GOT,       0x118
.equ H_STAT,      0x11C

.equ MARK,        0x5A5A0000

reset:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s0, DMEM
    li   s1, DEV
    li   sp, 0x20001000

# -----------------------------------------------------------------------------
    li   gp, 1
    csrr a0, msecctl
    li   t6, 3
    bne  a0, t6, fail
    csrwi msecctl, 0xF                  # enable | trap | clear | strict
    csrr a0, msecctl
    li   t6, 0xB                        # clear bit reads 0
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 2                          # exactly 16 nested calls in strict mode
    li   a0, 16
    jal  ra, rec                        # level 1 .. 16
    csrr a0, msecfaults
    bnez a0, fail
    csrr a0, msecstat
    bnez a0, fail                       # empty, nothing lost, no overflow

# -----------------------------------------------------------------------------
    li   gp, 3                          # 17th call: precise strict-overflow trap
    li   a0, 16                         # 16 levels, the deepest calls 'leaf'
    li   a1, 1                          # (a1 = 1: call leaf at the bottom)
    jal  ra, rec
    lw   a0, SEC_COUNT(s0)
    li   t6, 1
    bne  a0, t6, fail
    lw   a0, OVF_COUNT(s0)
    li   t6, 1
    bne  a0, t6, fail
    lw   a0, H_EPC(s0)
    la   t6, site2
    bne  a0, t6, fail                   # mepc = the call
    lw   a0, H_TVAL(s0)
    la   t6, leaf
    bne  a0, t6, fail                   # mtval = call target
    lw   a0, H_RA(s0)
    li   t6, MARK
    bne  a0, t6, fail                   # rd (ra) not written by the trapped call
    lw   a0, H_EXP(s0)
    la   t6, site2
    addi t6, t6, 4
    bne  a0, t6, fail                   # msecexp = return address not saved
    lw   a0, H_GOT(s0)
    la   t6, leaf
    bne  a0, t6, fail                   # msecgot = call target
    lw   a0, H_STAT(s0)
    li   t6, 0x610                      # last = overflow, overflow seen, count 16
    bne  a0, t6, fail                   # (no push: still 16, not overflowed)
    lw   a0, 0x120(s0)
    li   t6, 1
    bne  a0, t6, fail                   # leaf really ran once (after the retry)

# -----------------------------------------------------------------------------
    li   gp, 4                          # after recovery (compatible mode)
    csrr a0, msecctl
    li   t6, 3
    bne  a0, t6, fail                   # handler switched to compatible mode
    csrr a0, msecstat
    li   t6, 0x700                      # empty, lost back to 0, overflowed / seen
    bne  a0, t6, fail
    csrr a0, msecfaults
    li   t6, 1
    bne  a0, t6, fail                   # only the overflow, no return violation

# -----------------------------------------------------------------------------
    li   gp, 5                          # strict: empty return with lost entries
    csrwi msecctl, 7                    # clear (compatible)
    sw   zero, SEC_COUNT(s0)
    li   a0, 18                         # 18 levels: 2 entries lost
    li   a1, 2                          # (a1 = 2: switch to strict at the bottom)
    jal  ra, rec
    lw   a0, SEC_COUNT(s0)
    li   t6, 2
    bne  a0, t6, fail                   # the 2 unverifiable returns trapped
    csrr a0, msecfaults
    li   t6, 2
    bne  a0, t6, fail
    csrr a0, msecstat
    srli a0, a0, 9
    andi a0, a0, 3
    bnez a0, fail                       # not an overflow (bits 9, 10 = 0)

# -----------------------------------------------------------------------------
    li   gp, 6                          # strict + monitor: counted, not trapped
    csrwi msecctl, 0xD                  # enable | clear | strict, no trap
    sw   zero, SEC_COUNT(s0)
    li   a0, 17
    li   a1, 0
    jal  ra, rec
    lw   a0, SEC_COUNT(s0)
    bnez a0, fail                       # no trap
    csrr a0, msecfaults
    li   t6, 2                          # overflow + unverifiable last return
    bne  a0, t6, fail
    csrr a0, msecstat
    li   t6, 0x300                      # overflow seen, last = return, empty
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 7                          # mismatched return in strict trap mode
    csrwi msecctl, 0xF
    sw   zero, SEC_COUNT(s0)
    jal  ra, victim
after7:
    lw   a0, SEC_COUNT(s0)
    li   t6, 1
    bne  a0, t6, fail
    csrr a0, msecstat
    bnez a0, fail                       # popped, last = return (bit 10 = 0)
    csrr a0, msecgot
    la   t6, victim_bad
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 8                          # compatible mode: deep recursion, no fault
    csrwi msecctl, 7
    li   a0, 24
    li   a1, 0
    jal  ra, rec
    csrr a0, msecfaults
    bnez a0, fail
    csrr a0, msecstat
    li   t6, 0x100                      # overflowed, empty, nothing lost now
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 9                          # clear resets the overflow status
    csrwi msecctl, 7
    csrr a0, msecstat
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 10                         # zero cycle overhead of strict mode
    li   a1, 0                          # (same workload, within the capacity)
    csrr s2, mcycle
    li   a0, 12
    jal  ra, rec
    csrr s3, mcycle
    sub  s3, s3, s2                     # compatible mode
    csrwi msecctl, 0xF                  # strict
    csrr s2, mcycle
    li   a0, 12
    jal  ra, rec
    csrr s4, mcycle
    sub  s4, s4, s2
    bne  s3, s4, fail                   # identical cycle count
    csrwi msecctl, 3

    j    all_passed

# =============================================================================
# rec(a0 = depth, a1 = mode): recursive, saves ra / a0 on the stack
#   at the bottom (a0 == 1):  a1 = 1 -> call 'leaf' with ra = MARK
#                             a1 = 2 -> switch to strict mode
# =============================================================================
rec:
    addi sp, sp, -8
    sw   ra, 4(sp)
    sw   a0, 0(sp)
    li   t0, 1
    beq  a0, t0, rec_bottom
    addi a0, a0, -1
    jal  ra, rec
    j    rec_out
rec_bottom:
    li   t0, 1
    bne  a1, t0, rec_b2
    li   ra, MARK
site2:
    jal  ra, leaf                       # 17th entry
    j    rec_out
rec_b2:
    li   t0, 2
    bne  a1, t0, rec_out
    csrsi msecctl, 8                    # strict from here on
rec_out:
    lw   a0, 0(sp)
    lw   ra, 4(sp)
    addi sp, sp, 8
    ret

leaf:
    lw   t0, 0x120(s0)
    addi t0, t0, 1
    sw   t0, 0x120(s0)
    ret

victim:                                 # return address corrupted
    la   ra, victim_bad
    ret                                 # -> violation, handler continues at victim_bad
victim_bad:
    j    after7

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
# trap handler (cause 24 only)
#   strict overflow (msecstat[10]): record state, switch to compatible mode,
#                                   retry the call (MRET to mepc)
#   bad return:                      continue at the target (mtval)
# =============================================================================
trap_handler:
    csrr t5, mcause
    li   t4, 24
    bne  t5, t4, fail
    lw   t4, SEC_COUNT(s0)
    addi t4, t4, 1
    sw   t4, SEC_COUNT(s0)
    csrr t5, msecstat
    srli t3, t5, 10
    andi t3, t3, 1
    beqz t3, th_ret
    sw   t5, H_STAT(s0)
    sw   ra, H_RA(s0)
    csrr t4, mepc
    sw   t4, H_EPC(s0)
    csrr t4, mtval
    sw   t4, H_TVAL(s0)
    csrr t4, msecexp
    sw   t4, H_EXP(s0)
    csrr t4, msecgot
    sw   t4, H_GOT(s0)
    lw   t4, OVF_COUNT(s0)
    addi t4, t4, 1
    sw   t4, OVF_COUNT(s0)
    csrci msecctl, 8                    # compatible mode, retry the call
    mret
th_ret:
    csrr t4, mtval
    csrw mepc, t4
    mret
