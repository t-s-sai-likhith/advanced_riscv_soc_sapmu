# =============================================================================
# sensor_avg.s  -  IoT temperature monitor (port of the earlier IoT CPU demo)
#
#   1. Fill 64 temperature samples in DMEM (pattern 30, 32, 31, 35 ...)
#   2. Average them  (sum >> 6)
#   3. Compare against a threshold, store the alert flag
#   4. Print "TEMP HIGH" or "TEMP OK" on the console
#   5. Self-check: expected average 32, alert = 1 (32 > 30)
# =============================================================================

.equ DMEM,       0x20000000
.equ DEV,        0x4000F000
.equ TOHOST,     0x00
.equ CONSOLE,    0x04

.equ SAMPLES,    0x100              # sample buffer (DMEM offset)
.equ THRESHOLD,  0x200
.equ ALERT,      0x204
.equ AVERAGE,    0x208
.equ N_SAMPLES,  64

reset:
    li   s0, DMEM
    li   s1, DEV

# ---- 1. generate sensor samples -------------------------------------------
    addi a0, s0, SAMPLES            # pointer
    li   a1, 16                     # 16 groups of 4 samples
    li   t0, 30
    li   t1, 32
    li   t2, 31
    li   a2, 35
fill:
    sw   t0, 0(a0)
    sw   t1, 4(a0)
    sw   t2, 8(a0)
    sw   a2, 12(a0)
    addi a0, a0, 16
    addi a1, a1, -1
    bnez a1, fill

    li   a0, 30
    sw   a0, THRESHOLD(s0)

# ---- 2. average ------------------------------------------------------------
    addi s2, s0, SAMPLES            # pointer
    li   s3, N_SAMPLES              # counter
    li   s4, 0                      # sum
avg_loop:
    lw   a0, 0(s2)
    add  s4, s4, a0
    addi s2, s2, 4
    addi s3, s3, -1
    bnez s3, avg_loop
    srli s4, s4, 6                  # sum / 64
    sw   s4, AVERAGE(s0)

# ---- 3. threshold compare ---------------------------------------------------
    lw   s5, THRESHOLD(s0)
    slt  s6, s5, s4                 # alert = threshold < average
    sw   s6, ALERT(s0)

# ---- 4. report ----------------------------------------------------------------
    beqz s6, print_ok
    la   a0, msg_high
    j    print_msg
print_ok:
    la   a0, msg_ok
print_msg:
    jalr ra, 0(a0)                  # each message is a small routine

# ---- 5. self-check -------------------------------------------------------------
    li   gp, 1
    li   t6, 32
    bne  s4, t6, fail
    li   gp, 2
    li   t6, 1
    bne  s6, t6, fail

    li   a0, 1
    sw   a0, TOHOST(s1)
done:
    j    done

fail:
    slli a0, gp, 1
    ori  a0, a0, 1
    sw   a0, TOHOST(s1)
    j    done


# ---- console helpers (IMEM is not readable as data, so strings are code) ----
msg_high:
    li   a1, 'T'
    sw   a1, CONSOLE(s1)
    li   a1, 'E'
    sw   a1, CONSOLE(s1)
    li   a1, 'M'
    sw   a1, CONSOLE(s1)
    li   a1, 'P'
    sw   a1, CONSOLE(s1)
    li   a1, ' '
    sw   a1, CONSOLE(s1)
    li   a1, 'H'
    sw   a1, CONSOLE(s1)
    li   a1, 'I'
    sw   a1, CONSOLE(s1)
    li   a1, 'G'
    sw   a1, CONSOLE(s1)
    li   a1, 'H'
    sw   a1, CONSOLE(s1)
    li   a1, '\n'
    sw   a1, CONSOLE(s1)
    ret

msg_ok:
    li   a1, 'T'
    sw   a1, CONSOLE(s1)
    li   a1, 'E'
    sw   a1, CONSOLE(s1)
    li   a1, 'M'
    sw   a1, CONSOLE(s1)
    li   a1, 'P'
    sw   a1, CONSOLE(s1)
    li   a1, ' '
    sw   a1, CONSOLE(s1)
    li   a1, 'O'
    sw   a1, CONSOLE(s1)
    li   a1, 'K'
    sw   a1, CONSOLE(s1)
    li   a1, '\n'
    sw   a1, CONSOLE(s1)
    ret
