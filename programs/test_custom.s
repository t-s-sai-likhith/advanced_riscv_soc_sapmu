# =============================================================================
# test_custom.s  -  Self-checking test + BENCHMARK of the custom instructions
#                   (runs on cpu_top_tb, CUSTOM_EXT = 1)
#
# Correctness
#  1  mac   : accumulate, negative numbers, 32-bit wrap, rd = rs1, rd = x0
#  2  crc16 : CRC-16/MODBUS of "123456789" = 0x4B37, upper operand bits ignored
#  3  isqrt : 0, 1, 2, 3, 4, 99, 100, 2^31, 0xFFFE0000, 0xFFFE0001, 0xFFFFFFFF
#  4  isqrt : takes exactly 17 cycles
#  5  min / minu / max / maxu : signed and unsigned orderings
#  6  undefined custom encodings (funct3 = 5..7, bad funct7) -> illegal instruction
#  7  timer interrupt during isqrt: waits until isqrt is done, result correct
#
# Benchmark (software RV32I version vs custom instruction, same results checked)
#  B1 CRC-16 of a 32-byte frame
#  B2 RMS of 32 vibration samples (sum of squares + square root)
#  B3 minimum and maximum of 32 values
#  B4 16-tap FIR filter output (dot product)
# The cycle counts and speed-ups are printed on the console.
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
.equ LAST_EPC,    0x108
.equ IRQ_COUNT,   0x10C
.equ STR,         0x200                 # "123456789"
.equ BUF,         0x300                 # 32 test values
.equ TAPS,        0x400                 # 16 filter taps

reset:
    la   t0, trap_handler
    csrw mtvec, t0
    li   s0, DMEM
    li   s1, DEV
    li   sp, 0x20001000
    li   t0, 0x080
    csrw mie, t0

    # "123456789"
    li   t0, 0x34333231
    sw   t0, STR+0(s0)
    li   t0, 0x38373635
    sw   t0, STR+4(s0)
    li   t0, 0x39
    sw   t0, STR+8(s0)

    # 32 test values: x(i+1) = x(i) * 1103515245 + 12345 (LCG), signed 12-bit samples
    li   t0, 0
    li   t1, 0x1234
fill:
    li   t2, 1103515245
    li   a0, 0
    mac  a0, t1, t2
    li   t2, 12345
    add  t1, a0, t2
    srai a1, t1, 20                     # -2048 .. 2047
    slli t2, t0, 2
    add  t2, t2, s0
    sw   a1, BUF(t2)
    andi a2, t0, 15
    slli a2, a2, 2
    add  a2, a2, s0
    andi a3, t1, 0xFF
    addi a3, a3, -100
    sw   a3, TAPS(a2)                   # taps (last 16 values win)
    addi t0, t0, 1
    li   t2, 32
    bne  t0, t2, fill

# -----------------------------------------------------------------------------
    li   gp, 1                          # mac
    li   a0, 10
    li   a1, 6
    li   a2, 7
    mac  a0, a1, a2                     # 10 + 42
    li   t6, 52
    bne  a0, t6, fail
    li   a1, -3
    mac  a0, a1, a2                     # 52 - 21
    li   t6, 31
    bne  a0, t6, fail
    li   a1, 0x10000
    li   a2, 0x10001
    li   a0, 5
    mac  a0, a1, a2                     # 0x1_0001_0000 + 5 -> low 32 bits
    li   t6, 0x00010005
    bne  a0, t6, fail
    li   a1, 9
    mac  a1, a1, a1                     # rd = rs1 = rs2: 9 + 81
    li   t6, 90
    bne  a1, t6, fail
    mac  x0, a1, a1                     # no write to x0
    bnez x0, fail

# -----------------------------------------------------------------------------
    li   gp, 2                          # crc16
    li   a0, 0xABCDFFFF                 # upper 16 bits must be ignored
    li   t0, 0
