# =============================================================================
# sapmu_soc.s  -  SAPMU integration test on the full SoC (sapmu_soc_tb)
#
#  A  NORMAL   : core at clk/4 (DIV_N 2), WFI sleep between timer ticks, the
#                timer takes its period from the SAPMU (ADAPT): 1000 clocks
#  B  WARNING  : firmware reports risk 1 -> core at clk/2, the escalation
#                shortens the running timer interval, then 250-clock periods
#  C  UART RX  : an ordinary peripheral interrupt does NOT change the mode
#  D  E-STOP   : GPIO pin 15 (falling edge, selected in GPIO_SAFE) while the
#                core sleeps: SAPMU -> CRITICAL (full rate), the GPIO ISR opens
#                the relay (GPIO 0); acknowledge -> back to WARNING (risk 1)
#  E  NORMAL   : risk 0, the timer returns to 1000 at its next reload
#  then: mode transitions = 4, counters printed, "PASS"
#
#  The testbench measures the timer intervals, interrupt latencies and the
#  e-stop -> relay response time independently.
# =============================================================================

.include "soc_defs.inc"

.equ NPER,         999                   # 1000 clocks
.equ WPER,         249                   #  250 clocks

.equ TICKS,        0x00                  # DMEM variables
.equ ESTOP,        0x04
.equ RXCNT,        0x08
.equ RXBYTE,       0x0C

reset:
    li   sp, STACK_TOP
    la   t0, isr
    csrw mtvec, t0
    li   s0, DMEM_BASE
    sw   zero, TICKS(s0)
    sw   zero, ESTOP(s0)
    sw   zero, RXCNT(s0)

    # GPIO: pin 0 = relay (output, closed = 1), pin 15 = e-stop (falling edge,
    # interrupt AND safety event)
    li   s1, GPIO_BASE
    li   t0, 1
    sw   t0, GPIO_DIR(s1)
    sw   t0, GPIO_OUT(s1)
    li   t0, 0x8000
    sw   t0, GPIO_TRIG(s1)
    sw   t0, GPIO_IE(s1)
    sw   t0, GPIO_SAFE(s1)
    li   t0, 0xFFFF
    sw   t0, GPIO_IP(s1)                 # drop the power-up edge

    li   t1, UART_BASE
    li   t0, UART_EN | UART_RX_IE
    sw   t0, UART_CTRL(t1)
    li   t1, INTC_BASE
    li   t0, (1 << IRQ_TIMER) | (1 << IRQ_UART) | (1 << IRQ_GPIO)
    sw   t0, INTC_IER(t1)

    # SAPMU: DIV_N 2, DIV_W 1, WARN_SLEEP; periods; enable
    li   t0, 0x16
    csrw mapcfg, t0
    li   t0, NPER
    csrw mapnper, t0
    li   t0, WPER
    csrw mapwper, t0
    csrwi mapctl, 1
    csrsi mlpctl, 1                      # WFI sleep

    # timer: periodic, interrupt, period from the SAPMU
    li   t1, TIMER_BASE
    li   t0, TIMER_EN | TIMER_RELOAD | TIMER_IE | TIMER_ADAPT
    sw   t0, TIMER_CTRL(t1)

    li   t0, MIE_MEIE
    csrw mie, t0
    csrsi mstatus, MSTATUS_MIE

# ----------------------------------------------------------------- A
    li   a0, 3
    jal  ra, wait_ticks
    print "A NORMAL ok\n"

# ----------------------------------------------------------------- B
    csrwi mapctl, 5                      # risk 1
    csrr a0, mapstat
    andi a0, a0, 0xF
    li   t6, 0x5                         # WARNING, DIV 1
    bne  a0, t6, fail
    li   a0, 5
    jal  ra, wait_ticks
    print "B WARNING ok\n"

# ----------------------------------------------------------------- C
    print "KEY?"                         # the testbench answers with one byte
