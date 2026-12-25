# =============================================================================
# motor_node_sapmu.s  -  PREDICTIVE-MAINTENANCE MOTOR NODE with the SAPMU
#
# Same application as motor_node.s (unchanged telemetry), extended with the
# safety-aware adaptive power / reliability manager:
#   * the health level (N / W / C) is reported as the SAPMU risk (mapctl.RISK)
#   * NORMAL runs the core at clk/2 (DIV_N 1), WARNING / CRITICAL at full rate
#   * the timer takes its period from the SAPMU (ADAPT): NORMAL 9000 clocks,
#     WARNING / CRITICAL 4500 (firmware no longer selects the period)
#   * CRITICAL does not sleep (CRIT_SLEEP = 0): the node busy-waits for the next
#     sample with the core awake
#   * the e-stop pin is a SAPMU safety event (GPIO_SAFE) -> CRITICAL at once;
#     the GPIO ISR opens the relay immediately; acknowledged after $ESTOP
#   * the shadow-stack attack -> SAPMU CRITICAL; acknowledged after $SEC
#   * extra frames: $PMU,<seq>,<mode>,<flags> after every $VIB and
#     $PMS,<transitions>,<kcyc N>,<kcyc W>,<kcyc C> before DONE
#   * the period wait loops until the timer tick (an interrupt from the
#     gateway or the e-stop no longer shortens the sampling period)
#
# Original description:
# motor_node.s  -  PREDICTIVE-MAINTENANCE MOTOR NODE  (Application 1)
#
# An industrial condition-monitoring node on the full secure / low-power /
# fault-tolerant CPU. Every measurement period it:
#   1. reads the temperature and 32 vibration samples from the SPI sensor
#   2. computes RMS (mac + isqrt), peak (max), crest factor (mac + udiv) and
#      the temperature rate of rise  -> all with the custom instructions
#   3. runs a 3-state health machine with hysteresis (NORMAL/WARNING/CRITICAL)
#      and sets impact / temperature-rate alarm flags
#   4. drives the relay + alarm LED on GPIO (relay opens in CRITICAL)
#   5. sends a telemetry frame with a CRC-16 (crc16) to the gateway (UART)
#   6. obeys gateway commands over the UART (set limit, status, diagnostic)
#   7. adapts the sample period to the health state and deep-sleeps between
#      periods (WFI), so power follows the machine's condition
#
# Safety / security
#   * PMP locks the alarm limits (read-only) - a bad "set limit" command traps
#   * an emergency-stop button (GPIO[15], falling edge) instantly wakes the
#     node, opens the relay and sends $ESTOP
#   * the gateway sends a malicious oversized "diagnostic" command that
#     overflows a buffer and overwrites a return address; the hardware shadow
#     stack blocks it, the node reports $SEC and keeps running
#
# Telemetry (CRC-16/MODBUS over the characters between '$' and '*'):
#   $VIB,<seq>,<N|W|C>,<rms>,<peak>,<crest*100>,<temp0.1C>,<rate0.1C>,<flags>*CRC
#   $BOOT,1  $ESTOP,<seq>  $STAT,<lvl>,<secfaults>  $SUM,<periods>,<kcyc_slept>
#   $SEC,<count>  $ACK,W,<val>  $NAK,locked  $DIAG,ok
#
# Runs on soc_top (IMEM_FILE = motor_node.mem).
# =============================================================================

.include "soc_defs.inc"

# ---------------- DMEM layout ----------------
.equ WARN_HI,     0x000                  # alarm limits (locked read-only by PMP)
.equ CRIT_HI,     0x004
.equ WARN_LO,     0x008
.equ ESTOP_FLAG,  0x010
.equ SEC_COUNT,   0x014
.equ RXLEN,       0x018
.equ RXREADY,     0x01C
.equ CRCVAL,      0x020
.equ PREV_TEMP,   0x024
.equ TICK,        0x028                  # set by the timer ISR (SAPMU variant)
.equ RXBUF,       0x040                  # gateway command line

.equ NSAMP,       32
.equ NPERIODS,    16
.equ IMPACT_LIM,  300                    # crest factor * 100
.equ RATE_LIM,    50                     # 5.0 C per period
.equ PER_NORMAL,  9000
.equ PER_WARN,    4500
.equ PER_CRIT,    1500
.equ GPIO_RELAY,  1
.equ GPIO_ALARM,  2
.equ GPIO_ESTOP,  0x8000                 # input pin 15 (active low)

