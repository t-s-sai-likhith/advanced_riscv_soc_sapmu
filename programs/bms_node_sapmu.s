# =============================================================================
# bms_node_sapmu.s  -  EV BATTERY MANAGEMENT SYSTEM with the SAPMU
#
# Same application as bms_node.s (unchanged telemetry), extended with:
#   * SAPMU risk = 2 when the contactor is open (confirmed fault), 1 after a
#     single over-voltage reading, else 0 - written AFTER the contactor output
#     (the safety action is never delayed by the power policy)
#   * NORMAL at clk/2, WARNING / CRITICAL at full rate; sampling period from
#     the SAPMU (ADAPT): NORMAL 4000 clocks, WARNING / CRITICAL 1000 clocks;
#     no sleep in CRITICAL
#   * ECC warning policy threshold 1: the ECC self-test ($ECC) shows the
#     correctable-error escalation; acknowledged after the frame
#   * new command 'U': uncorrectable ECC error in a scratch word -> exception
#     26 (handled by the trap handler as before) + SAPMU CRITICAL ->
#     $UNC,<mcause>,<mode>; acknowledged after the frame
#   * shadow stack in STRICT overflow mode; new command 'R': recursion 20 deep
#     -> precise strict-overflow trap, the handler continues in compatible
#     mode -> $OVF,<overflow traps>; strict mode re-armed afterwards
#   * $PMU,<step>,<mode>,<flags> after every $BMS, $PMS summary before DONE
#
# Original description:
# bms_node.s  -  EV BATTERY MANAGEMENT SYSTEM  (Application 2)
#
# An 8-cell EV battery management system on the full secure / low-power /
# fault-tolerant CPU. Every measurement round it:
#   1. reads 8 cell voltages, the pack current and the temperature over SPI
#      (minimum / maximum cell found with the custom min / max instructions)
#   2. estimates State of Charge by coulomb counting (current integrated)
#   3. finds the cell imbalance and builds the cell-balancing mask
#   4. runs protection: over / under-voltage, over-current, over-temperature,
#      each with a fault counter; a confirmed fault OPENS THE CONTACTOR
#   5. sends a CRC-16 telemetry frame to the vehicle controller (UART)
#   6. obeys controller commands; deep-sleeps (WFI) between rounds
#
# Safety / security
#   * PMP locks the protection limits (read-only): a "set limit" command that
#     would disable over-voltage protection is rejected ($NAK) - this is the
#     attack that could otherwise start a battery fire
#   * the controller sends a malicious oversized command; the hardware shadow
#     stack blocks the buffer-overflow hijack ($SEC)
#   * an ECC self-test ($ECC) injects a bit error into a stored cell reading
#     and confirms it is corrected - a silent wrong cell reading is dangerous
#
# Telemetry (CRC-16/MODBUS between '$' and '*'):
#   $BMS,<step>,<S|A|F>,<soc0.01%>,<vmin>,<vmax>,<imbalance>,<curr>,<temp>,<balmask>,<flags>*CRC
#   $BOOT,bms  $STAT,<state>,<soc>,<secfaults>  $SEC,<n>  $NAK,locked
#   $ECC,<corrected>  $SUM,<rounds>,<kcyc_slept>
#
# Runs on soc_top (IMEM_FILE = bms_node.mem).
# =============================================================================

.include "soc_defs.inc"

# ---------------- DMEM layout ----------------
.equ OV_LIMIT,    0x000                   # protection limits (locked read-only)
.equ UV_LIMIT,    0x004
.equ OT_LIMIT,    0x008
.equ OC_LIMIT,    0x00C
.equ SEC_COUNT,   0x010
.equ RXLEN,       0x014
.equ RXREADY,     0x018
.equ CRCVAL,      0x01C
.equ CELLS,       0x020                   # 8 cell voltages
.equ TICK,        0x040                   # SAPMU variant: timer tick flag
.equ UNC_CAUSE,   0x044                   # mcause recorded for an ECC exception
.equ OVF_COUNT,   0x048                   # strict-overflow traps
.equ SCRATCH_W,   0x04C                   # word used for the uncorrectable test
.equ RXBUF,       0x050

