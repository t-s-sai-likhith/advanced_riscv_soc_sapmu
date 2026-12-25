# =============================================================================
# test_pmp_dd.s  -  Self-checking test of the project-specific PMP DEFAULT-DENY
#                   policy (CSR mpmppol 0x7C8); also lock-stepped with the golden model
#
#  1  mpmppol: reset 0, WARL (only bits 0, 1, 7 stored)
#  2  compatibility mode (reset): an access that matches no entry is allowed
#  3  firmware covers code (TOR), data (NAPOT 2 KB) and the device page (NAPOT
#     32 B) with entries, then turns DENY_DATA + DENY_EXEC on: execution and
#     covered accesses continue; unmatched load -> cause 5, store -> cause 7,
#     unmatched peripheral -> cause 5 (the access never reaches the bus)
#  4  misaligned has priority over the default-deny fault (cause 4)
#  5  region boundary: last covered word / byte allowed, next word denied
#  6  DENY_EXEC: a fetch outside every entry -> cause 1 (mtval = PC); with
#     only DENY_DATA the same code runs
#  7  a matching entry decides, not the default policy: locked R-only NA4 word
#     outside the data region -> load allowed, store -> cause 7, neighbour -> 5;
#     the lowest-numbered matching entry wins: unlocked entry 2 moved over
#     that word allows the store although locked entry 3 forbids it
#  9  no cycle overhead: a fixed workload takes the same mcycle count with the
#     policy off and on (checked before 8)
#  8  mpmppol LOCK: frozen until reset
#
# gp = test number. t3/t4/t5 + DMEM 0x100..: trap handler.
# =============================================================================

.equ DMEM,        0x20000000
.equ DEV,         0x4000F000
.equ TOHOST,      0x00
.equ SCRATCH,     0x10

.equ EXC_COUNT,   0x100
.equ LAST_CAUSE,  0x104
.equ LAST_TVAL,   0x108

reset:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s0, DMEM
    li   s1, DEV
    li   s3, DMEM + 0x800               # base for the addresses beyond +2047

# -----------------------------------------------------------------------------
    li   gp, 1
    csrr a0, mpmppol
    bnez a0, fail
    li   t0, 0x7D                       # (not DENY_EXEC: no entry covers the code yet;
    csrw mpmppol, t0                    #  no memory access while DENY_DATA is on)
    csrr a0, mpmppol
    csrw mpmppol, zero
    li   t6, 0x01                       # bits 6:2 not stored
    bne  a0, t6, fail
    csrr a0, mpmppol
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 2                          # no entry, policy off: allowed
    li   t0, 0x12345678
    sw   t0, 0(s3)
    lw   a0, 0(s3)
    bne  a0, t0, fail
    lw   a0, EXC_COUNT(s0)
    bnez a0, fail

# -----------------------------------------------------------------------------
    li   gp, 3                          # cover code / data / device, then deny the rest
    li   t0, 0x1000 >> 2                # entry 0: TOR [0, 0x1000)      code
    csrw pmpaddr0, t0
    li   t0, 0x080000FF                 # entry 1: NAPOT 2 KB at DMEM  data
    csrw pmpaddr1, t0
    li   t0, 0x10003C03                 # entry 2: NAPOT 32 B at DEV   device
    csrw pmpaddr2, t0
    li   t0, 0x001B1B0F                 # (unlocked: R W X for M-mode anyway)
    csrw pmpcfg0, t0
    csrwi mpmppol, 3                    # DENY_DATA | DENY_EXEC
    li   t0, 0x11
    sw   t0, 0x7F0(s0)                  # covered store
    lw   a0, 0x7F0(s0)
    bne  a0, t0, fail
    sw   t0, SCRATCH(s1)                # covered device word
    lw   a0, SCRATCH(s1)
    bne  a0, t0, fail
    lw   a0, 0(s3)                  # unmatched load -> 5
    li   a1, 5
    li   a2, 0x20000800
    jal  ra, expect_exc
    sw   t0, 0(s3)                  # unmatched store -> 7
    li   a1, 7
    jal  ra, expect_exc
    li   t1, 0x40000000
    lw   a0, 0(t1)                      # unmatched peripheral (UART) -> 5
    li   a1, 5
    li   a2, 0x40000000
    jal  ra, expect_exc
    lw   a0, 0x40(s1)                   # device page outside the 32 B entry -> 5
    li   a1, 5
    li   a2, 0x4000F040
    jal  ra, expect_exc

# -----------------------------------------------------------------------------
    li   gp, 4                          # misaligned first
    lw   a0, 2(s3)
    li   a1, 4
    li   a2, 0x20000802
    jal  ra, expect_exc

