# SAPMU — Evaluation (baseline vs enhanced)

Repeatable flow:

```bash
python scripts/sapmu_ppa.py     # synthesis, original vs enhanced  -> results/sapmu_eval/ppa.json, ppa_summary.txt
python scripts/sapmu_eval.py    # simulations + report             -> results/sapmu_eval/summary.json, report.txt
```

Both take the original project from `../advanced_riscv_soc` (read only; `--orig`
to change). All numbers below are copied from those generated files.

## 1. Configurations

| | Hardware | Firmware |
|---|---|---|
| **A** | original project RTL (unmodified folder) | original |
| **B** | enhanced RTL built with `SAPMU = 0` | original |
| **B'** | enhanced RTL with the SAPMU built, left disabled (reset state) | original |
| **C / D / E** | enhanced RTL, SAPMU enabled | SAPMU variants; one run passes through NORMAL (C), WARNING (D) and CRITICAL (E), time per mode from the SAPMU counters |
| **F** | strict shadow-stack overflow on | BMS SAPMU firmware runs strict; `test_sec_strict` |
| **G** | PMP default-deny on | `test_pmp_dd` |

C/D/E/F/G are run-time settings of the same hardware as C; they have no
separate synthesis result.

## 2. Methodology and assumptions

* **Area / timing**: Vivado 2025.2 synthesis, Artix-7 xc7a35tcpg236-1,
  out-of-context, 10 ns clock, exactly as the project's `ppa.py`;
  Fmax = 1 / (T − WNS). Synthesis estimates, no place & route.
* **Power**: Vivado `report_power` **vectorless** estimate (default switching
  activity, no simulation data). It is not a measurement and it does not see
  run-time clock gating, sleep or the divider. No board power was measured.
* **Activity**: measured in simulation by monitors outside the design
  (`evaluation/eval_monitor.vh`): *core-clock edges* = clock cycles in which
  the core clock is enabled (the dynamic-power-relevant activity of the
  core); sleep cycles; gated cycles; wake-ups.
* **Same workload**: every row of one application uses the same sensor model,
  the same gateway commands and the same clock. A / B / B' also use the same
  firmware → directly comparable. C–E use the SAPMU firmware, which is a
  **different program** (it waits the full sampling period, samples a
  CRITICAL machine every 4500 instead of 1500 clocks, does not sleep in
  CRITICAL, sends extra frames); compare C–E with A only with that in mind.
* **Latency**: interrupt latency = cycles from the external interrupt line
  rising to the interrupt trap on a core clock edge (averaged over all
  interrupts of the run). Fault → GPIO: motor e-stop pin falling → relay pin
  falling; BMS start of the fault-confirming round (timer expiry) →
  contactor pin falling.

## 3. Area, timing, vectorless power

| config | top | LUT | FF | Fmax (MHz) | power (mW) | dyn (mW) |
|---|---|--:|--:|--:|--:|--:|
| A0 original base RV32I | cpu_top | 3429 | 1351 | 55.1 | 178 | 109 |
| B0 enhanced base RV32I | cpu_top | 3429 | 1351 | 55.1 | 178 | 109 |
| A original, all features | cpu_top | 7167 | 2207 | 23.8 | 263 | 194 |
| B enhanced, SAPMU = 0 | cpu_top | 7231 | 2213 | 23.5 | 259 | 190 |
| C enhanced, SAPMU = 1 | cpu_top | 7456 | 2482 | 23.2 | 265 | 196 |
| SoC-A original | soc_top | 7854 | 2784 | 23.8 | 269 | 200 |
| SoC-B enhanced, SAPMU = 0 | soc_top | 7926 | 2807 | 23.5 | 276 | 207 |
| SoC-C enhanced, SAPMU = 1 | soc_top | 8277 | 3076 | 23.1 | 269 | 200 |

* A0 / A reproduce the original project's published PPA table exactly
  (3429 / 1351 / 55 / 178 and 7167 / 2207 / 24 / 263).
* The base build is unchanged (B0 = A0): all additions are behind feature
  parameters.
* Strict overflow + PMP default-deny (B − A): +64 LUT, +6 FF, −0.3 MHz.
* SAPMU (C − B): +225 LUT, +269 FF; the unit itself is 296 LUT / 269 FF
  (hierarchical report). SoC level (SoC-C − SoC-A): +423 LUT (+5.4 %),
  +292 FF (+10.5 %).
* Fmax: 23.8 → 23.2 MHz (−2.5 %); the critical path is the original one
  (PC → register-file ECC check bits). Power differences of a few mW are
  within the noise of a vectorless estimate and are not interpreted.