.equ SPI_OFF,     SPI_BASE - UART_BASE
.equ GPIO_OFF,    GPIO_BASE - UART_BASE
.equ TIMER_OFF,   TIMER_BASE - UART_BASE
.equ INTC_OFF,    INTC_BASE - UART_BASE
.equ SPI_IDLE,    (1 << 3) | (1 << 4) | (2 << 8)   # CS manual high, clk div 2
.equ SPI_ACTIVE,  (1 << 3) | (2 << 8)              # CS manual low

# =============================================================================
reset:
    li   sp, STACK_TOP
    la   t0, trap_vector
    csrw mtvec, t0
    li   s0, DMEM_BASE
    li   s1, UART_BASE

    sw   zero, ESTOP_FLAG(s0)
    sw   zero, SEC_COUNT(s0)
    sw   zero, RXREADY(s0)
    sw   zero, RXLEN(s0)

    li   t0, 400
    sw   t0, WARN_HI(s0)
    li   t0, 700
    sw   t0, CRIT_HI(s0)
    li   t0, 350
    sw   t0, WARN_LO(s0)
    li   t0, 650
    sw   t0, PREV_TEMP(s0)

    # PMP entry 0: the 16-byte limit block = read only, locked (NAPOT 16 B)
    li   t0, (DMEM_BASE >> 2) | 0x1
    csrw pmpaddr0, t0
    li   t0, 0x99                         # [0] = L | NAPOT | R
    csrw pmpcfg0, t0

    # security unit on
    li   t0, 0x3
    csrw msecctl, t0

    # peripherals
    li   t1, SPI_BASE
    li   t0, SPI_IDLE
    sw   t0, SPI_CTRL(t1)
    li   t1, GPIO_BASE
    li   t0, (GPIO_RELAY | GPIO_ALARM)
    sw   t0, GPIO_DIR(t1)
    li   t0, GPIO_RELAY
    sw   t0, GPIO_OUT(t1)                 # relay closed: motor running
    li   t0, GPIO_ESTOP
    sw   t0, GPIO_TRIG(t1)                # falling edge
    li   t2, 0xFFFF
    sw   t2, GPIO_IP(t1)                  # drop the power-up edge
    sw   t0, GPIO_IE(t1)
    sw   t0, GPIO_SAFE(t1)                # e-stop = SAPMU safety event

    # SAPMU: NORMAL clk/2, WARNING / CRITICAL full rate, sleep in NORMAL and
    # WARNING only; sampling periods 9000 / 4500 clocks
    li   t0, 0x11                         # DIV_N 1, DIV_W 0, WARN_SLEEP
    csrw mapcfg, t0
    li   t0, PER_NORMAL - 1
    csrw mapnper, t0
    li   t0, PER_WARN - 1
    csrw mapwper, t0
    csrwi mapctl, 1                       # EN, risk 0

    li   t0, UART_EN | UART_RX_IE
    sw   t0, UART_CTRL(s1)
    li   t1, INTC_BASE
    li   t0, (1 << IRQ_UART) | (1 << IRQ_GPIO) | (1 << IRQ_TIMER)
    sw   t0, INTC_IER(t1)
    sw   zero, INTC_TYPE(t1)              # all sources level-type (GPIO does its own
                                         # edge detect and holds IP until W1C)

    csrsi mlpctl, 1                       # WFI sleep on
    li   t0, MIE_MEIE
    csrw mie, t0
    csrsi mstatus, MSTATUS_MIE

    # $BOOT,1
    call frame_start
    li   a0, 'B' | ('O' << 8) | ('O' << 16) | ('T' << 24)
    call emit_word
    li   a0, ',' | ('1' << 8)
    call emit_word
    call frame_end

    li   s2, 0                            # period
    li   s3, 0                            # level 0=N 1=W 2=C
    li   s5, 0                            # warn_cnt
    li   s6, 0                            # crit_cnt
    li   s7, 0                            # good_cnt
    li   s8, 0                            # slept cycles
    li   s9, 0                            # periods slept

period_loop:
    # ---- temperature (SPI cmd 0x30) ----
    li   a0, 0x30
    call spi_read16
    mv   s10, a0

    # ---- 32 vibration samples: sum of squares (mac) + peak (max) ----
    li   t2, 0
    li   a4, 0                            # sum of squares
    li   a5, 0                            # peak