crc_loop:
    add  t1, s0, t0
    lbu  t2, STR(t1)
    li   t3, 0x100
    or   t2, t2, t3                     # byte operand: upper bits ignored
    crc16 a0, a0, t2
    addi t0, t0, 1
    li   t1, 9
    bne  t0, t1, crc_loop
    li   t6, 0x4B37
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 3                          # isqrt
    li   a0, 0x0
    isqrt a2, a0
    li   t6, 0
    bne  a2, t6, fail
    li   a0, 0x1
    isqrt a2, a0
    li   t6, 1
    bne  a2, t6, fail
    li   a0, 0x2
    isqrt a2, a0
    li   t6, 1
    bne  a2, t6, fail
    li   a0, 0x3
    isqrt a2, a0
    li   t6, 1
    bne  a2, t6, fail
    li   a0, 0x4
    isqrt a2, a0
    li   t6, 2
    bne  a2, t6, fail
    li   a0, 0x63
    isqrt a2, a0
    li   t6, 9
    bne  a2, t6, fail
    li   a0, 0x64
    isqrt a2, a0
    li   t6, 10
    bne  a2, t6, fail
    li   a0, 0x80000000
    isqrt a2, a0
    li   t6, 46340
    bne  a2, t6, fail
    li   a0, 0xfffe0000
    isqrt a2, a0
    li   t6, 65534
    bne  a2, t6, fail
    li   a0, 0xfffe0001
    isqrt a2, a0
    li   t6, 65535
    bne  a2, t6, fail
    li   a0, 0xffffffff
    isqrt a2, a0
    li   t6, 65535
    bne  a2, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 4                          # isqrt = 17 cycles
    li   a0, 123456789
    csrr a1, mcycle
    isqrt a2, a0
    csrr a3, mcycle
    sub  a3, a3, a1
    li   t6, 18                         # 17 for isqrt + 1 for the csrr
    bne  a3, t6, fail
    li   t6, 11111
    bne  a2, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 5                          # min / max
    li   a0, -5
    li   a1, 3
    min  a2, a0, a1
    bne  a2, a0, fail                   # signed: -5 < 3
    minu a2, a0, a1
    bne  a2, a1, fail                   # unsigned: 3 < 0xFFFFFFFB
    max  a2, a0, a1
    bne  a2, a1, fail
    maxu a2, a0, a1
    bne  a2, a0, fail
    li   a0, 0x80000000
    li   a1, 0x7FFFFFFF
    min  a2, a0, a1
    bne  a2, a0, fail
    maxu a2, a0, a1
    bne  a2, a0, fail
    max  a2, a1, a1
    bne  a2, a1, fail                   # equal operands

# -----------------------------------------------------------------------------
    li   gp, 6                          # undefined custom encodings trap
    sw   zero, LAST_CAUSE(s0)
bad1:
    .word 0x00C5D50B                    # funct3 = 5
    lw   a0, LAST_CAUSE(s0)
    li   t6, 2
    bne  a0, t6, fail
    lw   a0, LAST_TVAL(s0)
    li   t6, 0x00C5D50B
    bne  a0, t6, fail                   # mtval = the instruction
    sw   zero, LAST_CAUSE(s0)
    .word 0x04C5850B                    # mac with funct7 = 2
    lw   a0, LAST_CAUSE(s0)
    li   t6, 2
    bne  a0, t6, fail
    sw   zero, LAST_CAUSE(s0)
    .word 0x00C5F50B                    # funct3 = 7
    lw   a0, LAST_CAUSE(s0)
    li   t6, 2
    bne  a0, t6, fail

# -----------------------------------------------------------------------------
    li   gp, 7                          # interrupt during isqrt
    sw   zero, IRQ_COUNT(s0)
    li   a0, 1000000
    li   t0, 4
    sw   t0, TIMER(s1)                  # fires during the isqrt
    csrsi mstatus, 8
    nop
isq7:
    isqrt a2, a0
after7:
    nop
    csrci mstatus, 8
    li   t6, 1000
    bne  a2, t6, fail
    lw   a0, IRQ_COUNT(s0)
    li   t6, 1
    bne  a0, t6, fail
    lw   a0, LAST_EPC(s0)
    la   t6, after7
    bne  a0, t6, fail                   # taken after the isqrt completed

# =============================================================================
# BENCHMARKS
# =============================================================================
    li   gp, 20
    print "\n  benchmark            software   custom    speed-up\n"

    # ---------------- B1 CRC-16 of 32 bytes ----------------
    csrr s4, mcycle
    li   a0, 0xFFFF
    li   s2, 0
b1_sw:
    add  t1, s0, s2
    lbu  t2, BUF(t1)
    jal  ra, crc16_sw
    addi s2, s2, 1
    li   t1, 32
    bne  s2, t1, b1_sw
    csrr s5, mcycle
    mv   s6, a0                         # software result
    csrr s7, mcycle
    li   a0, 0xFFFF
    li   s2, 0
b1_hw:
    add  t1, s0, s2
    lbu  t2, BUF(t1)
    crc16 a0, a0, t2
    addi s2, s2, 1
    li   t1, 32
    bne  s2, t1, b1_hw
    csrr s8, mcycle
    bne  a0, s6, fail
    print "  B1 CRC-16 32 bytes "
    jal  ra, report

    # ---------------- B2 RMS of 32 samples ----------------
    csrr s4, mcycle
    li   s6, 0                          # sum of squares
    li   s2, 0
