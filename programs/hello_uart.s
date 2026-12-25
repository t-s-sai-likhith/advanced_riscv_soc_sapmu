# =============================================================================
# hello_uart.s  -  "UART Hello" (project document, Phase 6)
#
# Prints text and a few numbers over the UART by polling the TX FIFO.
# =============================================================================

.include "soc_defs.inc"

reset:
    li   sp, STACK_TOP

    print "Hello from the RISC-V SoC!\n"

    print "Counting: "
    li   s2, 1                          # s2 = counter (library keeps s-regs)
count_loop:
    mv   a0, s2
    jal  ra, put_dec
    li   a0, ' '
    jal  ra, putc
    addi s2, s2, 1
    li   t2, 6
    blt  s2, t2, count_loop
    print "\n"

    print "7 x 6 = "                    # small multiply by repeated add
    li   s3, 0
    li   s4, 6
mul_loop:
    addi s3, s3, 7
    addi s4, s4, -1
    bnez s4, mul_loop
    mv   a0, s3
    jal  ra, put_dec
    print "\n"

    li   t2, 42
    bne  s3, t2, fail
    print "PASS\n"
done:
    j    done

fail:
    print "FAIL\n"
    j    done

.include "soc_lib.s"