wait_rx:
    wfi
    lw   t0, RXCNT(s0)
    beqz t0, wait_rx
    csrr a0, mapstat
    andi a1, a0, 3
    li   t6, 1
    bne  a1, t6, fail                    # still WARNING
    srli a1, a0, 8
    andi a1, a1, 0xF
    bnez a1, fail                        # no flag
    print "\nC UART ok\n"

# ----------------------------------------------------------------- D
    print "STP?"                         # the testbench pulls pin 15 low
wait_estop:
    wfi
    lw   t0, ESTOP(s0)
    beqz t0, wait_estop
    csrr a0, mapstat
    andi a1, a0, 3
    li   t6, 2
    bne  a1, t6, fail                    # CRITICAL
    srli a1, a0, 8
    andi a1, a1, 0xFF
    li   t6, 0x68                        # reason 6 (ESTOP), flag ESTOP
    bne  a1, t6, fail
    lw   t0, GPIO_OUT(s1)
    andi t0, t0, 1
    bnez t0, fail                        # relay open
    csrwi mapack, 8                      # GPIO IP already cleared by the ISR
    csrr a0, mapstat
    andi a1, a0, 3
    li   t6, 1
    bne  a1, t6, fail                    # back to WARNING (risk 1 still reported)
    print "\nD ESTOP ok\n"

# ----------------------------------------------------------------- E
    csrwi mapctl, 1                      # risk 0
    csrr a0, mapstat
    andi a0, a0, 0xF
    li   t6, 0x8                         # NORMAL, DIV 2
    bne  a0, t6, fail
    li   a0, 3
    jal  ra, wait_ticks
    csrr a0, maptrans
    li   t6, 4
    bne  a0, t6, fail
    print "E NORMAL ok\n"

    li   t1, TIMER_BASE
    sw   zero, TIMER_CTRL(t1)
    csrci mstatus, MSTATUS_MIE
    print "cyc N/W/C "
    csrr a0, mapcycn
    jal  ra, put_hex
    print " "
    csrr a0, mapcycw
    jal  ra, put_hex
    print " "
    csrr a0, mapcycc
    jal  ra, put_hex
    print "\nPASS\n"
done:
    j    done

fail:
    print "FAIL\n"
    j    done

# a0 more timer ticks, sleeping in between
wait_ticks:
    lw   t1, TICKS(s0)
    add  t1, t1, a0
wt_loop:
    wfi
    lw   t0, TICKS(s0)
    blt  t0, t1, wt_loop
    ret

# =============================================================================
# interrupt service routine (all sources through the INTC)
# =============================================================================
isr:
    addi sp, sp, -12
    sw   t0, 0(sp)
    sw   t1, 4(sp)
    sw   t2, 8(sp)
    li   t2, INTC_BASE
    lw   t0, INTC_IVR(t2)
    andi t0, t0, 0x1F
    li   t1, IRQ_GPIO
    beq  t0, t1, isr_gpio
    li   t1, IRQ_UART
    beq  t0, t1, isr_uart
    # timer
    lw   t1, TICKS(s0)
    addi t1, t1, 1
    sw   t1, TICKS(s0)
    li   t2, TIMER_BASE
    li   t1, 1
    sw   t1, TIMER_STATUS(t2)
    j    isr_out
isr_gpio:
    sw   zero, GPIO_OUT(s1)              # open the relay first
    li   t1, 0x8000
    sw   t1, GPIO_IP(s1)
    li   t1, 1
    sw   t1, ESTOP(s0)
    j    isr_out
isr_uart:
    li   t2, UART_BASE
    lw   t1, UART_RX_DATA(t2)
    sw   t1, RXBYTE(s0)
    lw   t1, RXCNT(s0)
    addi t1, t1, 1
    sw   t1, RXCNT(s0)
isr_out:
    lw   t0, 0(sp)
    lw   t1, 4(sp)
    lw   t2, 8(sp)
    addi sp, sp, 12
    mret

.include "soc_lib.s"
