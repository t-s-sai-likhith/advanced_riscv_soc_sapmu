# =============================================================================
# fi_workload.s  -  workload for the FAULT-INJECTION campaign (ecc_fault_tb)
#
# Keeps data moving through the register file and the data memory:
#   * fills a 64-word table in DMEM
#   * 4 passes: every word is read, mixed into a running signature and
#     written back (so a corrupted word or register changes the result)
#   * writes the final signature to the device (SIG) and stops (TOHOST)
#
# The trap handler reports what happened:
#   exception 25 / 26 (uncorrectable ECC error) -> DETECT = cause
#   any other exception (e.g. a corrupted pointer)  -> DETECT = 0xEE
#
# Device (ecc_fault_tb): 0x00 TOHOST  0x20 SIG  0x24 DETECT
# =============================================================================

.equ DEV,      0x4000F000
.equ TOHOST,   0x00
.equ SIG,      0x20
.equ DETECT,   0x24
.equ DMEM,     0x20000000
.equ WORDS,    64
.equ PASSES,   4

start:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s1, DEV
    li   s0, DMEM

    # ---- fill the table: x(i+1) = x(i) * 69069 + 1 (shift-and-add) ----
    li   t1, 0x2545F491                 # x
    li   t2, 0                          # i
fill:
    slli t3, t1, 16                     # x * 69069 = x*65536 + x*3533
    li   t4, 3533
    mv   t5, t1
    li   t6, 0
mul:
    andi a0, t4, 1
    beqz a0, mul_skip
    add  t6, t6, t5
mul_skip:
    slli t5, t5, 1
    srli t4, t4, 1
    bnez t4, mul
    add  t1, t3, t6
    addi t1, t1, 1
    slli a1, t2, 2
    add  a1, a1, s0
    sw   t1, 0(a1)
    addi t2, t2, 1
    li   a2, WORDS
    bne  t2, a2, fill

    # ---- passes: signature mixing through memory and registers ----
    li   s2, 0x13579BDF                 # signature
    li   s3, 0                          # pass
pass_loop:
    li   t2, 0
word_loop:
    slli a1, t2, 2
    add  a1, a1, s0
    lw   a3, 0(a1)
    slli a4, s2, 5                      # signature = rotl(signature, 5) ^ word + i
    srli a5, s2, 27
    or   s2, a4, a5
    xor  s2, s2, a3
    add  s2, s2, t2
    xor  a3, a3, s2                     # word changes every pass
    sw   a3, 0(a1)
    addi t2, t2, 1
    li   a2, WORDS
    bne  t2, a2, word_loop
    addi s3, s3, 1
    li   a2, PASSES
    bne  s3, a2, pass_loop

    sw   s2, SIG(s1)
    li   t0, 1
    sw   t0, TOHOST(s1)
done:
    j    done

trap_handler:
    csrr a0, mcause
    li   a1, 25
    beq  a0, a1, report
    li   a1, 26
    beq  a0, a1, report
    li   a0, 0xEE                       # other exception: crashed
report:
    li   s1, DEV                        # (s1 itself may be the corrupted register)
    sw   a0, DETECT(s1)
    li   t0, 3
    sw   t0, TOHOST(s1)
halt:
    j    halt
