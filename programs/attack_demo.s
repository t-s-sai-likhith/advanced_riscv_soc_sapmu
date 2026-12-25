# =============================================================================
# attack_demo.s  -  Security demo on the full SoC (the project's novelty)
#
# A vulnerable function copies 16 bytes into a 12-byte stack buffer. The
# extra word overwrites the saved return address with the address of
# "attacker" code (a classic stack-smashing / ROP attack).
#
#   [1] protection OFF  -> behaves like any normal RISC-V core:
#                          the attacker code runs and hijacks the LEDs
#   [2] protection ON   -> the hardware shadow stack sees that the return
#                          address was changed, blocks the return
#                          (mcause = 24) and the program recovers
#   [3] cost            -> the same function workload takes exactly the
#                          same number of clock cycles with and without
#                          protection
#
# Output goes to the UART; the testbench prints it as a console.
# =============================================================================

.include "soc_defs.inc"

.equ PAYLOAD,   0x200                   # attacker "input" in DMEM
.equ SEC_CAUSE, 24

reset:
    li   sp, STACK_TOP
    la   t2, trap_handler
    csrw mtvec, t2
    li   s0, DMEM_BASE
    li   s1, GPIO_BASE
    li   t2, 0xF
    sw   t2, GPIO_DIR(s1)               # LEDs on GPIO[3:0]
    sw   zero, GPIO_OUT(s1)

    # attacker payload: 12 bytes of filler + address of evil code
    li   t2, 0x41414141                 # "AAAA"
    sw   t2, PAYLOAD+0(s0)
    sw   t2, PAYLOAD+4(s0)
    sw   t2, PAYLOAD+8(s0)
    la   t2, evil
    sw   t2, PAYLOAD+12(s0)

    print "=== Secure RISC-V SoC: hardware return-address protection ===\n"
    print "victim() copies 16 bytes into a 12-byte buffer; the extra\n"
    print "word overwrites its saved return address with 0x"
    la   a0, evil
    jal  ra, put_hex
    print "\n\n"

# -----------------------------------------------------------------------------
    print "[1] Protection OFF (behaves like a normal RISC-V core)\n"
    csrwi msecctl, 0
    li   s4, 0                          # set to 1 by the attacker code
    la   s5, after_1
    jal  ra, victim
after_1:
    beqz s4, fail                       # the attack must work here
    print "    -> attack SUCCEEDED, control flow hijacked\n\n"
    sw   zero, GPIO_OUT(s1)             # LEDs off again

# -----------------------------------------------------------------------------
    print "[2] Protection ON (hardware shadow stack)\n"
    csrwi msecctl, 7                    # enable + trap + clear
    li   s4, 0
    la   s5, fail                       # attacker code would jump to fail
    jal  ra, victim
after_2:                                # handler resumes here
    bnez s4, fail                       # attacker code must not have run
    print "    -> attack BLOCKED, program recovered at the real return address\n\n"
    csrr t2, msecfaults
    li   s6, 1
    bne  t2, s6, fail

# -----------------------------------------------------------------------------
    print "[3] Cost of protection (recursive sum, 10 nested calls)\n"
    csrwi msecctl, 3
    csrr s6, mcycle
    li   a0, 10
    jal  ra, sum_rec
    csrr s7, mcycle
    sub  s6, s7, s6
    csrwi msecctl, 0
    csrr s7, mcycle
    li   a0, 10
    jal  ra, sum_rec
    csrr s8, mcycle
    sub  s7, s8, s7
    csrwi msecctl, 3
    print "    cycles with protection    : "
    mv   a0, s6
    jal  ra, put_dec
    print "\n    cycles without protection : "
    mv   a0, s7
    jal  ra, put_dec
    print "\n"
    bne  s6, s7, fail
    print "    -> zero cycle overhead\n\n"

    print "Security faults detected: "
    csrr a0, msecfaults
    jal  ra, put_dec
    print "\nPASS\n"
done:
    j    done

fail:
    print "FAIL\n"
    j    done

# =============================================================================
# The vulnerable function
# =============================================================================
victim:
    addi sp, sp, -16
    sw   ra, 12(sp)                     # saved return address
    addi t1, s0, PAYLOAD                # source: "untrusted input"
    mv   t2, sp                         # destination: 12-byte buffer
    li   a1, 4                          # BUG: 4 words into 3-word buffer
copy_loop:
    lw   a2, 0(t1)
    sw   a2, 0(t2)
    addi t1, t1, 4
    addi t2, t2, 4
    addi a1, a1, -1
    bnez a1, copy_loop
    lw   ra, 12(sp)                     # ra = attacker's address now
    addi sp, sp, 16
    ret                                 # <-- hijacked return

# "Attacker" code: takes over the LEDs and reports itself
evil:
    li   t2, 0xF
    sw   t2, GPIO_OUT(s1)               # LEDs hijacked
    li   s4, 1
    print "    !!! attacker code is running (LEDs hijacked) !!!\n"
    jr   s5

# Recursive workload for the cost measurement
sum_rec:
    beqz a0, sum_done
    addi sp, sp, -8
    sw   ra, 4(sp)
    sw   a0, 0(sp)
    addi a0, a0, -1
    jal  ra, sum_rec
    lw   t1, 0(sp)
    add  a0, a0, t1
    lw   ra, 4(sp)
    addi sp, sp, 8
sum_done:
    ret

# =============================================================================
# Trap handler: report the security fault and recover
# =============================================================================
trap_handler:
    csrr t2, mcause
    li   t1, SEC_CAUSE
    bne  t2, t1, fail                   # nothing else is expected here

    print "    SECURITY FAULT (mcause 24): return to 0x"
    csrr a0, mtval                      # where the hijacked return wanted to go
    jal  ra, put_hex
    print " blocked\n    expected return address    : 0x"
    csrr a0, msecexp                    # the real one, from the shadow stack
    jal  ra, put_hex
    print "\n"

    csrr t2, msecexp                    # recover: continue at the real
    csrw mepc, t2                       # return address
    mret

.include "soc_lib.s"
