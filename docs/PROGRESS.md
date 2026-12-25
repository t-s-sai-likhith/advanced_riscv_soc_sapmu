# Build progress: advanced_riscv_soc

| Phase | Content | Status |
|---|---|---|
| 1 | Golden reference model + random verification | DONE |
| 2 | 10 low-power techniques inside the CPU (`mlpctl` CSR) | DONE |
| 3 | Custom instructions (mac, crc16, isqrt, min/max) | DONE |
| 4 | ECC (SEC-DED) on register file + DMEM, fault injection | DONE |
| 5 | Memory protection (PMP, standard RISC-V subset) | DONE |
| 6 | Application 1: predictive-maintenance motor node | DONE |
| 7 | Application 2: EV battery management system | DONE |
| 8 | PPA comparison (area, Fmax, power) | next |
| 9 | Documentation, Vivado project, Word report | |

## Phase 1: golden model + random verification

New files
* `tools/rv32_iss.py`: golden reference model (Python ISS) of the CPU. RV32I + Zicsr,
  traps and interrupts, shadow stack, cycle-accurate bus wait states and the test-device timer.
* `tools/rv_randgen.py`: random test-program generator (ALU, memory, branches, loops, calls,
  return-address attacks, recursion overflow, CSRs, exceptions, interrupts, encoding fuzzing).
* `scripts/random_test.py`: runs programs on the RTL (XSIM) and on the golden model and compares
  the commit logs instruction by instruction.
* `scripts/mutation_test.py`: injects 19 typical bugs into the RTL and checks that random
  verification finds each one.
* `testbench_codes/cpu/cpu_top_tb.v`: new `+LOG=<file>` commit log.

Results
* Lock-step check: test_rv32i, test_security and sensor_avg all match the golden model exactly.
* 40 random programs: about 64,000 instructions, 1,400 exceptions (275 shadow-stack), 275 interrupts and
  8,000 stores. 0 mismatches.
* Mutation score 19/19 = 100 %.
* `run_all.py`: 33 testbenches + 4 golden-model checks, all pass.

## Phase 2: low-power CPU (all 10 techniques inside cpu_top)

| # | Technique | File |
|---|---|---|
| 1 | WFI sleep, woken by any pending enabled interrupt | `cpu_power_ctrl.v` |
| 2 | core clock gating (ICG) | `cpu_top.v`, `clock_gate.v` |
| 3 | fine-grained clock gating: CSR control registers, security unit | `csr_unit.v`, `cpu_datapath.v` |
| 4 | register-file write gating (one clock gate per register) | `reg_file.v` |
| 5 | register-file read gating | `cpu_datapath.v` |
| 6 | operand isolation (ALU, branch, PC adder, store data, CSR source) | `cpu_datapath.v` |
| 7 | memory access gating (DMEM address hold + read enable, IMEM fetch gating) | `cpu_top.v`, `data_mem.v`, `instr_mem.v` |
| 8 | quiet external bus | `cpu_top.v` |
| 9 | counter inhibit (`mcountinhibit` 0x320) | `csr_unit.v` |
| 10 | core clock divider /1 /2 /4 /8 with bus bridge | `cpu_power_ctrl.v`, `cpu_top.v` |

Control: custom CSR `mlpctl` (0x7C1) [0] SLEEP_EN [1] CG_EN [2] ISO_EN [5:4] DIV, reset 0x06.
Status CSRs: `mlpsleep` (0xFC4), `mlpwake` (0xFC5), `mlpgated` (0xFC6). `LOW_POWER = 0` builds the original CPU.

Verification
* The golden model now also models `mlpctl`, `mcountinhibit`, sleep timing and the sleep counters.
  Random programs include sleep, counter inhibit and gating on/off. Both builds (LOW_POWER = 0 and 1)
  match the golden model exactly.