.equ NCELL,       8
.equ NSTEPS,      14
.equ BAL_LIM,     20                      # mV above vmin -> balance this cell
.equ PERIOD,      4000
.equ WPERIOD,     1000                    # SAPMU warning / critical period
.equ GPIO_CONTACT, 1                      # output bit 0: contactor (1 = closed)
.equ GPIO_FAULT,   2                      # output bit 1: fault LED

.equ SPI_OFF,     SPI_BASE - UART_BASE
.equ GPIO_OFF,    GPIO_BASE - UART_BASE
.equ TIMER_OFF,   TIMER_BASE - UART_BASE
.equ INTC_OFF,    INTC_BASE - UART_BASE
.equ SPI_IDLE,    (1 << 3) | (1 << 4) | (2 << 8)
.equ SPI_ACTIVE,  (1 << 3) | (2 << 8)

# =============================================================================
reset:
    li   sp, STACK_TOP
    la   t0, trap_vector
    csrw mtvec, t0
    li   s0, DMEM_BASE
    li   s1, UART_BASE

    sw   zero, SEC_COUNT(s0)
    sw   zero, RXREADY(s0)
    sw   zero, RXLEN(s0)

    li   t0, 4200                         # OV limit (mV)
    sw   t0, OV_LIMIT(s0)
    li   t0, 2800                         # UV
    sw   t0, UV_LIMIT(s0)
    li   t0, 600                          # OT (0.1 C)
    sw   t0, OT_LIMIT(s0)
    li   t0, 8000                         # OC (mA)
    sw   t0, OC_LIMIT(s0)

    # PMP entry 0: 16-byte limit block = read only, locked
    li   t0, (DMEM_BASE >> 2) | 0x1
    csrw pmpaddr0, t0
    li   t0, 0x99
    csrw pmpcfg0, t0

    li   t0, 0xB                          # shadow stack: enable | trap | STRICT
    csrw msecctl, t0
    sw   zero, OVF_COUNT(s0)
    sw   zero, UNC_CAUSE(s0)

    # SAPMU: NORMAL clk/2, WARNING / CRITICAL full rate, WARN_SLEEP,
    # ECC warning after 1 correction; periods 4000 / 1000 clocks
    li   t0, 0x111
    csrw mapcfg, t0
    li   t0, PERIOD - 1
    csrw mapnper, t0
    li   t0, WPERIOD - 1
    csrw mapwper, t0
    csrwi mapctl, 1

    li   t1, SPI_BASE
    li   t0, SPI_IDLE
    sw   t0, SPI_CTRL(t1)
    li   t1, GPIO_BASE
    li   t0, (GPIO_CONTACT | GPIO_FAULT)
    sw   t0, GPIO_DIR(t1)
    li   t0, GPIO_CONTACT                 # contactor closed at start
    sw   t0, GPIO_OUT(t1)
    li   t0, UART_EN | UART_RX_IE
    sw   t0, UART_CTRL(s1)
    li   t1, INTC_BASE
    li   t0, (1 << IRQ_UART) | (1 << IRQ_TIMER)
    sw   t0, INTC_IER(t1)
    sw   zero, INTC_TYPE(t1)

    csrsi mlpctl, 1
    li   t0, MIE_MEIE
    csrw mie, t0
    csrsi mstatus, MSTATUS_MIE

    call frame_start                      # $BOOT,bms
    li   a0, 'B' | ('O' << 8) | ('O' << 16) | ('T' << 24)
    call emit_word
    li   a0, ',' | ('b' << 8) | ('m' << 16) | ('s' << 24)
    call emit_word
    call frame_end

    li   s2, 0                            # step
    li   s3, 5000                         # SoC = 50.00 %
    li   s6, 0                            # fault latch
    li   s7, 0                            # ov_count
    li   s8, 0                            # slept cycles
    li   s9, 0                            # rounds slept

step_loop:
    # ---- read 8 cells, find vmin / vmax ----
    li   t2, 0                            # i
    li   s10, 0x7FFFFFFF                  # vmin
    li   s11, 0                           # vmax