b2_sw:
    slli t1, s2, 2
    add  t1, t1, s0
    lw   a0, BUF(t1)
    mv   a1, a0
    jal  ra, mul_sw                     # a0 = a0 * a1
    add  s6, s6, a0
    addi s2, s2, 1
    li   t1, 32
    bne  s2, t1, b2_sw
    srli a0, s6, 5                      # mean square
    jal  ra, isqrt_sw
    mv   s6, a0                         # software RMS
    csrr s5, mcycle
    csrr s7, mcycle
    li   a0, 0
    li   s2, 0
b2_hw:
    slli t1, s2, 2
    add  t1, t1, s0
    lw   a1, BUF(t1)
    mac  a0, a1, a1
    addi s2, s2, 1
    li   t1, 32
    bne  s2, t1, b2_hw
    srli a0, a0, 5
    isqrt a0, a0
    csrr s8, mcycle
    bne  a0, s6, fail
    print "  B2 RMS 32 samples  "
    jal  ra, report

    # ---------------- B3 min / max of 32 ----------------
    csrr s4, mcycle
    li   a2, 0x7FFFFFFF
    li   a3, 0x80000000
    li   s2, 0
b3_sw:
    slli t1, s2, 2
    add  t1, t1, s0
    lw   a0, BUF(t1)
    bge  a0, a2, b3_nomin
    mv   a2, a0
b3_nomin:
    ble  a0, a3, b3_nomax
    mv   a3, a0
b3_nomax:
    addi s2, s2, 1
    li   t1, 32
    bne  s2, t1, b3_sw
    csrr s5, mcycle
    mv   s6, a2
    mv   s9, a3
    csrr s7, mcycle
    li   a2, 0x7FFFFFFF
    li   a3, 0x80000000
    li   s2, 0
b3_hw:
    slli t1, s2, 2
    add  t1, t1, s0
    lw   a0, BUF(t1)
    min  a2, a2, a0
    max  a3, a3, a0
    addi s2, s2, 1
    li   t1, 32
    bne  s2, t1, b3_hw
    csrr s8, mcycle
    bne  a2, s6, fail
    bne  a3, s9, fail
    print "  B3 min/max of 32   "
    jal  ra, report

    # ---------------- B4 16-tap FIR ----------------
    csrr s4, mcycle
    li   s6, 0
    li   s2, 0
b4_sw:
    slli t1, s2, 2
    add  t1, t1, s0
    lw   a0, BUF(t1)
    lw   a1, TAPS(t1)
    jal  ra, mul_sw
    add  s6, s6, a0
    addi s2, s2, 1
    li   t1, 16
    bne  s2, t1, b4_sw
    csrr s5, mcycle
    csrr s7, mcycle
    li   a0, 0
    li   s2, 0
b4_hw:
    slli t1, s2, 2
    add  t1, t1, s0
    lw   a1, BUF(t1)
    lw   a2, TAPS(t1)
    mac  a0, a1, a2
    addi s2, s2, 1
    li   t1, 16
    bne  s2, t1, b4_hw
    csrr s8, mcycle
    bne  a0, s6, fail
    print "  B4 FIR 16 taps     "
    jal  ra, report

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
# Software versions (plain RV32I)
# =============================================================================

# a0 = crc, t2 = byte -> a0 = updated CRC-16/MODBUS (clobbers t3, t4, t5)
crc16_sw:
    xor  a0, a0, t2
    li   t3, 8
    li   t5, 0xA001
crc_bit:
    andi t4, a0, 1
    srli a0, a0, 1
    beqz t4, crc_next
    xor  a0, a0, t5
crc_next:
    addi t3, t3, -1
    bnez t3, crc_bit
    ret

# a0 = a0 * a1 (shift and add, low 32 bits; clobbers t3, t4)
mul_sw:
    mv   t3, a0
    li   a0, 0
mul_loop:
    beqz a1, mul_done
    andi t4, a1, 1
    beqz t4, mul_skip
    add  a0, a0, t3
mul_skip:
    slli t3, t3, 1
    srli a1, a1, 1
    j    mul_loop
mul_done:
    ret

# a0 = floor(sqrt(a0)) (digit by digit; clobbers t3, t4, t5)
isqrt_sw:
    li   t3, 0                          # res
    li   t4, 0x40000000                 # one
