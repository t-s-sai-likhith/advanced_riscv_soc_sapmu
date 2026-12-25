# =============================================================================
# soc_demo.s  -  Combined demo (project document, Section 5 / Phase 6)
#
# Uses every block of the SoC:
#   UART  : prints messages; receives a key using the RX interrupt
#   SPI   : one transfer through the MOSI->MISO loopback (testbench wire)
#   GPIO  : LEDs on pins 0-3 toggle on every timer tick (in the ISR)
#   TIMER : periodic interrupt every TICK_CLOCKS clocks
#   INTC  : routes TIMER + UART interrupts to the CPU, IVR tells the source
#
# The testbench answers the "KEY?" prompt by sending 'Z' to uart_rx.
# =============================================================================

.include "soc_defs.inc"

.equ TICKS,    0x100                    # DMEM variables (offsets)
.equ RXCHAR,   0x104
.equ RXFLAG,   0x108
.equ N_TICKS,  4
.equ TICK_CLOCKS, 6000                # short for simulation; a printed line
                                        # must fit in one tick period

reset:
    li   sp, STACK_TOP
    la   t2, trap_handler
    csrw mtvec, t2
    li   s0, DMEM_BASE
    sw   zero, TICKS(s0)
    sw   zero, RXFLAG(s0)

    print "=== RISC-V RV32I SoC demo ===\n"

# ---- GPIO: LEDs ------------------------------------------------------------
    li   s1, GPIO_BASE
    li   t2, 0xF
    sw   t2, GPIO_DIR(s1)
    sw   zero, GPIO_OUT(s1)

# ---- SPI: loopback transfer ---------------------------------------------------
    li   s1, SPI_BASE
    li   t2, 0xA5
    sw   t2, SPI_TX_DATA(s1)
spi_wait:
    lw   t2, SPI_STATUS(s1)
    andi t2, t2, SPI_BUSY
    bnez t2, spi_wait
    lw   s2, SPI_RX_DATA(s1)
    print "SPI loopback 0xA5: "
    li   t2, 0xA5
    bne  s2, t2, fail
    print "OK\n"

# ---- interrupts: INTC + UART RX + TIMER ---------------------------------------
    li   s1, INTC_BASE
    li   t2, (1 << IRQ_TIMER) | (1 << IRQ_UART)
    sw   t2, INTC_IER(s1)

    li   s1, UART_BASE
    li   t2, UART_EN | UART_RX_IE
    sw   t2, UART_CTRL(s1)

    li   s1, TIMER_BASE
    li   t2, TICK_CLOCKS - 1
    sw   t2, TIMER_LOAD(s1)
    li   t2, TIMER_EN | TIMER_RELOAD | TIMER_IE
    sw   t2, TIMER_CTRL(s1)

    li   t2, MIE_MEIE
    csrw mie, t2
    csrsi mstatus, MSTATUS_MIE

# ---- main loop: report every timer tick ---------------------------------------
    li   s3, 0                          # last tick printed
tick_loop:
    lw   s4, TICKS(s0)
    beq  s4, s3, tick_loop
    mv   s3, s4
    print "tick "
    mv   a0, s3
    jal  ra, put_dec
    print " (LEDs toggled)\n"
    li   t2, N_TICKS
    blt  s3, t2, tick_loop

# ---- UART receive via interrupt -------------------------------------------------
    print "KEY?"
key_wait:
    lw   t2, RXFLAG(s0)
    beqz t2, key_wait
    print " got '"
    lw   a0, RXCHAR(s0)
    jal  ra, putc
    print "'\n"
    lw   t2, RXCHAR(s0)
    li   s5, 'Z'
    bne  t2, s5, fail

# ---- stop and check the LEDs followed the ticks ----------------------------------
    csrci mstatus, MSTATUS_MIE
    li   s1, TIMER_BASE
    sw   zero, TIMER_CTRL(s1)

    lw   s4, TICKS(s0)                  # LEDs = 0xF if odd number of ticks
    andi s4, s4, 1
    li   s5, 0xF
    beqz s4, even_ticks
    j    check_leds
even_ticks:
    li   s5, 0
check_leds:
    li   s1, GPIO_BASE
    lw   t2, GPIO_IN(s1)
    andi t2, t2, 0xF
    bne  t2, s5, fail

    print "All peripherals OK\n"
    print "PASS\n"
done:
    j    done

fail:
    csrci mstatus, MSTATUS_MIE
    print "FAIL\n"
    j    done

# =============================================================================
# Interrupt handler
# =============================================================================
trap_handler:
    addi sp, sp, -12
    sw   t0, 0(sp)
    sw   t1, 4(sp)
    sw   t2, 8(sp)

    csrr t0, mcause
    bgez t0, fail                       # exceptions are not expected

    li   t0, INTC_BASE
    lw   t1, INTC_IVR(t0)
    andi t1, t1, 31
    li   t2, IRQ_TIMER
    beq  t1, t2, isr_timer
    li   t2, IRQ_UART
    beq  t1, t2, isr_uart
    j    isr_exit

isr_timer:
    li   t0, TIMER_BASE                 # acknowledge at the timer
    li   t1, 1
    sw   t1, TIMER_STATUS(t0)
    li   t0, DMEM_BASE                  # ticks++
    lw   t1, TICKS(t0)
    addi t1, t1, 1
    sw   t1, TICKS(t0)
    li   t0, GPIO_BASE                  # toggle LEDs
    lw   t1, GPIO_OUT(t0)
    xori t1, t1, 0xF
    sw   t1, GPIO_OUT(t0)
    j    isr_exit

isr_uart:
    li   t0, UART_BASE                  # reading RX_DATA clears the irq
    lw   t1, UART_RX_DATA(t0)
    li   t0, DMEM_BASE
    sw   t1, RXCHAR(t0)
    li   t1, 1
    sw   t1, RXFLAG(t0)

isr_exit:
    lw   t0, 0(sp)
    lw   t1, 4(sp)
    lw   t2, 8(sp)
    addi sp, sp, 12
    mret

.include "soc_lib.s"