vib_loop:
    li   a0, 0x31
    call spi_read16
    slli a0, a0, 16
    srai a0, a0, 16                       # sign-extend sample
    mac  a4, a0, a0
    srai t3, a0, 31                       # abs
    xor  a1, a0, t3
    sub  a1, a1, t3
    max  a5, a5, a1
    addi t2, t2, 1
    li   t3, NSAMP
    bne  t2, t3, vib_loop

    srli a4, a4, 5
    isqrt a6, a4                          # a6 = RMS

    # crest*100 = peak*100 / RMS
    li   a0, 0
    li   a1, 100
    mac  a0, a5, a1
    mv   a1, a6
    beqz a1, crest_zero
    call udiv
    j    crest_done
crest_zero:
    li   a0, 0
crest_done:
    mv   a7, a0                           # crest*100

    lw   t0, PREV_TEMP(s0)
    sub  a2, s10, t0                      # rate
    sw   s10, PREV_TEMP(s0)

    li   a3, 0                            # flags
    li   t0, IMPACT_LIM
    blt  a7, t0, no_impact
    ori  a3, a3, 1
no_impact:
    li   t0, RATE_LIM
    blt  a2, t0, no_rate
    ori  a3, a3, 2
no_rate:

    # ---- health FSM (hysteresis), counters s5/s6/s7, level s3 ----
    lw   t0, WARN_HI(s0)
    slt  t1, a6, t0
    bnez t1, w_rst
    addi s5, s5, 1
    j    w_dn
w_rst:
    li   s5, 0
w_dn:
    lw   t0, CRIT_HI(s0)
    slt  t1, a6, t0
    bnez t1, c_rst
    addi s6, s6, 1
    j    c_dn
c_rst:
    li   s6, 0
c_dn:
    lw   t0, WARN_LO(s0)
    slt  t1, a6, t0
    beqz t1, g_rst
    addi s7, s7, 1
    j    g_dn
g_rst:
    li   s7, 0
g_dn:
    bnez s3, chk_crit
    li   t0, 3
    blt  s5, t0, fsm_done
    li   s3, 1
    j    fsm_done
chk_crit:
    li   t0, 2
    beq  s3, t0, chk_rec
    li   t0, 3
    blt  s6, t0, chk_rec
    li   s3, 2
    j    fsm_done
chk_rec:
    li   t0, 3
    blt  s7, t0, fsm_done
    addi s3, s3, -1
    li   s7, 0
fsm_done:

    # ---- GPIO: relay + alarm LED ----
    li   t6, GPIO_OFF + GPIO_OUT
    add  t6, t6, s1
    li   t0, GPIO_RELAY                   # default: relay closed, LED off
    bnez s3, g_alarm
    beqz a3, g_write
g_alarm:
    ori  t0, t0, GPIO_ALARM              # LED on
    li   t1, 2
    bne  s3, t1, g_write
    li   t0, GPIO_ALARM                  # CRITICAL: relay open, LED on
g_write:
    sw   t0, 0(t6)

    # ---- SAPMU: report the health level as the application risk ----
    slli t0, s3, 2
    ori  t0, t0, 1                        # EN | RISK = level
    csrw mapctl, t0

    call send_vib
    call send_pmu
    call poll_gateway

    lw   t0, ESTOP_FLAG(s0)
    beqz t0, sleep_to_next
    call handle_estop

sleep_to_next:
    sw   zero, TICK(s0)
    li   t3, TIMER_OFF
    add  t3, t3, s1
    li   t0, TIMER_EN | TIMER_IE | TIMER_ADAPT    # period from the SAPMU mode
    sw   t0, TIMER_CTRL(t3)
    csrr t4, mlpsleep
wait_tick:
    wfi                                   # CRITICAL: no sleep, returns at once
    lw   t0, ESTOP_FLAG(s0)
    beqz t0, wt_no_estop
    call handle_estop                     # e-stop while waiting: handle now
wt_no_estop:
    lw   t0, TICK(s0)
    beqz t0, wait_tick
    csrr t5, mlpsleep
    sub  t4, t5, t4
    add  s8, s8, t4
    addi s9, s9, 1

    addi s2, s2, 1
    li   t0, NPERIODS
    blt  s2, t0, period_loop

    call send_summary
    call send_pms
    print "DONE\n"
    csrci mstatus, MSTATUS_MIE
halt:
    j    halt

