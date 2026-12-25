# =============================================================================
# test_ecc.s  -  Self-checking test of the SEC-DED ECC, using the CPU's own
#                error injection (CSR meccinj). Runs on cpu_top_tb, ECC = 1.
#
#  1  reset values: meccinj = mecccorr = meccunc = 0
#  2  1-bit error injected by a store: the load returns the correct value,
#     mecccorr = 1, meccinj cleared by the store
#  3  the corrected word was scrubbed: loading it again corrects nothing
#  4  lbu / lh from a word with a 1-bit error: corrected
#  5  2-bit error: the load raises exception 26 (mtval = address),
#     meccunc = 1, the destination register is not written
#  6  byte store into a word with a 2-bit error -> exception 26
#  7  a full-word store repairs the bad word
#  8  byte store into a word with a 1-bit error: old bytes corrected and
#     merged (read-modify-write), mecccorr incremented
#  9  meccinj is not used up by a store to the bus (only DMEM stores)
#
# gp = test number. t3/t4/t5 are reserved for the trap handler.
# =============================================================================

.equ DMEM,        0x20000000
.equ DEV,         0x4000F000
.equ TOHOST,      0x00
.equ SCRATCH,     0x10

.equ LAST_CAUSE,  0x100                 # written by the trap handler
.equ LAST_TVAL,   0x104
.equ W1,          0x200                 # test words
.equ W2,          0x204
.equ W3,          0x208
.equ W4,          0x20C

reset:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s0, DMEM
    li   s1, DEV

# -----------------------------------------------------------------------------
    li   gp, 1                          # reset values
    csrr a0, meccinj
    bnez a0, fail
    csrr a0, mecccorr
    bnez a0, fail
    csrr a0, meccunc
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 2                          # 1-bit error corrected
    li   s2, 0x13572468
    csrwi meccinj, 1
    sw   s2, W1(s0)                     # stored with bit 0 flipped
    csrr a0, meccinj
    bnez a0, fail                       # used up by the store
    lw   a1, W1(s0)
    bne  a1, s2, fail                   # corrected value
    csrr a0, mecccorr
    li   t6, 1
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 3                          # scrubbed
    lw   a1, W1(s0)
    bne  a1, s2, fail
    csrr a0, mecccorr
    li   t6, 1
    bne  a0, t6, fail                   # nothing left to correct

# -----------------------------------------------------------------------------
    li   gp, 4                          # byte / half loads
    csrwi meccinj, 1
    sw   s2, W2(s0)
    lbu  a1, W2(s0)
    li   t6, 0x68
    bne  a1, t6, fail
    csrwi meccinj, 1
    sw   s2, W2(s0)
    lh   a1, W2+2(s0)
    li   t6, 0x1357
    bne  a1, t6, fail
    csrr a0, mecccorr
    li   t6, 3
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 5                          # 2-bit error -> exception 26
    li   a1, 0x55
    csrwi meccinj, 2
    sw   s2, W3(s0)
    sw   zero, LAST_CAUSE(s0)
    lw   a1, W3(s0)                     # traps, a1 must keep 0x55
    li   t6, 0x55
    bne  a1, t6, fail
    lw   a0, LAST_CAUSE(s0)
    li   t6, 26
    bne  a0, t6, fail
    lw   a0, LAST_TVAL(s0)
    addi t6, s0, W3
    bne  a0, t6, fail                   # mtval = address
    csrr a0, meccunc
    li   t6, 1
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 6                          # byte store into the bad word -> 26
    sw   zero, LAST_CAUSE(s0)
    sb   s2, W3+1(s0)
    lw   a0, LAST_CAUSE(s0)
    li   t6, 26
    bne  a0, t6, fail
    csrr a0, meccunc
    li   t6, 2
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 7                          # full store repairs it
    li   t0, 0x0BADF00D
    sw   t0, W3(s0)
    sw   zero, LAST_CAUSE(s0)
    lw   a1, W3(s0)
    bne  a1, t0, fail
    lw   a0, LAST_CAUSE(s0)
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 8                          # byte store into a 1-bit-error word
    li   t0, 0x11223344
    csrwi meccinj, 1
    sw   t0, W4(s0)                     # stored as 0x11223345 + check bits of 0x11223344
    li   t1, 0xAB
    sb   t1, W4+2(s0)                   # merge into the CORRECTED word
    lw   a1, W4(s0)
    li   t6, 0x11AB3344
    bne  a1, t6, fail
    csrr a0, mecccorr
    li   t6, 4
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 9                          # bus stores do not consume meccinj
    csrwi meccinj, 1
    sw   t0, SCRATCH(s1)
    csrr a0, meccinj
    li   t6, 1
    bne  a0, t6, fail
    sw   t0, W1(s0)                     # this one takes it
    csrr a0, meccinj
    bnez a0, fail
    lw   a1, W1(s0)
    bne  a1, t0, fail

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

# exceptions are recorded and skipped
trap_handler:
    csrr t5, mcause
    sw   t5, LAST_CAUSE(s0)
    csrr t4, mtval
    sw   t4, LAST_TVAL(s0)
    csrr t4, mepc
    addi t4, t4, 4
    csrw mepc, t4
    mret