* `programs/test_lowpower_cpu.s`: 12 directed checks (sleep / wake with and without trap, pending-irq rule,
  CG/ISO combinations, divider /2 /4 /8, bus accesses and interrupts under the divider). PASS.
* `testbench_codes/cpu/cpu_power_tb.v` + `programs/lp_demo.s`: normal CPU vs low-power CPU, same program,
  identical results:
  * core clock edges -75 % (asleep 75 % of the time)
  * register-file flip-flop clocks -99.5 %
  * CSR / security clocks -100 % (only clocked on updates)
  * DMEM -95 %, IMEM reads -78 %, external bus -98.7 %, ALU inputs -29 %, read ports -6 %
  * total clocked flip-flop edges -84.7 %, total data toggles -66.1 %
* Mutation test: 12 additional low-power mutants (31 in total), all caught. The quiet-bus mutant first
  survived: the test device read the address only at the end of an access. It is now APB-like (it takes
  the request in the first cycle and reports any change during the access as a bus protocol error),
  and that catches the mutant.
* `run_all.py`: 40/40 pass (35 testbenches + 3 lock-step + random programs on both CPU builds).

## Phase 3: custom instructions (`custom_unit.v`, opcode custom-0, `CUSTOM_EXT` parameter)

| Instruction | funct3 / funct7 | Operation | Cycles |
|---|---|---|---|
| `mac rd, rs1, rs2` | 000 / 0000000 | rd = rd + rs1 * rs2 (low 32 bits); rd is read through a 3rd register-file port | 1 |
| `crc16 rd, rs1, rs2` | 001 / 0000000 | CRC-16/MODBUS update of rs1[15:0] with byte rs2[7:0] | 1 |
| `isqrt rd, rs1` | 010 / 0000000 | floor(sqrt(rs1)), one result bit per cycle, stalls the core | 17 |
| `min` / `minu` | 011 / 000000u | smaller of rs1, rs2 (signed / unsigned) | 1 |
| `max` / `maxu` | 100 / 000000u | larger of rs1, rs2 (signed / unsigned) | 1 |

* Undefined funct3 / funct7 combinations raise an illegal-instruction trap. With `CUSTOM_EXT = 0` all of
  custom-0 is illegal (original CPU).
* Interrupts wait until an `isqrt` finishes. An `isqrt` cancelled by an interrupt in its first cycle never
  starts and is re-executed after the handler.
* Low power: operand isolation of the multiplier, CRC network and comparators, plus clock gating of the
  isqrt registers.
* Assembler, golden model and random generator support all instructions. Random programs run on the full
  CPU (LOW_POWER = 1, CUSTOM_EXT = 1) and on the baseline CPU (0, 0), where they must trap.

Verification
* `custom_unit_tb`: 14,627 checks (6 x 2000 random operand sets, 311 isqrt values with exact 17-cycle
  latency, operand isolation, cancelled isqrt). PASS.
* `programs/test_custom.s`: 7 directed tests (CRC "123456789" = 0x4B37, isqrt edge values, latency, signed
  and unsigned min/max, illegal encodings, interrupt during isqrt) plus the benchmark below. Lock-step
  identical to the golden model.

Benchmark (cycles, same results checked):

| Kernel | Software RV32I | Custom instructions | Speed-up |
|---|---|---|---|
| B1 CRC-16 of a 32-byte frame | 1760 | 196 | 8.9 x |
| B2 RMS of 32 samples (squares + square root) | 5520 | 245 | 22.5 x |
| B3 min and max of 32 values | 271 | 262 | 1.0 x |
| B4 16-tap FIR filter | 1283 | 131 | 9.7 x |

B3: on this single-cycle CPU a branch costs one cycle, so `min`/`max` gain little time. Their benefit is
branch-free code with constant timing (no data-dependent timing), which matters on pipelined CPUs and for
security.

* Mutation test: 7 custom-ISA mutants added (38 in total), all caught. "isqrt starts although it trapped"
  is invisible to software: the unit finishes and clears itself while the trap handler runs, and only
  wastes energy. `custom_unit_tb` catches it; `mutation_test.py` now uses a unit testbench for such mutants.
