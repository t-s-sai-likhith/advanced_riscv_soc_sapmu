# =============================================================================
# soc_lib.s  -  small runtime library (.include "soc_lib.s" at the END of a
#               program; it needs soc_defs.inc and a valid stack pointer)
#
#   putc    a0 = character          print one character on the UART
#   putw    a0 = up to 4 chars      used by the  print "text"  pseudo-instruction
#   put_dec a0 = 0..999             print a small unsigned number in decimal
#   put_hex a0 = any                print 8 hex digits (e.g. an address)
#
# Registers used: a0, t0, t1, t3, t4 (callers must not keep values there
# across a print). ra is saved on the stack where needed.
# =============================================================================

# ---- putc: wait while the TX FIFO is full, then write the character ---------
putc:
    li   t0, UART_BASE
putc_wait:
    lw   t3, UART_STATUS(t0)
    andi t3, t3, UART_TX_FULL
    bnez t3, putc_wait
    sw   a0, UART_TX_DATA(t0)
    ret

# ---- putw: print the bytes of a0 (LSB first) until a zero byte --------------
putw:
    addi sp, sp, -4
    sw   ra, 0(sp)
    mv   t1, a0
putw_loop:
    andi a0, t1, 0xFF
    beqz a0, putw_done
    jal  ra, putc
    srli t1, t1, 8
    bnez t1, putw_loop
putw_done:
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret

# ---- put_dec: print a0 (0..999) in decimal, no leading zeros ----------------
put_dec:
    addi sp, sp, -4
    sw   ra, 0(sp)
    mv   t1, a0
    li   t4, 0                          # hundreds
pd_100:
    li   t0, 100
    blt  t1, t0, pd_tens_start
    addi t1, t1, -100
    addi t4, t4, 1
    j    pd_100
pd_tens_start:
    beqz t4, pd_no_hundreds
    addi a0, t4, '0'
    jal  ra, putc
pd_no_hundreds:
    mv   t0, t4                         # remember if hundreds were printed
    li   t4, 0                          # tens
pd_10:
    li   t3, 10
    blt  t1, t3, pd_tens_out
    addi t1, t1, -10
    addi t4, t4, 1
    j    pd_10
pd_tens_out:
    bnez t0, pd_print_tens              # 1x0 must print the 0 in the middle
    beqz t4, pd_ones
pd_print_tens:
    addi a0, t4, '0'
    jal  ra, putc
pd_ones:
    addi a0, t1, '0'
    jal  ra, putc
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret

# ---- put_hex: print a0 as 8 hexadecimal digits -------------------------------
put_hex:
    addi sp, sp, -4
    sw   ra, 0(sp)
    mv   t1, a0
    li   t4, 8                          # 8 digits
ph_loop:
    srli a0, t1, 28                     # top nibble
    slli t1, t1, 4
    li   t0, 10
    blt  a0, t0, ph_digit
    addi a0, a0, 7                      # 'A' - '0' - 10
ph_digit:
    addi a0, a0, '0'
    jal  ra, putc
    addi t4, t4, -1
    bnez t4, ph_loop
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret
