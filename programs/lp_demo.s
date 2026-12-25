# =============================================================================
# lp_demo.s  -  workload for the LOW-POWER CPU comparison (cpu_power_tb)
#
# A small sensor-processing task, the typical life of an IoT CPU:
#   every PERIOD clock cycles (timer):
#     * read 16 samples from the sensor port
#     * compute average, minimum, maximum and a checksum
#     * write the 4 results to the result port
#   then wait for the next period.
#
# The SAME program runs on both CPUs; a strap pin selects how it waits:
#   STRAP = 0 (baseline CPU)  : busy-waits, polling mip for the timer
#   STRAP = 1 (low-power CPU) : WFI sleep - the core clock is stopped,
#                               the always-on power controller wakes it
#                               when the timer interrupt is pending
#
# Device registers (cpu_power_tb):  0x00 TOHOST  0x0C TIMER  0x18 STRAP
#                                   0x1C SAMPLE  0x20 RESULT
# =============================================================================

.equ DEV,       0x4000F000
.equ TOHOST,    0x00
.equ TIMER,     0x0C
.equ STRAP,     0x18
.equ SAMPLE,    0x1C
.equ RESULT,    0x20
.equ DMEM,      0x20000000

.equ PERIOD,    1500
.equ PERIODS,   8
.equ NSAMP,     16

start:
    li   s1, DEV
    li   s0, DMEM
    li   t0, 0x080
    csrw mie, t0                        # timer interrupt enabled (MIE stays 0:
                                        # WFI wakes without taking a trap)
    lw   s2, STRAP(s1)                  # 1 = low-power mode
    beqz s2, setup_done
    csrsi mlpctl, 1                     # SLEEP_EN: WFI stops the core clock
setup_done:
    li   s3, 0                          # period counter

period:
    li   t0, PERIOD
    sw   t0, TIMER(s1)                  # next wake-up

    # ---- read the samples into DMEM ----
    li   t1, 0
read_loop:
    lw   t2, SAMPLE(s1)
    slli t3, t1, 2
    add  t3, t3, s0
    sw   t2, 0(t3)
    addi t1, t1, 1
    li   t4, NSAMP
    bne  t1, t4, read_loop

    # ---- average, min, max, checksum ----
    li   a0, 0                          # sum
    li   a1, 0x7FFFFFFF                 # min
    li   a2, 0                          # max
    li   a3, 0                          # checksum
    li   t1, 0
calc_loop:
    slli t3, t1, 2
    add  t3, t3, s0
    lw   t2, 0(t3)
    add  a0, a0, t2
    bge  t2, a1, no_min
    mv   a1, t2
no_min:
    ble  t2, a2, no_max
    mv   a2, t2
no_max:
    slli t5, a3, 5                      # checksum = checksum*33 ^ sample
    add  a3, a3, t5
    xor  a3, a3, t2
    addi t1, t1, 1
    li   t4, NSAMP
    bne  t1, t4, calc_loop
    srai a0, a0, 4                      # average of 16

    sw   a0, RESULT(s1)
    sw   a1, RESULT(s1)
    sw   a2, RESULT(s1)
    sw   a3, RESULT(s1)

    # ---- wait for the next period ----
    beqz s2, poll
    wfi                                 # low-power CPU: sleep
    j    woke
poll:
    csrr t0, mip                        # baseline CPU: busy-wait
    andi t0, t0, 0x080
    beqz t0, poll
woke:
    sw   zero, TIMER(s1)                # clear the timer interrupt

    addi s3, s3, 1
    li   t4, PERIODS
    bne  s3, t4, period

    li   t0, 1
    sw   t0, TOHOST(s1)
done:
    j    done