handle_estop:
    addi sp, sp, -4
    sw   ra, 0(sp)
    sw   zero, ESTOP_FLAG(s0)
    li   t6, GPIO_OFF + GPIO_OUT
    add  t6, t6, s1
    sw   zero, 0(t6)                      # relay OPEN (already opened by the ISR)
    call send_estop
    csrwi mapack, 8                       # e-stop handled (GPIO IP cleared by the ISR)
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret

# $PMU,<seq>,<mode>,<flags>   (SAPMU mode and sticky flags at this point)
send_pmu:
    addi sp, sp, -8
    sw   ra, 4(sp)
    sw   s4, 0(sp)
    csrr s4, mapstat
    call frame_start
    li   a0, 'P' | ('M' << 8) | ('U' << 16) | (',' << 24)
    call emit_word
    mv   a0, s2
    call frame_dec
    li   a0, ','
    call emit
    andi a0, s4, 3
    call frame_dec
    li   a0, ','
    call emit
    srli a0, s4, 8
    andi a0, a0, 0xF
    call frame_dec
    call frame_end
    lw   ra, 4(sp)
    lw   s4, 0(sp)
    addi sp, sp, 8
    ret

# $PMS,<transitions>,<kcycles NORMAL>,<kcycles WARNING>,<kcycles CRITICAL>
send_pms:
    addi sp, sp, -4
    sw   ra, 0(sp)
    call frame_start
    li   a0, 'P' | ('M' << 8) | ('S' << 16) | (',' << 24)
    call emit_word
    csrr a0, maptrans
    call frame_dec
    li   a0, ','
    call emit
    csrr a0, mapcycn
    srli a0, a0, 10
    call frame_dec
    li   a0, ','
    call emit
    csrr a0, mapcycw
    srli a0, a0, 10
    call frame_dec
    li   a0, ','
    call emit
    csrr a0, mapcycc
    srli a0, a0, 10
    call frame_dec
    call frame_end
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret

# =============================================================================
# SPI: command a0 -> 16-bit response (3-byte frame, manual CS). clobbers t0..t2,a0,a1
# =============================================================================
spi_read16:
    addi sp, sp, -8
    sw   ra, 4(sp)
    sw   s4, 0(sp)
    li   t0, SPI_OFF
    add  t0, t0, s1
    li   t1, SPI_ACTIVE
    sw   t1, SPI_CTRL(t0)
    call spi_byte
    li   a0, 0
    call spi_byte
    slli s4, a0, 8
    li   a0, 0
    call spi_byte
    or   s4, s4, a0
    li   t0, SPI_OFF
    add  t0, t0, s1
    li   t1, SPI_IDLE
    sw   t1, SPI_CTRL(t0)
    mv   a0, s4
    lw   ra, 4(sp)
    lw   s4, 0(sp)
    addi sp, sp, 8
    ret

spi_byte:                                # a0 byte out -> a0 byte in
    li   t0, SPI_OFF
    add  t0, t0, s1
    sw   a0, SPI_TX_DATA(t0)
sb_wait:
    lw   t1, SPI_STATUS(t0)
    andi t1, t1, SPI_BUSY
    bnez t1, sb_wait
    lw   a0, SPI_RX_DATA(t0)
    andi a0, a0, 0xFF
    ret

# =============================================================================
# UART + CRC frame helpers.  CRC in DMEM CRCVAL.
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

# =============================================================================
# telemetry frames
# =============================================================================
send_vib:                                # a2 rate a3 flags a5 peak a6 rms a7 crest
    addi sp, sp, -24
    sw   ra, 20(sp)
    sw   a2, 16(sp)
    sw   a3, 12(sp)
    sw   a5, 8(sp)
    sw   a6, 4(sp)
    sw   a7, 0(sp)
    call frame_start
    li   a0, 'V' | ('I' << 8) | ('B' << 16) | (',' << 24)
    call emit_word
    mv   a0, s2
    call frame_dec
    li   a0, ','
    call emit
    li   a0, 'N'                         # state letter
    beqz s3, sv_state
    li   a0, 'W'
    li   t0, 1
    beq  s3, t0, sv_state
    li   a0, 'C'
sv_state:
    call emit
    li   a0, ','
    call emit
    lw   a0, 4(sp)                       # rms
    call frame_dec
    li   a0, ','
    call emit
    lw   a0, 8(sp)                       # peak
    call frame_dec
    li   a0, ','
    call emit
    lw   a0, 0(sp)                       # crest
    call frame_dec
    li   a0, ','
    call emit
    mv   a0, s10                         # temp
    call frame_dec
    li   a0, ','
    call emit
    lw   a0, 16(sp)                      # rate
    call frame_dec
    li   a0, ','
    call emit
    lw   a0, 12(sp)                      # flags
    call frame_dec
    call frame_end
    lw   ra, 20(sp)
    addi sp, sp, 24
    ret