**Design improvement found by this evaluation.** The first SAPMU version
computed its mode combinationally from the same-cycle core fault events; the
critical path then ran from the PC through the trap logic into the SAPMU
transition counter (C: WNS −36.2 ns, 21.6 MHz). The core events are now
registered once at the SAPMU input (one clock of extra SAPMU reaction time,
the CPU's own traps unaffected), which restored the original critical path
(23.2 MHz). All tests were re-run after the change.

## 4. Activity and latency (simulation)

### 4.1 Motor node (16 sensor rounds)

| config | cycles | core-clock edges | edges / round | sleep cycles | wake-ups | irq latency avg / max | e-stop → relay |
|---|--:|--:|--:|--:|--:|--:|--:|
| A | 278 002 | 212 287 | 13 268 | 65 715 | 16 | 0.6 / 7 | 11 285 |
| B | 278 002 | 212 287 | 13 268 | 65 715 | 16 | 0.6 / 7 | 11 285 |
| B' | 278 002 | 212 287 | 13 268 | 65 715 | 16 | 0.6 / 7 | 11 285 |
| C–E | 394 920 | 252 457 | 15 779 | 75 848 | 26 | 0.7 / 1 | 28 |

SAPMU time per mode: NORMAL 187 218, WARNING 95 970, CRITICAL 111 670 cycles;
9 transitions. Telemetry: every field and CRC correct in all four runs.

### 4.2 BMS (14 measurement rounds)

| config | cycles | core-clock edges | edges / round | sleep cycles | wake-ups | irq latency avg / max | round → contactor |
|---|--:|--:|--:|--:|--:|--:|--:|
| A | 210 118 | 159 208 | 11 372 | 50 910 | 14 | 26.7 / 1160 | 1979 |
| B | 210 118 | 159 208 | 11 372 | 50 910 | 14 | 26.7 / 1160 | 1979 |
| B' | 210 118 | 159 208 | 11 372 | 50 910 | 14 | 26.7 / 1160 | 1979 |
| C–E | 310 874 | 182 335 | 13 024 | 33 508 | 16 | 101.3 / 5021 | 1987 |

SAPMU time per mode: NORMAL 222 584, WARNING 14 701, CRITICAL 73 549 cycles;
12 transitions.

### 4.3 SoC integration (sapmu_soc_tb, deterministic timing checks)

* Timer sampling intervals: exactly 1000 clocks (NORMAL) / 250 (WARNING,
  CRITICAL); an escalation ends the running interval ≤ 250 clocks later.
* E-stop pin → CRITICAL: **5 cycles**; → relay open: **19 cycles** (ISR, core
  woken from sleep).
* Interrupt latency: NORMAL (clk/4) avg 2.0 / max 3, WARNING (clk/2) avg 1.0 /
  max 1 cycles.

### 4.4 Custom instructions vs equivalent software (cycles, test_custom)

| kernel | software | custom | speed-up |
|---|--:|--:|--:|
| CRC-16, 32 bytes | 1760 | 196 | 8.9× |
| RMS of 32 samples (MAC + ISQRT) | 5520 | 245 | 22.5× |
| min / max of 32 values | 271 | 262 | 1.0× |
| 16-tap FIR (MAC) | 1283 | 131 | 9.7× |

(Re-measured; identical to the original project's figures.)

### 4.5 F and G

* Strict overflow (F): the same recursion takes the same `mcycle` count in
  strict and compatible mode (checked in `test_sec_strict`, test 10); the BMS
  runs in strict mode with all telemetry correct and one precise overflow trap
  in the 'R' command.
* PMP default-deny (G): the same load / store / device workload takes the same
  `mcycle` count with the policy off and on (`test_pmp_dd`, test 9).

## 5. Interpretation — what the numbers do and do not show

1. **Backward compatibility is exact.** A, B and B' are identical in every
   metric (cycles, core edges, sleep, wake-ups, instructions, interrupts,
   frames) for both applications: the SAPMU, the strict-mode and the
   default-deny hardware change nothing until they are enabled.
2. **The SAPMU firmware is not an energy saving in these scenarios.** The
   C–E runs use 19 % (motor) and 15 % (BMS) more core-clock edges per round
   than A. The main reason is a deliberate policy: CRITICAL forbids WFI sleep
   (`CRIT_SLEEP = 0`), so the core busy-waits at full rate (111 670 resp.
   73 549 cycles in CRITICAL). NORMAL at clk/2 reduces activity while normal,
   but the scenarios spend a large part of the time degraded. Setting
   `CRIT_SLEEP = 1` would trade this back. No energy improvement is claimed;
   no measured power exists for these runs (vectorless only).
3. **Responsiveness.** The SAPMU raises CRITICAL 5 cycles after the e-stop pin,
   independent of firmware and of the sleep / divider state, and wakes a
   sleeping core even without an enabled interrupt (`test_sapmu` test 9). The
   motor e-stop → relay time drops from 11 285 to 28 cycles, but that is
   mainly a **firmware** change (the SAPMU firmware opens the relay in the GPIO
   ISR); it is not attributed to the SAPMU hardware.
4. **Interrupt latency** with the divider is bounded by the divider period
   (max 3 cycles at clk/4 in the SoC test). The large BMS maxima (1160 in A,
   5021 in C–E) are interrupts that arrive while a trap handler with
   interrupts disabled transmits a UART frame; the C–E firmware has more such
   handler work (extra frames). They are firmware properties, not a hardware
   bound.
5. **BMS safety response is not delayed by the policy**: round start →
   contactor open 1979 (A) vs 1987 (C–E) cycles; the risk is written after
   the contactor output.
6. **No hard response-time guarantee is claimed** beyond the bounded,
   simulated SAPMU paths (5 cycles to CRITICAL; wake-up on the next cycle).

## 6. Not measured / not available

* Board power, post-implementation timing and SAIF-based power (not run).
* Energy per sample in joules: only the activity proxy (core-clock edges per
  round) is reported, because the available power figure is vectorless.
