# =============================================================================
# blink_gpio.s  -  "Blink GPIO" (project document, Phase 6)
#
# Pins 0-3 are outputs (LEDs). They are toggled 8 times with a delay loop.
# After every toggle the program reads the pins back through GPIO_IN
# (an output pin reads back its own driven value) to check them.
# =============================================================================

.include "soc_defs.inc"

.equ BLINKS, 8
.equ DELAY,  40

reset:
    li   sp, STACK_TOP
    li   s0, GPIO_BASE

    print "Blink: LEDs on GPIO[3:0]\n"

    li   t2, 0xF
    sw   t2, GPIO_DIR(s0)               # pins 0-3 = outputs
    li   s2, 0                          # LED pattern
    li   s3, BLINKS

blink_loop:
    xori s2, s2, 0xF                    # toggle all 4 LEDs
    sw   s2, GPIO_OUT(s0)

    li   s4, DELAY                      # delay
delay_loop:
    addi s4, s4, -1
    bnez s4, delay_loop

    lw   t2, GPIO_IN(s0)                # read the pins back
    andi t2, t2, 0xF
    bne  t2, s2, fail

    li   a0, '*'
    jal  ra, putc
    addi s3, s3, -1
    bnez s3, blink_loop

    print "\nLEDs toggled "
    li   a0, BLINKS
    jal  ra, put_dec
    print " times\n"
    print "PASS\n"
done:
    j    done

fail:
    print "\nFAIL: pin read-back mismatch\n"
    j    done

.include "soc_lib.s"
