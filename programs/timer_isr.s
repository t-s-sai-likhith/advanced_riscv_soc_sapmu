# =============================================================================
# timer_isr.s  -  "Timer ISR Counter" (project document, Phase 6)
#
# The timer fires every 500 clocks. Its interrupt goes TIMER -> INTC -> CPU
# (machine external interrupt). The ISR increments a counter in DMEM.
# Meanwhile the main program keeps running its own loop, showing that the
# CPU returns to exactly where it was interrupted.
# =============================================================================

.include "soc_defs.inc"

.equ TICKS,       0x100                 # DMEM offsets
.equ WANTED,      5

reset:
    li   sp, STACK_TOP
    la   t2, trap_handler
    csrw mtvec, t2
    li   s0, DMEM_BASE
    sw   zero, TICKS(s0)

    print "Timer ISR test: timer every 500 clocks\n"

    li   t2, INTC_BASE                  # INTC: enable timer source
    li   s5, 1 << IRQ_TIMER
    sw   s5, INTC_IER(t2)

    li   t2, TIMER_BASE                 # timer: periodic, irq enabled
    li   s5, 499
    sw   s5, TIMER_LOAD(t2)
    li   s5, TIMER_EN | TIMER_RELOAD | TIMER_IE
    sw   s5, TIMER_CTRL(t2)

    li   s5, MIE_MEIE                   # CPU: enable external interrupts
    csrw mie, s5
    csrsi mstatus, MSTATUS_MIE

    li   s2, 0                          # main-loop work counter
main_loop:
    addi s2, s2, 1                      # "useful work" between interrupts
    lw   s3, TICKS(s0)
    li   s4, WANTED
    blt  s3, s4, main_loop

    csrci mstatus, MSTATUS_MIE          # stop
    li   t2, TIMER_BASE
    sw   zero, TIMER_CTRL(t2)

    print "Timer interrupts: "
    lw   a0, TICKS(s0)
    jal  ra, put_dec
    print "\n"

    lw   s3, TICKS(s0)
    li   s4, WANTED
    bne  s3, s4, fail
    beqz s2, fail                       # main loop must have run too
    print "PASS\n"
done:
    j    done

fail:
    print "FAIL\n"
    j    done

# =============================================================================
# Interrupt handler: save registers, find the source in the INTC, handle it
# =============================================================================
trap_handler:
    addi sp, sp, -12
    sw   t0, 0(sp)
    sw   t1, 4(sp)
    sw   t2, 8(sp)

    csrr t0, mcause
    bgez t0, fail                       # an exception here is a bug

    li   t0, INTC_BASE
    lw   t1, INTC_IVR(t0)               # which source?
    andi t1, t1, 31
    li   t2, IRQ_TIMER
    bne  t1, t2, isr_exit

    li   t0, TIMER_BASE                 # clear the cause at the source
    li   t1, 1
    sw   t1, TIMER_STATUS(t0)

    li   t0, DMEM_BASE                  # counter++
    lw   t1, TICKS(t0)
    addi t1, t1, 1
    sw   t1, TICKS(t0)

isr_exit:
    lw   t0, 0(sp)
    lw   t1, 4(sp)
    lw   t2, 8(sp)
    addi sp, sp, 12
    mret

.include "soc_lib.s"