cell_loop:
    mv   a0, t2
    call spi_read16
    slli t3, t2, 2
    add  t3, t3, s0
    sw   a0, CELLS(t3)                    # store (for balancing + ECC demo)
    min  s10, s10, a0
    max  s11, s11, a0
    addi t2, t2, 1
    li   t3, NCELL
    bne  t2, t3, cell_loop

    # ---- current (cmd 0x10), sign-extend ----
    li   a0, 0x10
    call spi_read16
    slli a0, a0, 16
    srai a0, a0, 16
    mv   s4, a0                           # current (saved across calls below)

    # ---- temperature (cmd 0x11) ----
    li   a0, 0x11
    call spi_read16
    mv   s5, a0                           # temp

    # ---- SoC coulomb counting: soc += current >>> 7 ----
    srai t0, s4, 7
    add  s3, s3, t0
    bgez s3, soc_hi
    li   s3, 0
soc_hi:
    li   t0, 10000
    blt  s3, t0, soc_ok
    mv   s3, t0
soc_ok:

    # ---- imbalance + balancing mask ----
    sub  a6, s11, s10                     # imbalance
    li   t2, 0
    li   a7, 0                            # balance mask
    addi t4, s10, BAL_LIM                 # vmin + BAL_LIM
bal_loop:
    slli t3, t2, 2
    add  t3, t3, s0
    lw   t5, CELLS(t3)
    ble  t5, t4, bal_next
    li   t6, 1
    sll  t6, t6, t2
    or   a7, a7, t6
bal_next:
    addi t2, t2, 1
    li   t3, NCELL
    bne  t2, t3, bal_loop

    # ---- protection flags ----
    li   t4, 0                            # flags
    lw   t0, OV_LIMIT(s0)
    ble  s11, t0, no_ov
    ori  t4, t4, 1                        # OV
    addi s7, s7, 1
    li   t0, 2
    blt  s7, t0, no_ov
    li   s6, 1                            # 2 consecutive -> FAULT
no_ov:
    lw   t0, OV_LIMIT(s0)
    ble  s11, t0, keep_ovc
    j    ovc_done
keep_ovc:
    li   s7, 0                            # reset OV counter when not over-voltage
ovc_done:
    lw   t0, UV_LIMIT(s0)
    blt  s10, t0, uv_set
    j    uv_done
uv_set:
    ori  t4, t4, 2
uv_done:
    lw   t0, OT_LIMIT(s0)
    blt  t0, s5, ot_set
    j    ot_done
ot_set:
    ori  t4, t4, 4
ot_done:
    srai t0, s4, 31                       # abs(current)
    xor  t1, s4, t0
    sub  t1, t1, t0
    lw   t0, OC_LIMIT(s0)
    blt  t0, t1, oc_set
    j    oc_done
oc_set:
    ori  t4, t4, 8
oc_done:
    beqz s6, fault_done
    ori  t4, t4, 16
fault_done:
    mv   a2, s4                           # current
    mv   a3, t4                           # flags

    # ---- contactor + fault LED ----
    li   t6, GPIO_OFF + GPIO_OUT
    add  t6, t6, s1
    bnez s6, open_contactor
    li   t0, GPIO_CONTACT                 # healthy: contactor closed
    sw   t0, 0(t6)
    j    gpio_done
open_contactor:
    li   t0, GPIO_FAULT                   # FAULT: contactor open, LED on
    sw   t0, 0(t6)
gpio_done:

    # ---- SAPMU risk (after the contactor output) ----
    li   t0, 0x9                          # fault latched: RISK 2
    bnez s6, risk_put
    li   t0, 0x5                          # over-voltage seen once: RISK 1
    bnez s7, risk_put
    li   t0, 0x1                          # RISK 0
risk_put:
    csrw mapctl, t0

    call send_bms
    call send_pmu
    call poll_gateway
    csrsi msecctl, 8                      # (re-)arm strict mode: the shadow stack is
                                          # consistent here (no call open, nothing lost)

    # ---- wait for the next round (period chosen by the SAPMU) ----
sleep_next:
    sw   zero, TICK(s0)
    li   t3, TIMER_OFF
    add  t3, t3, s1
    li   t0, TIMER_EN | TIMER_IE | TIMER_ADAPT
    sw   t0, TIMER_CTRL(t3)
    csrr t4, mlpsleep
wait_tick:
    wfi                                   # CRITICAL: no sleep
    call poll_gateway                     # commands are handled as they arrive
    csrsi msecctl, 8                      # (strict mode re-armed, see above)
    lw   t0, TICK(s0)
    beqz t0, wait_tick
    csrr t5, mlpsleep
    sub  t4, t5, t4
    add  s8, s8, t4
    addi s9, s9, 1

    addi s2, s2, 1
    li   t0, NSTEPS
    blt  s2, t0, step_loop

    call send_summary
    call send_pms
    print "DONE\n"
    csrci mstatus, MSTATUS_MIE