isq_loop:
    beqz t4, isq_done
    add  t5, t3, t4
    bltu a0, t5, isq_less
    sub  a0, a0, t5
    srli t3, t3, 1
    add  t3, t3, t4
    j    isq_shift
isq_less:
    srli t3, t3, 1
isq_shift:
    srli t4, t4, 2
    j    isq_loop
isq_done:
    mv   a0, t3
    ret

# =============================================================================
# Console output
# =============================================================================

# report: prints "software-cycles  custom-cycles  speed-up X.Y x"
#   software cycles = s5 - s4, custom cycles = s8 - s7
report:
    addi sp, sp, -4
    sw   ra, 0(sp)
    sub  a0, s5, s4
    mv   s10, a0
    li   a1, 8
    jal  ra, putdec_w
    sub  a0, s8, s7
    mv   s11, a0
    li   a1, 9
    jal  ra, putdec_w
    print "     "
    li   a1, 10                         # speed-up x10 = sw * 10 / hw
    mv   a0, s10
    jal  ra, mul_sw
    mv   a1, s11
    jal  ra, udiv                       # a0 = quotient
    li   a1, 10
    jal  ra, udiv                       # a0 = integer part, a1 = tenths
    mv   s3, a1
    jal  ra, putdec
    li   a0, '.'
    jal  ra, putc
    addi a0, s3, '0'
    jal  ra, putc
    print " x\n"
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret

# a0 / a1 -> a0 = quotient, a1 = remainder (unsigned, shift-subtract)
udiv:
    li   t3, 0                          # quotient
    li   t4, 0                          # remainder
    li   t5, 32
udiv_loop:
    slli t4, t4, 1
    srli t6, a0, 31
    or   t4, t4, t6
    slli a0, a0, 1
    slli t3, t3, 1
    bltu t4, a1, udiv_skip
    sub  t4, t4, a1
    ori  t3, t3, 1
udiv_skip:
    addi t5, t5, -1
    bnez t5, udiv_loop
    mv   a0, t3
    mv   a1, t4
    ret

# print a0 as unsigned decimal
putdec:
    addi sp, sp, -16
    sw   ra, 12(sp)
    sw   s2, 8(sp)
    sw   s3, 4(sp)
    li   s2, 0                          # digit count
pd_div:
    li   a1, 10
    jal  ra, udiv
    addi a1, a1, '0'
    addi sp, sp, -4
    sw   a1, 0(sp)
    addi s2, s2, 1
    bnez a0, pd_div
pd_out:
    lw   a0, 0(sp)
    addi sp, sp, 4
    jal  ra, putc
    addi s2, s2, -1
    bnez s2, pd_out
    lw   s3, 4(sp)
    lw   s2, 8(sp)
    lw   ra, 12(sp)
    addi sp, sp, 16
    ret

# print a0 right-aligned in a field of a1 characters
putdec_w:
    addi sp, sp, -12
    sw   ra, 8(sp)
    sw   a0, 4(sp)
    sw   s2, 0(sp)
    mv   s2, a1                         # spaces = width - digits
    li   t3, 10
pw_count:
    addi s2, s2, -1
    bltu a0, t3, pw_pad
    li   t4, 10
    mv   t5, t3
    slli t3, t3, 3                      # t3 = t3 * 10
    add  t3, t3, t5
    add  t3, t3, t5
    j    pw_count
pw_pad:
    blez s2, pw_num
    li   a0, ' '
    jal  ra, putc
    addi s2, s2, -1
    j    pw_pad
pw_num:
    lw   a0, 4(sp)
    jal  ra, putdec
    lw   s2, 0(sp)
    lw   ra, 8(sp)
    addi sp, sp, 12
    ret

# print the bytes of a0, LSB first, until a zero byte (used by "print")
putw:
    andi t3, a0, 0xFF
    beqz t3, putw_done
    sw   t3, CONSOLE(s1)
    srli a0, a0, 8
    bnez a0, putw
putw_done:
    ret

putc:
    sw   a0, CONSOLE(s1)
    ret

# =============================================================================
# trap handler: exceptions are recorded and skipped, the timer is stopped
# =============================================================================
trap_handler:
    csrr t5, mcause
    sw   t5, LAST_CAUSE(s0)
    csrr t4, mtval
    sw   t4, LAST_TVAL(s0)
    csrr t4, mepc
    sw   t4, LAST_EPC(s0)
    bltz t5, th_irq
    addi t4, t4, 4
    csrw mepc, t4
    mret
th_irq:
    sw   zero, TIMER(s1)
    lw   t4, IRQ_COUNT(s0)
    addi t4, t4, 1
    sw   t4, IRQ_COUNT(s0)
    mret