* `run_all.py`: 43/43 pass.

## Phase 4: SEC-DED ECC + fault injection (`ECC` parameter)

* Code: Hsiao (39,32), 32 data + 7 check bits (`secded.vh`, generated and exhaustively checked by Python).
  Corrects every single-bit error, detects every double-bit error.
* Register file (`reg_file.v`): check bits per register, SEC-DED decode on all 3 read ports, scrubbing
  (a corrected register is written back when the write port is free).
* Data memory (`data_mem.v`): check bits per word, correction on load + scrub, read-modify-write for byte/half
  stores, a separate check port (no combinational loop through the trap logic), software error injection.
* New exceptions: 25 = uncorrectable error in a register the instruction reads (mtval = register number),
  26 = uncorrectable DMEM error on a load or byte/half store (mtval = address).
* New CSRs: `meccinj` 0x7C2 (inject a 1- or 2-bit error into the next DMEM store, for self-test),
  `mecccorr` 0xFC7 (corrected errors), `meccunc` 0xFC8 (uncorrectable errors).
* The golden model tracks injected errors, so random programs (with injections) compare exactly.

Verification
* `ecc_tb`: 742 checks. All 39 bit positions (data and check bits) corrected and scrubbed in the register
  file and the DMEM, 500 random double errors detected, scrub delayed while the write port is busy, byte
  read-modify-write, injection.
* `programs/test_ecc.s`: 9 directed self-tests using `meccinj`. Lock-step identical to the golden model.
* `ecc_fault_tb`: fault-injection campaign. The same 300 random faults (random cycle, random register or
  data word, random bits) on a CPU with ECC and on one without:

| CPU | fault | runs | masked | corrected | detected | SDC | crash | hang |
|---|---|---|---|---|---|---|---|---|
| no ECC | 1-bit | 200 | 117 | 0 | 0 | 76 | 1 | 6 |
| ECC | 1-bit | 200 | 124 | 76 | 0 | **0** | 0 | 0 |
| no ECC | 2-bit | 100 | 45 | 0 | 0 | 50 | 2 | 3 |
| ECC | 2-bit | 100 | 45 | 0 | 55 | **0** | 0 | 0 |

  Without ECC, 42 % of the single-bit upsets corrupt the result (38 % silently). With ECC no fault ever
  produces a wrong result: single upsets are corrected, double upsets stop the program with an exception.