send_estop:
    addi sp, sp, -4
    sw   ra, 0(sp)
    call frame_start
    li   a0, 'E' | ('S' << 8) | ('T' << 16) | ('O' << 24)
    call emit_word
    li   a0, 'P' | (',' << 8)
    call emit_word
    mv   a0, s2
    call frame_dec
    call frame_end
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret

send_summary:
    addi sp, sp, -4
    sw   ra, 0(sp)
    call frame_start
    li   a0, 'S' | ('U' << 8) | ('M' << 16) | (',' << 24)
    call emit_word
    mv   a0, s9
    call frame_dec
    li   a0, ','
    call emit
    srli a0, s8, 10                      # slept kilocycles
    call frame_dec
    call frame_end
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret

send_sec:
    addi sp, sp, -4
    sw   ra, 0(sp)
    call frame_start
    li   a0, 'S' | ('E' << 8) | ('C' << 16) | (',' << 24)
    call emit_word
    lw   a0, SEC_COUNT(s0)
    call frame_dec
    call frame_end
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret

send_nak:
    addi sp, sp, -4
    sw   ra, 0(sp)
    call frame_start
    li   a0, 'N' | ('A' << 8) | ('K' << 16) | (',' << 24)
    call emit_word
    li   a0, 'l' | ('o' << 8) | ('c' << 16) | ('k' << 24)
    call emit_word
    li   a0, 'e' | ('d' << 8)
    call emit_word
    call frame_end
    lw   ra, 0(sp)
    addi sp, sp, 4
    ret

# =============================================================================
# gateway commands
# =============================================================================
poll_gateway:
    lw   t0, RXREADY(s0)
    beqz t0, pg_none
    addi sp, sp, -4
    sw   ra, 0(sp)
    sw   zero, RXREADY(s0)
    lbu  t0, RXBUF(s0)
    li   t1, 'W'
    beq  t0, t1, cmd_setwarn
    li   t1, 'S'
    beq  t0, t1, cmd_status
    li   t1, 'D'
    beq  t0, t1, cmd_diag
pg_ret:
    lw   ra, 0(sp)
    addi sp, sp, 4
pg_none:
    ret

cmd_setwarn:
    li   t2, 0                           # parse number after 'W'
    li   t3, 1
sw_parse:
    add  t4, s0, t3
    lbu  t4, RXBUF(t4)
    li   t0, '0'
    blt  t4, t0, sw_apply
    li   t0, '9'
    bgt  t4, t0, sw_apply
    slli t0, t2, 3
    slli t1, t2, 1
    add  t2, t0, t1                      # t2 *= 10
    addi t4, t4, -'0'
    add  t2, t2, t4
    addi t3, t3, 1
    j    sw_parse
sw_apply:
    sw   t2, WARN_HI(s0)                 # PMP-locked -> store fault -> handler sends $NAK
    call frame_start                     # (only reached if PMP is off)
    li   a0, 'A' | ('C' << 8) | ('K' << 16) | (',' << 24)
    call emit_word
    li   a0, 'W' | (',' << 8)
    call emit_word
    mv   a0, t2
    call frame_dec
    call frame_end
    j    pg_ret

cmd_status:
    call frame_start
    li   a0, 'S' | ('T' << 8) | ('A' << 16) | ('T' << 24)
    call emit_word
    li   a0, ','
    call emit
    mv   a0, s3
    call frame_dec
    li   a0, ','
    call emit
    lw   a0, SEC_COUNT(s0)
    call frame_dec
    call frame_end
    j    pg_ret

cmd_diag:
    call diag_copy                       # the overflow happens inside
    call frame_start                     # (reached after the node recovers)
    li   a0, 'D' | ('I' << 8) | ('A' << 16) | ('G' << 24)
    call emit_word
    li   a0, ',' | ('o' << 8) | ('k' << 16)
    call emit_word
    call frame_end
    j    pg_ret

# vulnerable handler: copies the payload into an 8-byte buffer with no bound
# check. A long payload overwrites the saved ra -> shadow stack catches the ret.
diag_copy:
    addi sp, sp, -16
    sw   ra, 12(sp)
    li   t0, 1
    li   t1, 0
