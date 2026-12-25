# SAPMU — Verification

All results below were produced in this folder with Vivado 2025.2 XSIM.
Results that come from the original project's documentation are marked
"reported"; everything else was re-run and measured here.

## 1. Methodology

* **Independent expected values.** Unit benches compare with values written down
  by hand from the specification or computed by an independent model in the
  bench (e.g. integer-search square root, CRC computed in Python). Application
  benches derive expected modes / sampling periods from their *own* scenario
  model (health FSM, BMS protection model), never from the DUT's status CSRs.
  Counters are checked against counts the bench keeps from the outputs.
* **Golden-model lock-step.** Programs that do not enable the SAPMU policy are
  compared instruction by instruction (PC, instruction, register write, store,
  every trap with mcause / mtval) with `tools/rv32_iss.py`, which was extended
  with the strict shadow stack, the PMP default-deny policy and the SAPMU
  registers (exact while `mapctl.EN = 0`; the ISS refuses EN = 1).
* **Random programs.** `tools/rv_randgen.py` gained three scenarios: strict
  overflow recursion (with a handler that recovers via compatibility mode),
  a PMP default-deny data window, and SAPMU register WARL / read-back with the
  policy off. Random runs: full CPU, baseline CPU, full CPU built with `SAPMU = 0`.
* **Mutation testing.** 13 new mutants on top of the 54 original ones.
* No existing test was removed or weakened and no expected value was changed to
  make a test pass. Changes to existing benches: new ports tied to 0 (timer,
  periph_subsystem, cpu_top instances), a `+0x1C SAFETY` register in the
  cpu_top_tb test device, the `--sapmu` option, and the **fixed contactor
  monitor** in `app_bms_tb` (stronger than before; see §5).

## 2. New tests

| Test | Kind | What it checks |
|---|---|---|
| `adaptive_power_ctrl_tb` | unit, 120 checks | reset / CSR map / pass-through; N→W→N; W divider clamp; WARN_SLEEP / CRIT_SLEEP; RISK 3→2; hardware critical overrides risk; simultaneous risk write + fault; set wins over ack; events need a core edge (divider / sleep), held event counted once; safety event while asleep, level source cannot be acked away; ECC threshold, 2 events / cycle, window restart; periods + clamp + invalid 0; escalate pulse; disable (reason 8); LOCK; mode-cycle and transition counters vs bench counts |
| `test_sapmu.s` (cpu_top_tb) | CPU, 17 tests | SAPMU CSR reset values; RO write illegal; NORMAL clk/4 (mlpgated), WARNING clk/2, CRITICAL 0 stopped cycles; CRITICAL WFI does not sleep; NORMAL sleeps again after a fault; safety event wakes a sleeping core with no interrupt enabled; correctable ECC → data correct + WARNING; uncorrectable ECC → exception 26 still taken + CRITICAL; shadow-stack violation → exception 24 still taken + CRITICAL; timer interrupt at clk/4; hardware critical vs risk; maptrans = program's own count (14); disable; LOCK |
| `security_strict_tb` | unit, 99 checks | exact capacity, precise overflow trap without push, retry in compatible mode, strict empty return, monitor mode, interrupted call / return: no push / pop / log, compatible mode unchanged |
| `test_sec_strict.s` | CPU + lock-step | 10 tests incl. mepc / mtval / rd-not-written / msecexp / msecgot of the overflow trap, recovery, lost-entry return in strict mode, monitor mode, zero cycle overhead |
| `test_pmp_dd.s` | CPU + lock-step | 9 tests: WARL, compatibility mode, covered code / data / device, unmatched load 5 / store 7 / peripheral, misaligned priority, region boundary, DENY_EXEC fetch fault 1, matching entry decides, lowest match wins, LOCK, zero cycle overhead |
| `test_wfi_isqrt.s` | CPU + lock-step | back-to-back custom ops, ISQRT latency, interrupt in the first ISQRT cycle and during an ISQRT, WFI with pending irq, irq right after sleep starts, bus stall before WFI, two chained sources while asleep (order, no loss / duplicate), WFI as branch target |
| `isqrt_corner_tb` | unit, 104 checks | latency 17, back-to-back, mixed with single-cycle ops, trap in the first cycle (no start, no stale result), reset in the middle; all CG / ISO combinations |
| `timer_adapt_tb` | unit, 14 checks | ADAPT off ignores the period, start / reload / escalation, fallback without valid period, period change at the next reload, escalation never lengthens, APB write wins, prescaler |
| `gpio_safe_tb` | unit, 12 checks | SAFE register, event independent of IE, only selected pins, level until W1C, edge in the clear cycle kept, outputs never raise it |
| `sapmu_soc_tb` + `sapmu_soc.s` | SoC | every timer interval exact (1000 / 250 clocks by mode, escalated ≤ 250), UART interrupt does not change the mode, e-stop while asleep → CRITICAL ≤ 8 cycles and relay ≤ 400 cycles, interrupt latency per mode |
| `app_motor_sapmu_tb` | application | all original motor checks + $PMU mode = bench health model, 16 sampling intervals exact (9000 / 4500), transitions / mode time |
| `app_bms_sapmu_tb` | application | all original BMS checks + $PMU mode = bench protection model, 14 intervals exact (4000 / 1000), $UNC (exception 26 + CRITICAL), $OVF (one precise strict-overflow trap), strict mode with the attack still blocked |