# -----------------------------------------------------------------------------
    li   gp, 5                          # boundary
    lw   a0, 0x7FC(s0)                  # last covered word
    lbu  a0, 0x7FF(s0)                  # last covered byte
    lw   a0, EXC_COUNT(s0)
    bne  a0, s2, fail                   # no new exception
    lb   a0, 0(s3)                  # first byte after the region
    li   a1, 5
    li   a2, 0x20000800
    jal  ra, expect_exc

# -----------------------------------------------------------------------------
    li   gp, 6                          # DENY_EXEC
    la   t0, far_func
    srli t0, t0, 2
    csrw pmpaddr0, t0                   # code entry now ends before far_func
    jal  ra, far_func                   # fetch fault -> handler returns to ra
    li   a1, 1
    la   a2, far_func
    jal  ra, expect_exc
    lw   a0, 0x120(s0)
    bnez a0, fail                       # far_func did not run
    csrwi mpmppol, 1                    # DENY_DATA only
    jal  ra, far_func
    lw   a0, 0x120(s0)
    li   t6, 1
    bne  a0, t6, fail                   # ran once
    csrwi mpmppol, 3
    li   t0, 0x1000 >> 2
    csrw pmpaddr0, t0                   # whole IMEM covered again

# -----------------------------------------------------------------------------
    li   gp, 7                          # matching entry decides
    li   t0, 0x08000240                 # entry 3: locked NA4, R only, at DMEM+0x900
    csrw pmpaddr3, t0
    li   t0, 0x911B1B0F
    csrw pmpcfg0, t0
    lw   a0, 0x100(s3)                  # matched (R): allowed although DENY_DATA
    lw   a0, EXC_COUNT(s0)
    bne  a0, s2, fail
    sw   t0, 0x100(s3)                  # locked, no W -> 7
    li   a1, 7
    li   a2, 0x20000900
    jal  ra, expect_exc
    lw   a0, 0x104(s3)                  # neighbour: no entry -> 5
    li   a1, 5
    li   a2, 0x20000904
    jal  ra, expect_exc
    li   t0, 0x0800024F                 # move entry 2 (unlocked) over DMEM+0x900:
    csrw pmpaddr2, t0                   # NAPOT 128 B at DMEM+0x900 (device uncovered)
    sw   t0, 0x100(s3)                  # entry 2 (unlocked) wins over entry 3
    lw   a0, EXC_COUNT(s0)
    bne  a0, s2, fail
    li   t0, 0x10003C03
    csrw pmpaddr2, t0                   # device page covered again

# -----------------------------------------------------------------------------
    li   gp, 9                          # zero cycle overhead (DENY_DATA off / on)
    csrwi mpmppol, 0
    jal  ra, dd_work
    mv   s4, a0
    csrwi mpmppol, 3
    jal  ra, dd_work
    bne  a0, s4, fail                   # identical cycle count
    li   gp, 8                          # LOCK
    li   t0, 0x81                       # DENY_DATA | LOCK
    csrw mpmppol, t0
    csrw mpmppol, zero
    csrr a0, mpmppol
    li   t6, 0x81
    bne  a0, t6, fail
    lw   a0, 0(s3)                  # still denied
    li   a1, 5
    li   a2, 0x20000800
    jal  ra, expect_exc

    j    all_passed

# dd_work: a0 = mcycle count of a fixed load / store / device workload
dd_work:
    csrr t1, mcycle
    li   t0, 16
dw_loop:
    lw   t6, 0x700(s0)
    sw   t6, 0x704(s0)
    sw   t6, SCRATCH(s1)                # slow device (wait states)
    addi t0, t0, -1
    bnez t0, dw_loop
    csrr a0, mcycle
    sub  a0, a0, t1
    ret

# =============================================================================
# expect_exc: exactly one new exception (count in s2) with cause a1, mtval a2
# =============================================================================
expect_exc:
    lw   t6, EXC_COUNT(s0)
    addi s2, s2, 1
    bne  t6, s2, fail
    lw   t6, LAST_CAUSE(s0)
    bne  t6, a1, fail
    lw   t6, LAST_TVAL(s0)
    bne  t6, a2, fail
    ret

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
# trap handler: record, then skip the instruction; cause 1 (fetch fault):
# return to the caller (ra) instead
# =============================================================================
trap_handler:
    csrr t5, mcause
    sw   t5, LAST_CAUSE(s0)
    csrr t4, mtval
    sw   t4, LAST_TVAL(s0)
    lw   t4, EXC_COUNT(s0)
    addi t4, t4, 1
    sw   t4, EXC_COUNT(s0)
    li   t4, 1
    beq  t5, t4, th_fetch
    csrr t4, mepc
    addi t4, t4, 4
    csrw mepc, t4
    mret
th_fetch:
    csrw mepc, ra
    mret

# must stay the LAST code: entry 0 is cut off in front of it in test 6
far_func:
    lw   t0, 0x120(s0)
    addi t0, t0, 1
    sw   t0, 0x120(s0)
    ret