dc_loop:
    add  t2, s0, t0
    lbu  t2, RXBUF(t2)
    beqz t2, dc_done
    add  t4, sp, t1
    sb   t2, 0(t4)
    addi t0, t0, 1
    addi t1, t1, 1
    j    dc_loop
dc_done:
    lw   ra, 12(sp)
    addi sp, sp, 16
    ret

# udiv: a0 / a1 -> a0 = quotient, a1 = remainder (clobbers t0,t4,t5,t6)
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

# =============================================================================
# trap vector
# =============================================================================
trap_vector:
    addi sp, sp, -20
    sw   ra, 0(sp)
    sw   t0, 4(sp)
    sw   t1, 8(sp)
    sw   a0, 12(sp)
    sw   t2, 16(sp)
    csrr t0, mcause
    bgez t0, tv_exception

    li   t1, INTC_OFF + INTC_IVR
    add  t1, t1, s1
    lw   t0, 0(t1)
    andi t0, t0, 31
    li   t1, IRQ_UART
    beq  t0, t1, isr_uart
    li   t1, IRQ_GPIO
    beq  t0, t1, isr_gpio
    li   t1, IRQ_TIMER
    beq  t0, t1, isr_timer
    j    tv_exit

isr_timer:
    li   t1, TIMER_OFF
    add  t1, t1, s1
    sw   zero, TIMER_CTRL(t1)             # one-shot: stop
    li   t0, 1
    sw   t0, TIMER_STATUS(t1)             # W1C expired
    sw   t0, TICK(s0)                     # next sample due
    j    tv_exit

isr_uart:
    lw   a0, UART_RX_DATA(s1)
    andi a0, a0, 0xFF
    lw   t0, RXLEN(s0)
    li   t1, '\n'
    beq  a0, t1, iu_eol
    li   t1, 60                          # cap the OUR buffer (the attack overflows
    bge  t0, t1, tv_exit                 # the HANDLER's stack buffer, not this one)
    add  t1, s0, t0
    sb   a0, RXBUF(t1)
    addi t0, t0, 1
    sw   t0, RXLEN(s0)
    j    tv_exit
iu_eol:
    add  t1, s0, t0
    sb   zero, RXBUF(t1)
    sw   zero, RXLEN(s0)
    li   t1, 1
    sw   t1, RXREADY(s0)
    j    tv_exit

isr_gpio:
    li   t0, GPIO_OFF + GPIO_OUT
    add  t0, t0, s1
    sw   zero, 0(t0)                      # relay OPEN at once (safety first)
    li   t0, GPIO_OFF + GPIO_IP
    add  t0, t0, s1
    li   t1, GPIO_ESTOP
    sw   t1, 0(t0)                        # W1C the edge
    li   t1, 1
    sw   t1, ESTOP_FLAG(s0)
    j    tv_exit

tv_exception:
    li   t1, 24
    beq  t0, t1, tv_security
    li   t1, 7
    beq  t0, t1, tv_access
    li   t1, 5
    beq  t0, t1, tv_access
    print "UNEXPECTED-TRAP\n"
    j    halt

tv_security:
    lw   t1, SEC_COUNT(s0)
    addi t1, t1, 1
    sw   t1, SEC_COUNT(s0)
    csrr t1, msecexp                     # resume at the real return address
    csrw mepc, t1
    lw   ra, 0(sp)
    lw   t0, 4(sp)
    lw   t1, 8(sp)
    lw   a0, 12(sp)
    lw   t2, 16(sp)
    addi sp, sp, 20
    addi sp, sp, -4
    sw   ra, 0(sp)
    call send_sec
    print "SECURITY: attack blocked, running\n"
    csrwi mapack, 4                       # SAPMU: security event handled
    lw   ra, 0(sp)
    addi sp, sp, 4
    mret

tv_access:
    csrr t1, mepc                        # skip the faulting store
    addi t1, t1, 4
    csrw mepc, t1
    lw   ra, 0(sp)
    lw   t0, 4(sp)
    lw   t1, 8(sp)
    lw   a0, 12(sp)
    lw   t2, 16(sp)
    addi sp, sp, 20
    addi sp, sp, -4
    sw   ra, 0(sp)
    call send_nak
    lw   ra, 0(sp)
    addi sp, sp, 4
    mret

tv_exit:
    lw   ra, 0(sp)
    lw   t0, 4(sp)
    lw   t1, 8(sp)
    lw   a0, 12(sp)
    lw   t2, 16(sp)
    addi sp, sp, 20
    mret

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
code_end:
