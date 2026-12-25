# =============================================================================
# frame_lib.inc  -  UART + CRC-16 frame helpers (shared by the applications)
#   needs: s0 = DMEM base, s1 = UART base, and DMEM word CRCVAL defined.
#   routines: putc emit emit_word frame_start frame_end frame_dec udiv putw
# =============================================================================

putc:                                    # a0 -> UART (clobbers t0)
    lw   t0, UART_STATUS(s1)
    andi t0, t0, UART_TX_FULL
    bnez t0, putc
    sw   a0, UART_TX_DATA(s1)
    ret

emit:                                    # a0: update CRC, send (clobbers t0,t2)
    lw   t2, CRCVAL(s0)
    crc16 t2, t2, a0
    sw   t2, CRCVAL(s0)
    j    putc

emit_word:                               # a0 = packed chars, low byte first, until 0
    addi sp, sp, -8
    sw   ra, 4(sp)
    sw   s4, 0(sp)
    mv   s4, a0
ew_loop:
    andi a0, s4, 0xFF
    beqz a0, ew_done
    call emit
    srli s4, s4, 8
    bnez s4, ew_loop
ew_done:
    lw   ra, 4(sp)
    lw   s4, 0(sp)
    addi sp, sp, 8
    ret

frame_start:                             # CRC = 0xFFFF, send '$'
    li   t0, 0xFFFF
    sw   t0, CRCVAL(s0)
    li   a0, '$'
    j    putc

frame_end:                               # '*' + 4 hex CRC + '\n'
    addi sp, sp, -8
    sw   ra, 4(sp)
    sw   s4, 0(sp)
    li   a0, '*'
    call putc
    lw   s4, CRCVAL(s0)
    li   t2, 12
fe_hex:
    srl  a0, s4, t2
    andi a0, a0, 0xF
    li   t0, 10
    blt  a0, t0, fe_dig
    addi a0, a0, 7
fe_dig:
    addi a0, a0, '0'
    call putc
    addi t2, t2, -4
    bgez t2, fe_hex
    li   a0, '\n'
    call putc
    lw   ra, 4(sp)
    lw   s4, 0(sp)
    addi sp, sp, 8
    ret

frame_dec:                               # emit signed decimal a0 (CRC)
    addi sp, sp, -12
    sw   ra, 8(sp)
    sw   s4, 4(sp)
    sw   s5, 0(sp)
    bgez a0, fd_abs
    mv   s4, a0
    li   a0, '-'
    call emit
    sub  s4, zero, s4
    j    fd_have
fd_abs:
    mv   s4, a0
fd_have:
    li   s5, 0                           # digit count
fd_push:
    mv   a0, s4
    li   a1, 10
    call udiv                            # a0 = q, a1 = r
    addi a1, a1, '0'
    addi sp, sp, -4
    sw   a1, 0(sp)
    addi s5, s5, 1
    mv   s4, a0
    bnez s4, fd_push
fd_pop:
    lw   a0, 0(sp)
    addi sp, sp, 4
    call emit
    addi s5, s5, -1
    bnez s5, fd_pop
    lw   ra, 8(sp)
    lw   s4, 4(sp)
    lw   s5, 0(sp)
    addi sp, sp, 12
    ret

udiv:
    li   t0, 0
    li   t4, 0
    li   t5, 32
ud_loop:
    slli t4, t4, 1
    srli t6, a0, 31
    or   t4, t4, t6
    slli a0, a0, 1
    slli t0, t0, 1
    bltu t4, a1, ud_skip
    sub  t4, t4, a1
    ori  t0, t0, 1
ud_skip:
    addi t5, t5, -1
    bnez t5, ud_loop
    mv   a0, t0
    mv   a1, t4
    ret

# putw: used by the `print` pseudo-instruction (no CRC). a0 = packed chars.
putw:
    addi sp, sp, -8
    sw   ra, 4(sp)
    sw   s4, 0(sp)
    mv   s4, a0
pw_loop:
    andi a0, s4, 0xFF
    beqz a0, pw_done
    call putc
    srli s4, s4, 8
    bnez s4, pw_loop
pw_done:
    lw   ra, 4(sp)
    lw   s4, 0(sp)
    addi sp, sp, 8
    ret