## 3. Results

| Flow | Baseline (original sources, re-run) | Enhanced project (final run) | Log |
|---|---|---|---|
| Full regression `run_all.py` | **52/52 PASS** | **68/68 PASS** (52 original jobs + 16 new) | `results/baseline/run_all_baseline.txt`, `results/enhanced/run_all_final.txt` |
| Mutation `mutation_test.py` | **54/54 killed** | **67/67 killed** (54 original + 13 new) | `results/baseline/mutation_baseline.txt`, `results/enhanced/mutation_enhanced.txt` |
| Random vs golden (40 programs each) | full CPU, baseline CPU: PASS | full CPU, baseline CPU, full CPU with SAPMU = 0: PASS | in the regression logs |
| Lock-step directed programs | 6 PASS | 9 PASS (+ test_sec_strict, test_pmp_dd, test_wfi_isqrt) | |
| Evaluation runs (`sapmu_eval.py`) | — | all PASS, A == B == B' cycle-exact | `results/sapmu_eval/report.txt` |

The 16 new regression jobs: `adaptive_power_ctrl_tb`, `security_strict_tb`,
`isqrt_corner_tb`, `timer_adapt_tb`, `gpio_safe_tb`, `cpu_top_tb` with
`test_sapmu` / `test_sec_strict` / `test_pmp_dd` / `test_wfi_isqrt`,
`sapmu_soc_tb`, `app_motor_sapmu_tb`, `app_bms_sapmu_tb`, three lock-step
runs (`test_sec_strict`, `test_pmp_dd`, `test_wfi_isqrt`) and the random run
"full CPU, SAPMU absent".

How the new mutants were caught: 55–59 and 67 by their unit benches (the
random programs do not enable the SAPMU policy, by design); 60 by
`cpu_top_tb` (`test_sapmu` test 9); 61–66 by the random programs (strict:
10/10, 10/10, 4/10 programs; default-deny 9/10, 6/10; interrupt wake-up 9/10).

### Run history (reported for transparency)

* The first enhanced full regression (run while a mutation campaign and other
  simulations ran concurrently) reported **67/68**: `app_bms_sapmu_tb` failed
  with behaviour inconsistent with the current firmware (the locked-limit
  command was not rejected). It passed standalone, through
  `run_all.py --group app` and in the final regression; the cause was not
  identified. One evaluation run under the same concurrent load reported
  `test_pmp_dd` FAIL; it passed in a direct re-run in the same build directory
  and in the final, unloaded evaluation run. The final regression and the final
  evaluation were run with no other job active. `sapmu_eval.py` now keeps a
  separate log per run so a recurrence can be inspected.
* The SAPMU unit was changed after the first synthesis (core events
  registered once, §3 of `SAPMU_EVALUATION.md`); all results above were
  produced after that change.

### Measured highlights

* `sapmu_soc_tb`: 4 NORMAL intervals of exactly 1000 clocks, 28
  WARNING / CRITICAL intervals of exactly 250, 2 escalated intervals ≤ 250;
  e-stop → CRITICAL 5 cycles, → relay 19 cycles.
* Applications: all original telemetry / CRC / security / PMP / ECC checks
  pass with the SAPMU firmware; motor 16 / 16 and BMS 14 / 14 sampling
  intervals have exactly the period expected from the bench's own health /
  protection model.

## 4. Mutants added

| # | Mutant | Expected detector |
|---|---|---|
| 55 | SAPMU: WARNING checked before CRITICAL | adaptive_power_ctrl_tb |
| 56 | SAPMU: hardware faults do not force CRITICAL | adaptive_power_ctrl_tb |
| 57 | SAPMU: acknowledge wins over a new event | adaptive_power_ctrl_tb |
| 58 | SAPMU: core event not qualified by a core edge | adaptive_power_ctrl_tb |
| 59 | SAPMU: WARNING divider slower than NORMAL | adaptive_power_ctrl_tb |
| 60 | power: SAPMU wake-up from sleep lost | cpu_top_tb (test_sapmu) |
| 61 | power: interrupt wake-up from sleep lost | random programs |
| 62 | strict shadow stack: overflow not enforced | random programs / security_strict_tb |
| 63 | strict shadow stack: trapped call pushes | random programs / security_strict_tb |
| 64 | strict shadow stack: unverifiable return accepted | random programs / security_strict_tb |
| 65 | PMP default-deny: data policy ignored | random programs |
| 66 | PMP default-deny: also denies matched accesses | random programs |
| 67 | timer: escalation does not shorten the interval | timer_adapt_tb |

The SAPMU-policy mutants are checked by unit / CPU-level benches because the
random programs never enable the policy (the golden model does not model it).

## 5. Pre-existing issue found: vacuous contactor check

`app_bms_tb` started its contactor monitor with `contact_was = 1`; the
contactor output is 0 during reset, so "contactor opened" was recorded ~100 ns
after reset and the check "opened before the fault telemetry" could never fail.
The monitor now arms only after the firmware has closed the contactor and also
requires the opening to happen in the fault round (after its start). Both the
original firmware and the SAPMU firmware pass the corrected check
(round start → contactor open ≈ 19.8 µs).