* Mutation test: 45/45 = 100 %. 7 ECC mutants were added. Faults never occur in normal random programs, so
  three ECC mutants are caught by `ecc_tb`. The byte-store merge mutant first survived; the generator now
  reads the word back after a read-modify-write. The old "register-file enable ignores RegWrite" mutant
  became equivalent with the new write path (it rewrites a register's own value), so it was replaced by
  "write goes to rs1 instead of rd". The generator now reads `mlpctl` back after changing it.
* `run_all.py`: 47/47 pass.

## Phase 5: memory protection (`pmp_unit.v`, `PMP` parameter)

A subset of the standard RISC-V PMP, so the CSRs behave as in the privileged specification:

* 4 regions: `pmpcfg0` (0x3A0, one byte per entry: R W X, A = OFF / TOR / NA4 / NAPOT, L) and
  `pmpaddr0..3` (0x3B0..0x3B3).
* The CPU only has machine mode, so as in the standard a region restricts it only when LOCKED. A locked
  entry ignores writes until reset, and the `pmpaddr` below a locked TOR entry is frozen too. Firmware
  locks its protection at boot, after which no bug or attack can undo it.
* The lowest-numbered matching entry decides; no match means allowed. WARL: bits 6:5 read 0, W without R
  is stored as 0.
* Denied accesses never reach memory or the bus: cause 1 instruction access fault (mtval = PC, highest
  priority), 5 load access fault, 7 store access fault (mtval = address). Misaligned has priority over an
  access fault, and an access fault over an ECC error.
* The golden model implements the same PMP. Every random program locks a read-only data region (NAPOT)
  and a no-access device word (NA4), then accesses them and writes the unlocked and locked entries.

Verification
* `pmp_unit_tb`: 132 checks. All 30 NAPOT sizes (8 B .. 4 GB) with exact boundaries, TOR bounds, NA4,
  priority, lock rules, WARL.
* `programs/test_pmp.s`: 9 directed tests, including execute protection: reading a locked code routine
  gives cause 5, jumping into it gives cause 1, and the routine never runs. Lock-step identical to the
  golden model.
* Random programs: load and store access faults compared with the golden model on both CPU builds.
* Mutation test: 8 PMP mutants; "TOR upper bound included" and "last match decides" are caught by
  `pmp_unit_tb`.

**Real bug found by the random test (fixed).** A new random scenario (several interrupts pending, then
enabled) produced an interrupt in exactly the first cycle of an `isqrt`. The CPU recorded the trap (mepc,
mcause, MIE cleared) but stayed on the `isqrt`: its stall signal was not cancelled by the trap, so the PC
froze and the interrupt handler never ran. Fix in `custom_unit.v`: no stall when the instruction traps
(as for bus stalls). `custom_unit_tb` now checks this, and the bug is kept as mutant 54.

Verification hardening: rare corner scenarios were made explicit in the generator, because they were
diluted as features were added: interrupt priority with several pending sources, WFI with a pending
interrupt, `mstatus` read back after MRET, counters read after `mcountinhibit`, an unlocked no-permission
PMP entry over the data window, an `isqrt` hit by an interrupt, and bursts of fuzzed encodings.
`mutation_test.py` retries once after a tool error.

* Mutation test: 54/54 = 100 % (no mutant detected by fewer than 3 of 10 random programs).
* `run_all.py`: 50/50 pass.

## Phase 6: Application 1 - predictive-maintenance motor node

Firmware `programs/motor_node.s` on the full SoC (soc_top, all 5 CPU features on). Each of 16 periods:
reads temperature + 32 vibration samples over SPI; computes RMS (`mac` + `isqrt`), peak (`max`), crest
factor (`mac` + software divide) and the temperature rate of rise; runs a 3-state health machine
(NORMAL/WARNING/CRITICAL) with hysteresis; drives the relay + alarm LED (relay opens in CRITICAL); sends a
CRC-16 telemetry frame (`crc16`); handles gateway commands; and deep-sleeps (WFI) with an adaptive period.

Testbench `testbench_codes/app/app_motor_tb.v`: soc_top + `motor_sensor_model` (SPI) +
`app_gateway` (UART, checks every CRC, decodes telemetry, sends commands) + an e-stop button on gpio[15].
The scenario (`motor_scenario.vh`) runs a motor from healthy through bearing wear to severe damage and back,
with two impact spikes and a fast temperature rise.

Supporting work
* The assembler gained `.asciz` / `.ascii` / `.string` / `.byte` directives and quote-aware operand
  splitting (commas inside `','` char literals). Strings in telemetry are emitted as packed-character
  immediates, because the CPU is Harvard (instruction memory is not readable as data).
* `run_all.py` gained an `app` group that compiles `testbench_codes/app` and runs the application testbenches.

Results (all checked automatically against independently computed values)
* 16 `$VIB` telemetry frames, every field correct: health state N->W->C->(recover), RMS, peak, crest factor,
  temperature, rate, impact / temp-rate flags. Every CRC-16 OK (24 frames checked, 0 bad).
* Health machine: WARNING at period 6, CRITICAL at period 9, recovering toward WARNING by period 14
  (slow hysteresis, as intended).
* Emergency stop: the button opens the relay and sends `$ESTOP`.
* Security: the gateway's malicious oversized "diagnostic" command overflows a stack buffer; the hardware
  shadow stack blocks the hijack (2 return-address violations from the one over-long payload), the node
  reports `$SEC` and keeps running.
* `$STAT` command answered, `$SUM` summary and `DONE` sent.
* RESULT : PASS.

## Phase 7: Application 2 - EV battery management system

Firmware `programs/bms_node.s` on the full SoC. Over 14 measurement rounds (standby -> drive -> charge ->
over-voltage fault -> isolated) it: reads 8 cell voltages + current + temperature over SPI (min/max cell via
the custom `min`/`max`); estimates State of Charge by coulomb counting; computes the cell imbalance and the
balancing mask; runs protection (over/under-voltage, over-current, over-temperature) with a fault counter
that OPENS THE CONTACTOR on a confirmed over-voltage; sends CRC-16 telemetry; obeys controller commands; and
deep-sleeps between rounds.

Shared code: the frame/CRC helpers were factored into `programs/frame_lib.inc` (used here; the motor node
keeps its inline copies). Testbench `testbench_codes/app/app_bms_tb.v` + `bms_sensor_model.v` +
`bms_scenario.vh`, reusing `app_gateway`.

Results (all checked automatically against independently computed values)
* 14 `$BMS` frames, every field correct: state S/A/F, SoC, vmin, vmax, imbalance, current (signed),
  temperature, balancing mask, protection flags. Every CRC OK (21 frames checked, 0 bad).
* Over-voltage at round 9, 2nd consecutive at round 10 -> the contactor opens BEFORE the fault telemetry is
  sent (the safety response happens first).
* Security: a "set over-voltage limit" command is rejected ($NAK) because PMP locks the limits read-only
  (this is the attack that could otherwise disable protection and start a fire); the malicious oversized
  command is blocked by the shadow stack ($SEC).
* ECC self-test: an injected 1-bit error in a stored cell reading is corrected (reported 1 correction).
* RESULT : PASS.

Bug found and fixed: the extracted `frame_lib.inc` had a truncated `frame_dec` (its epilogue was cut and it
fell through into `udiv`), leaking 12 bytes of stack and not restoring s4/s5 per call. This corrupted saved
registers and return addresses, which the shadow stack then flagged as a storm of violations - a good
illustration that the security hardware catches real stack corruption. A second bug: `cmd_ecc` kept its
baseline counter in t2, which `emit` clobbers; fixed by computing the result before emitting.


================================================================================
PHASE 8  -  PPA comparison (area / frequency / power per feature)
================================================================================

Goal: quantify what each advanced feature costs in silicon, measured by real
Vivado synthesis (not estimates), on the Artix-7 xc7a35tcpg236-1, out-of-context,
with a 10 ns (100 MHz) target clock.

To make a "base" RV32I core buildable, the shadow stack was put behind a new
`SECURITY` parameter (default 1), threaded through cpu_datapath -> cpu_core ->
cpu_top -> soc_top. SECURITY=0 ties off the security-unit outputs via a generate
block. CPU regression still 29/29 after the change (all five feature params now
independently switchable: SECURITY, LOW_POWER, CUSTOM_EXT, ECC, PMP).

scripts/ppa.py synthesizes cpu_top in a cumulative feature ladder and parses
report_utilization / report_timing_summary / report_power. Fmax = 1/(T - WNS).
Output: build/ppa/ppa_summary.txt.

 configuration       LUT     FF  Fmax(MHz)  power(mW)   dLUT    dFF
 ---------------------------------------------------------------------------
 base               3429   1351         55        178      -      -
 +security          3631   1475         51        181   +202   +124
 +lowpower          4166   1702         38        149   +535   +227
 +custom            4518   1772         37        166   +352    +70
 +ecc               6524   2055         24        252  +2006   +283
 +pmp(full)         7167   2207         24        263   +643   +152
 ---------------------------------------------------------------------------
 all five features: +3738 LUT (+109 %), +856 FF (+63 %) over base RV32I
 Fmax: base 55 MHz -> full 24 MHz

Reading the numbers:
* Base single-cycle RV32I is only ~55 MHz because fetch+decode+execute+memory
  are one combinational path; this is the expected trade of a single-cycle core.
* +security (shadow stack, depth-16): cheap, +202 LUT / +124 FF, ~4 MHz cost.
* +lowpower: adds area (clock-gating cells, operand isolation, the mlpctl logic)
  yet LOWERS power 178 -> 149 mW (dynamic 109 -> 81). This is the headline
  low-power result: the switching-activity cut beats the added gates even on a
  vectorless estimate; the application testbenches show a larger gain under real
  activity.
* +custom (mac/crc16/isqrt/min-max): modest +352 LUT, negligible Fmax change.
* +ecc is the dominant cost: +2006 LUT and the biggest Fmax hit (37 -> 24 MHz),
  because the Hsiao (39,32) encode on writes and decode+correct on reads of both
  the register file and DMEM sit directly in the single-cycle critical path.
* +pmp (4 regions, TOR/NA4/NAPOT + lock): +643 LUT, Fmax already floored by ECC.

Note: power here is a vectorless estimate (default switching activity). The
genuine low-power payoff is measured separately under real activity in
cpu_power_tb and in the motor / BMS application runs.

RESULT: full PPA table produced, saved to build/ppa/ppa_summary.txt.


================================================================================
PHASE 9  -  Documentation, Vivado project, and report  (FINAL)
================================================================================

Deliverables produced:

1. README.md - fully rewritten for the advanced SoC (was stale, inherited from
   the predecessor secure_riscv_soc project): feature table, architecture
   diagram, quick start, regression/mutation/PPA results, both applications,
   repository layout, memory map and custom-CSR list.

2. docs/PROJECT_GUIDE.md - new, complete reference: microarchitecture, all five
   subsystems in detail, SoC/peripherals, the PPA study, the verification
   strategy, both applications, how to run, and a viva (oral-exam) question bank.

3. scripts/create_vivado_project.tcl - corrected and completed: renamed to
   advanced_riscv_soc, added the app testbenches and their .vh scenario headers,
   added the cpu/app include dirs for the simulation fileset, fixed the header
   comments. Ran it end-to-end -> vivado_project/advanced_riscv_soc.xpr created
   cleanly (exit 0). Paths derive from the script location, so it is portable.

4. docs/Advanced_RISC-V_SoC_Report.docx - the Word project report (US Letter,
   title page, auto Table of Contents, page-numbered footer, 13 sections +
   2 appendices, 6 tables). Generated with docx-js; validated: well-formed XML,
   all tables/headings/content present. (The TOC is a Word field - open in Word
   and Update Field / F9 to populate page numbers.)

Final regression after all Phase 8/9 changes: 52/52 simulations pass,
54/54 mutants caught. All nine phases complete.


================================================================================
PHASE 10  -  SAPMU project (safety-aware adaptive power / reliability manager)
================================================================================

Done in a separate copy of the project (Desktop\advanced_riscv_soc_sapmu); the
figures above are the ORIGINAL project's reported results. New, measured
results and the full description are in:

  docs/SAPMU_IMPLEMENTATION_PLAN.md   baseline re-run, CSR allocation, decisions
  docs/SAPMU_ARCHITECTURE.md          controller, FSM, CSRs, strict mode, PMP policy
  docs/SAPMU_VERIFICATION.md          tests, regression / mutation results
  docs/SAPMU_EVALUATION.md            baseline vs enhanced PPA / activity / latency

Summary: adaptive_power_ctrl.v (NORMAL / WARNING / CRITICAL, hardware events
override software risk), timer ADAPT + GPIO SAFE, strict shadow-stack overflow
mode (msecctl[3]), PMP default-deny (mpmppol 0x7C8), golden model + random
generator + regression + mutation updates, SAPMU application variants.