halt:
    j    halt

# =============================================================================
# SPI: command a0 -> 16-bit response (manual CS). clobbers t0..t2,a0,a1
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

spi_byte:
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
# telemetry frames
# =============================================================================
send_bms:                                 # a2 curr a3 flags a6 imbal a7 balmask
    addi sp, sp, -20
    sw   ra, 16(sp)
    sw   a2, 12(sp)
    sw   a3, 8(sp)
    sw   a6, 4(sp)
    sw   a7, 0(sp)
    call frame_start
    li   a0, 'B' | ('M' << 8) | ('S' << 16) | (',' << 24)
    call emit_word
    mv   a0, s2
    call frame_dec                        # step
    li   a0, ','
    call emit
    li   a0, 'S'                          # state letter
    bnez s6, bms_st
    beqz s4, bms_st_put
    li   a0, 'A'
    j    bms_st_put
bms_st:
    li   a0, 'F'
bms_st_put:
    call emit
    li   a0, ','
    call emit
    mv   a0, s3
    call frame_dec                        # soc
    li   a0, ','
    call emit
    mv   a0, s10
    call frame_dec                        # vmin
    li   a0, ','
    call emit
    mv   a0, s11
    call frame_dec                        # vmax
    li   a0, ','
    call emit
    lw   a0, 4(sp)
    call frame_dec                        # imbalance
    li   a0, ','
    call emit
    lw   a0, 12(sp)
    call frame_dec                        # current
    li   a0, ','
    call emit
    mv   a0, s5
    call frame_dec                        # temp
    li   a0, ','
    call emit
    lw   a0, 0(sp)
    call frame_dec                        # balmask
    li   a0, ','
    call emit
    lw   a0, 8(sp)
    call frame_dec                        # flags
    call frame_end
    lw   ra, 16(sp)
    addi sp, sp, 20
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
    srli a0, s8, 10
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
    beq  t0, t1, cmd_setov
    li   t1, 'S'
    beq  t0, t1, cmd_status
    li   t1, 'D'
    beq  t0, t1, cmd_diag
    li   t1, 'E'
    beq  t0, t1, cmd_ecc
    li   t1, 'U'
    beq  t0, t1, cmd_unc
    li   t1, 'R'
    beq  t0, t1, cmd_rec
pg_ret:
    lw   ra, 0(sp)
    addi sp, sp, 4
pg_none:
    ret

cmd_setov:
    li   t2, 0                            # parse the new limit
    li   t3, 1
so_parse:
    add  t4, s0, t3
    lbu  t4, RXBUF(t4)
    li   t0, '0'
    blt  t4, t0, so_apply
    li   t0, '9'
    bgt  t4, t0, so_apply
    slli t0, t2, 3
    slli t1, t2, 1
    add  t2, t0, t1
    addi t4, t4, -'0'
    add  t2, t2, t4
    addi t3, t3, 1
    j    so_parse
so_apply:
    sw   t2, OV_LIMIT(s0)                 # PMP-locked -> store fault -> $NAK
    j    pg_ret                           # (never reached if locked)

cmd_status:
    call frame_start
    li   a0, 'S' | ('T' << 8) | ('A' << 16) | ('T' << 24)
    call emit_word
    li   a0, ','
    call emit
    li   a0, 'S'
    bnez s6, cs_f
    beqz s4, cs_put
    li   a0, 'A'
    j    cs_put
cs_f:
    li   a0, 'F'
cs_put:
    call emit
    li   a0, ','
    call emit
    mv   a0, s3
    call frame_dec                        # soc
    li   a0, ','
    call emit
    lw   a0, SEC_COUNT(s0)
    call frame_dec
    call frame_end
    j    pg_ret

cmd_diag:
    call diag_copy
    j    pg_ret

cmd_ecc:
    # inject a 1-bit error into the next store, write a cell slot, read it back.
    # compute the result BEFORE emitting (emit clobbers t0/t2); keep it in a3,
    # which the frame routines preserve.
    csrr t2, mecccorr                     # corrections before
    csrwi meccinj, 1
    li   t0, 0x0ACE
    sw   t0, CELLS(s0)                     # stored with one data bit flipped
    lw   t1, CELLS(s0)                     # corrected on read + scrubbed
    csrr t0, mecccorr                     # corrections after
    sub  a3, t0, t2                       # delta (should be 1)
    li   t0, 0x0ACE
    beq  t1, t0, ecc_ok
    li   a3, -1                            # value came back wrong
ecc_ok:
    call frame_start
    li   a0, 'E' | ('C' << 8) | ('C' << 16) | (',' << 24)
    call emit_word
    mv   a0, a3
    call frame_dec
    call frame_end
    csrwi mapack, 1                       # SAPMU: ECC warning handled
    j    pg_ret

# 'U': uncorrectable (2-bit) error in a scratch word -> exception 26
cmd_unc:
    sw   zero, UNC_CAUSE(s0)
    csrwi meccinj, 2
    sw   zero, SCRATCH_W(s0)              # stored with a 2-bit error
    lw   t1, SCRATCH_W(s0)                # exception 26, skipped by the handler
    sw   zero, SCRATCH_W(s0)              # full-word store repairs the word
    csrr a3, mapstat                      # SAPMU mode after the event
    andi a3, a3, 3
    call frame_start
    li   a0, 'U' | ('N' << 8) | ('C' << 16) | (',' << 24)
    call emit_word
    lw   a0, UNC_CAUSE(s0)
    call frame_dec
    li   a0, ','
    call emit
    mv   a0, a3
    call frame_dec
    call frame_end
    csrwi mapack, 2                       # SAPMU: uncorrectable error handled
    j    pg_ret

# 'R': recursion beyond the shadow-stack capacity (strict overflow mode)
cmd_rec:
    li   a0, 20
    call rec                              # (strict mode is re-armed in the main
    call frame_start                      #  loop, once poll_gateway has returned)
    li   a0, 'O' | ('V' << 8) | ('F' << 16) | (',' << 24)
    call emit_word
    lw   a0, OVF_COUNT(s0)
    call frame_dec
    call frame_end
    csrwi mapack, 4                       # SAPMU: security event handled
    j    pg_ret

rec:
    addi sp, sp, -8
    sw   ra, 4(sp)
    sw   a0, 0(sp)
    addi a0, a0, -1
    beqz a0, rec_out
    call rec
rec_out:
    lw   a0, 0(sp)
    lw   ra, 4(sp)
    addi sp, sp, 8
    ret

# $PMU,<step>,<mode>,<flags>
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
    li   t1, IRQ_TIMER
    beq  t0, t1, isr_timer
    j    tv_exit

isr_uart:
    lw   a0, UART_RX_DATA(s1)
    andi a0, a0, 0xFF
    lw   t0, RXLEN(s0)
    li   t1, '\n'
    beq  a0, t1, iu_eol
    li   t1, 60
    bge  t0, t1, tv_exit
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

isr_timer:
    li   t1, TIMER_OFF
    add  t1, t1, s1
    sw   zero, TIMER_CTRL(t1)
    li   t0, 1
    sw   t0, TIMER_STATUS(t1)
    sw   t0, TICK(s0)
    j    tv_exit

tv_exception:
    li   t1, 24
    beq  t0, t1, tv_security
    li   t1, 7
    beq  t0, t1, tv_access
    li   t1, 5
    beq  t0, t1, tv_access
    li   t1, 26
    beq  t0, t1, tv_ecc
    print "UNEXPECTED-TRAP\n"
    j    halt

tv_ecc:                                   # uncorrectable DMEM error: record, skip
    sw   t0, UNC_CAUSE(s0)
    csrr t1, mepc
    addi t1, t1, 4
    csrw mepc, t1
    j    tv_exit

tv_security:
    csrr t1, msecstat                     # strict overflow (msecstat[10])?
    srli t1, t1, 10
    andi t1, t1, 1
    beqz t1, tv_badret
    lw   t1, OVF_COUNT(s0)                # yes: count, compatible mode, retry the call
    addi t1, t1, 1
    sw   t1, OVF_COUNT(s0)
    csrci msecctl, 8
    j    tv_exit
tv_badret:
    lw   t1, SEC_COUNT(s0)
    addi t1, t1, 1
    sw   t1, SEC_COUNT(s0)
    csrr t1, msecexp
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
    csrr t1, mepc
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

.include "frame_lib.inc"
