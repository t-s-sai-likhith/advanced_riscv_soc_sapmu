# SAPMU — Architecture

**Safety-Aware Adaptive Power and Reliability Management Unit** for the
Advanced RISC-V RV32I SoC, plus the strict shadow-stack overflow mode and the
optional PMP default-deny policy developed in the same project.

---

## 1. Original architecture (unchanged parts)

Single-cycle RV32I + Zicsr core, machine mode, Harvard memories, APB
peripherals (UART, SPI, GPIO, Timer, INTC). Five parameter-switchable features:
hardware shadow stack (`security_unit`), 10 low-power techniques
(`cpu_power_ctrl`, `clock_gate`, …, CSR `mlpctl`), custom instructions
(`custom_unit`), SEC-DED ECC (`secded.vh`, `reg_file`, `data_mem`), 4-region PMP
(`pmp_unit`). The original power management is **static**: software writes
`mlpctl` (sleep enable, clock gating, isolation, divider) and the hardware
applies it unconditionally.

## 2. What the SAPMU adds

The SAPMU turns that static setting into a **risk-aware policy**: the core rate,
WFI sleep permission and the sensor sampling period follow an operating mode
chosen from (a) the application risk reported by firmware and (b) hardware
reliability / safety events.

```
                          always-on clock domain (clk)
      +---------------------------------------------------------------+
      | cpu_power_ctrl                                                |
      |   mlpctl ----------------------------+ lp_div                 |
      |                                      v                        |
      |   +-------------------- adaptive_power_ctrl (SAPMU) --------+ |
 core |   | sticky flags   ECC_WARN ECC_UNC SEC ESTOP               | |
 evts-+-->|   (set wins over ack)       |                            | |
 (x   |   | ECC window/threshold        |      RISK (mapctl)         | |
core_en)  |                   mode FSM: CRITICAL > WARNING > NORMAL | |
      |   |                             |                            | |
      |   |  div_eff  sleep_allow  wake_req  period/valid  escalate | |
      |   +-----+-----------+----------+----------+-----------+-----+ |
      |         v           v          v          |           |       |
      |   tick / core_en   sleep FSM (enter / wake)            |       |
      +---------|-----------------------------------|-----------|------+
                v                                   v           v
           core clock gate                   periph_subsystem: timer_apb (ADAPT)
                                                      gpio_apb  --safety_evt--> SAPMU
```

The SAPMU **does not handle faults**. ECC exceptions 25 / 26, the shadow-stack
exception 24, PMP access faults and all interrupts are generated and taken by
the CPU exactly as before; the SAPMU only observes copies of those events and
changes clock-rate / sleep / sampling policy. Nothing it does can mask, delay or
suppress a trap (it has no connection into the trap logic).

### 2.1 Files

| File | Change |
|---|---|
| `design_codes/cpu/adaptive_power_ctrl.v` | **new** — the SAPMU (FSM, flags, ECC policy, counters, CSRs) |
| `design_codes/cpu/cpu_power_ctrl.v` | instantiates it; effective divider, sleep permission, extra wake source, CSR mux; `SAPMU` parameter |
| `design_codes/cpu/cpu_datapath.v` | 3 observation outputs (copies of existing terms) |
| `design_codes/cpu/cpu_core.v`, `cpu_top.v` | wiring; `cpu_top` ports `safety_event`, `sapmu_*`; `SAPMU` parameter |
| `design_codes/soc/soc_top.v` | wiring GPIO → CPU, CPU → timer; `SAPMU` parameter |
| `design_codes/peripherals/timer_apb.v` | CTRL[3] ADAPT + adaptive-period interface |
| `design_codes/peripherals/gpio_apb.v` | SAFE register (0x18), `safety_evt` output |
| `design_codes/peripherals/periph_subsystem.v` | wiring |
| `design_codes/cpu/security_unit.v` | strict overflow mode (msecctl[3]) |
| `design_codes/cpu/pmp_unit.v` | default-deny policy (mpmppol) |
| `design_codes/cpu/cpu_parameters.vh`, `peripherals/periph_defines.vh` | new CSR / register defines |

### 2.2 Parameters and backward compatibility

* `SAPMU` (default **1**) on `soc_top`, `cpu_top`, `cpu_power_ctrl`; the unit is
  only built with `LOW_POWER = 1` (it lives in the low-power controller).
  `SAPMU = 0` builds no SAPMU (its CSRs are illegal, outputs pass-through).
* With `SAPMU = 1` the unit is **disabled at reset** (`mapctl.EN = 0`): effective
  divider = `mlpctl.DIV`, sleep permitted exactly as before, no wake request,
  no timer period, no flag latched. The only visible difference to the original
  CPU is that the new CSR addresses exist.
* Proof: the full original regression passes on the enhanced design; 40 random
  programs pass lock-step on the full CPU, the baseline CPU and the full CPU
  built with `SAPMU = 0`; the evaluation runs the original firmware on the
  original RTL (A), on the enhanced RTL with `SAPMU = 0` (B) and with the SAPMU
  built but disabled (B') and compares them cycle by cycle
  (`SAPMU_EVALUATION.md`).

## 3. Operating modes and FSM

| Mode | Core rate | WFI sleep | Timer period (ADAPT) | Wake |
|---|---|---|---|---|
| NORMAL (0) | `clk / 2^DIV_N` | allowed | `mapnper` | — |
| WARNING (1) | `clk / 2^min(DIV_W, DIV_N)` | if `WARN_SLEEP` | `min(mapwper, mapnper)` | a sleeping core is woken if `WARN_SLEEP = 0` |
| CRITICAL (2) | `clk` (DIV = 0) | only if `CRIT_SLEEP` (reset 0) | `min(mapwper, mapnper)` | a sleeping core is woken (unless `CRIT_SLEEP`) |

The mode is a pure, registered function of the sticky flags and the software
risk (no hidden state), evaluated every clock cycle:

```
crit = ECC_UNC | SEC | ESTOP | (RISK == 2)
warn = ECC_WARN | (RISK == 1)
mode_next = !EN ? NORMAL : crit ? CRITICAL : warn ? WARNING : NORMAL
```

`mode_next` uses the *next* values of flags / risk, so a fault changes the mode
on the clock edge after the event cycle (measured: e-stop pin → CRITICAL in
5 cycles including the 2-flop GPIO synchroniser and the edge detector).

```
           RISK=1 / ECC_WARN                ECC_UNC | SEC | ESTOP | RISK=2
  NORMAL ----------------------> WARNING ------------------------------> CRITICAL
    ^  ^                            |  ^                                   |
    |  +---- RISK=0 and ECC_WARN ---+  +-- hardware flags acked, RISK<=1 --+
    |        acked                                                         |
    +------------- all hardware flags acked and RISK = 0 ------------------+
  (any mode) --- EN = 0 ---> NORMAL (flags cleared, policy off)
```

* **Priority**: CRITICAL > WARNING > NORMAL, hardware critical events override
  any software risk (software cannot leave CRITICAL while a hardware flag is
  set, verified with risk 0 and risk 1 written while a flag is pending, and with a
  risk write in the same cycle as a fault).
* **Deterministic reset**: all registers reset synchronously with the core
  `reset` (same convention as `cpu_power_ctrl`): mode NORMAL, EN = 0, flags 0,
  `mapcfg = 0x10`, periods 0, counters 0.

### 3.1 Sticky flags, acknowledgement and recovery

| Flag (mapstat bit) | Set by | Cleared by |
|---|---|---|
| ECC_WARN (8) | correction count reaches ECC_THR | `mapack[0]` (also restarts the count) |
| ECC_UNC (9) | exception 25 / 26 taken | `mapack[1]` |
| SEC (10) | shadow-stack violation committed (trap or monitor mode, incl. strict overflow) | `mapack[2]` |
| ESTOP (11) | `safety_evt` level (GPIO `IP & SAFE`) — every cycle while it is 1 | `mapack[3]`, only effective once the source is gone |

* Set wins over clear in the same cycle → no event is lost by an acknowledge.
* A level source that is still active cannot be acknowledged away (the e-stop
  stays CRITICAL until the ISR has cleared the GPIO pending bit).
* Recovery to NORMAL needs acknowledge of every hardware flag **and** RISK = 0;
  the counters keep their history but do **not** influence the mode, so a past
  fault never blocks low-power operation permanently.
* `mapack` clears only SAPMU state; it never touches the CPU's trap state or the
  ECC / security counters.
* `EN = 0` returns to NORMAL and clears the flags (policy off). `LOCK = 1`
  freezes EN, LOCK, `mapcfg`, `mapnper`, `mapwper` until reset, so faulty or
  hostile code cannot switch the policy off or slow the critical path; RISK and
  `mapack` stay writable (the application must still report and acknowledge).

### 3.2 Event capture

* Core events (`ecc_corr_rf`, `ecc_corr_mem`, `ecc_unc`, `sec_fault`) are only
  valid on a core clock edge and are qualified with `core_en`, so a value held
  across several clocks by the divider (or during sleep) is counted once.
  The ECC terms are exactly the ones that increment `meccorr` / `meccunc`.
* `safety_evt` is in the always-on domain (same clock, no CDC) and is captured
  every cycle, including while the core sleeps.
* Events are latched only while EN = 1.

### 3.3 ECC warning policy

`corr_cnt` (8-bit, saturating) counts corrected single-bit errors (two in one
cycle = 2). `ECC_WARN` is set when `corr_cnt ≥ ECC_THR` (`ECC_THR = 0`: policy
off). With `ECC_WIN ≠ 0` the count restarts every `ECC_WIN × 16` clock cycles;
a write to `mapcfg` restarts the window (deterministic phase). `ECC_WIN = 0`:
no window, the count runs until ECC_WARN is acknowledged. Corrected data is
returned exactly as before; uncorrectable errors keep their exception and set
ECC_UNC.

*Limitation*: a sliding window is not implemented (fixed, restartable windows);
a burst that straddles a window boundary is counted in two windows.

## 4. CSRs

| Addr | Name | Fields |
|---|---|---|
| 0x7C3 | `mapctl` RW | [0] EN · [1] LOCK · [3:2] RISK (0 normal, 1 elevated, 2 critical; 3 is stored as 2) |
| 0x7C4 | `mapcfg` RW | [1:0] DIV_N · [3:2] DIV_W · [4] WARN_SLEEP · [5] CRIT_SLEEP · [7:6] 0 · [15:8] ECC_THR · [31:16] ECC_WIN (×16 cycles). Reset 0x0000_0010 |
| 0x7C5 | `mapnper` RW | normal sampling period (timer reload value; interval = value + 1 clocks × (PRESCALE + 1)) |
| 0x7C6 | `mapwper` RW | warning / critical period (used as `min(mapwper, mapnper)` when mapnper ≠ 0) |
| 0x7C7 | `mapack` W1 | [0] ECC_WARN [1] ECC_UNC [2] SEC [3] ESTOP (reads 0) |
| 0xFC9 | `mapstat` RO | [1:0] mode · [3:2] effective DIV · [4] sleep allowed · [5] EN · [6] LOCK · [7] safety_evt (live) · [11:8] flags · [15:12] last transition reason · [23:16] ECC count |
| 0xFCA | `mapcycn` RO | clock cycles in NORMAL (while EN) |
| 0xFCB | `mapcycw` RO | clock cycles in WARNING |
| 0xFCC | `mapcycc` RO | clock cycles in CRITICAL |
| 0xFCD | `maptrans` RO | number of mode transitions |

Reason codes: 1 RISK=1 · 2 ECC_WARN · 3 RISK=2 · 4 ECC_UNC · 5 SEC · 6 ESTOP ·
7 back to NORMAL (acknowledged / risk lowered) · 8 back to NORMAL because EN was
cleared. The reason is updated only on a transition.

CSR writes take effect on a core clock edge (as all other CSRs of
`cpu_power_ctrl`); the read-only block raises an illegal-instruction exception on
a write, by the existing `csr_unit` rule.

## 5. Interfaces to the existing power and fault mechanisms

| Signal | From → To | Meaning |
|---|---|---|
| `evt_ecc_corr_rf` | datapath → SAPMU | = `rf_scrub` (register-file repair) |
| `dmem_corr` | data_mem → SAPMU | corrected DMEM word used (already existed) |
| `evt_ecc_unc` | datapath → SAPMU | = `ecc_trap` (exception 25 / 26 taken) |
| `evt_sec` | datapath → SAPMU | `sec_fault && (instr_retired || sec_trap_taken)` |
| `safety_event` | GPIO (`IP & SAFE`) → SAPMU | urgent safety source (e-stop) |
| `div_eff` | SAPMU → divider tick | replaces `mlpctl.DIV` while EN |
| `sleep_allow` | SAPMU → sleep FSM | `sleep_en = mlpctl.SLEEP_EN && sleep_allow` |
| `wake_req` | SAPMU → sleep FSM | wake source in addition to `irq_pending` |
| `sapmu_period`, `_valid`, `_escalate` | SAPMU → timer | adaptive sampling period |

No combinational loop: `core_en` depends on registered SAPMU state only; the
SAPMU's next-state logic uses `core_en`, but only into registers.

### 5.1 Emergency-stop source

There is no dedicated e-stop input; all peripheral interrupts share
`irq_external`, so the SAPMU does **not** treat interrupts as faults (an
ordinary UART interrupt is verified not to change the mode). The new GPIO
register **SAFE** (0x18) selects which pins are safety sources:
`safety_evt = |(IP & SAFE)`, independent of IE, held until the ISR clears IP.

### 5.2 Adaptive sampling period (timer_apb)

`TIMER CTRL[3] ADAPT`. With ADAPT = 1 and a valid SAPMU period the period comes
from the SAPMU mode instead of LOAD, at three defined points:

1. **start** — a CTRL write that turns EN from 0 to 1 loads VALUE,
2. **reload** — an auto-reload expiry loads VALUE,
3. **escalation** — on the `escalate` pulse (mode became more urgent)
   `VALUE = min(VALUE, period)`: a pending long interval ends within one warning
   period.

Priority in one cycle: countdown / reload < escalation < APB register write
(software always wins; LOAD keeps its value and stays readable / writable).
ADAPT = 0 or no valid period: the original timer cycle for cycle. A mode change
to a *less* urgent mode takes effect at the next start / reload. This is real
hardware adaptation — firmware does not pick the period — but firmware must set
ADAPT once.

## 6. Strict shadow-stack overflow mode (`msecctl[3]`)

Compatibility mode (reset, unchanged): a 16-entry circular buffer; a deeper
call chain overwrites the oldest entry (`lost` counts them) and those returns
pass unchecked.

Strict mode:

* A **call that finds the stack full** is a violation *before* it executes:
  exception 24, `mepc` = the call, `mtval` = the call target, `rd` not written,
  **no push** (the trap is precise and the call can be retried). `msecexp` =
  the link that could not be saved, `msecgot` = the call target.
* A **return with an empty stack** is always a violation (also if entries were
  lost earlier in compatibility mode).
* `msecstat[9]` = a strict overflow happened (sticky, cleared by the clear bit);
  `msecstat[10]` = the last violation was an overflow (1) or a bad return (0),
  so one handler can tell them apart.
* Monitor mode + strict: the overflow is counted, the call executes (overwrite).

Implementation: the existing cause-24 exception already suppresses every write
of the trapping instruction; the only change was that a call is pushed only
when it retires (`do_push` / pointer update use `instr_retired` instead of
`instr_retired || sec_trap_taken`, which is equivalent for calls in the
original design because calls never raised a security trap).

Trade-offs: strict mode limits verified call depth to 16 (software must handle
the overflow trap, e.g. switch to compatibility mode for a known-deep section,
or treat it as a fatal error); returns are always verified, so a ROP via a lost
entry is impossible. Zero cycle overhead (verified: same `mcycle` count in both
modes). Recovery pattern used in the tests / BMS: on `msecstat[10] = 1` clear
`msecctl[3]` and MRET (the call is retried and executes in compatibility mode);
re-arm strict mode only at a point where the shadow stack is consistent (no
lost entries pending), otherwise the first unverifiable return traps.

## 7. PMP default-deny (project-specific extension, opt-in)

CSR `mpmppol` 0x7C8: `[0] DENY_DATA` (loads / stores that match **no** entry
fault, cause 5 / 7), `[1] DENY_EXEC` (fetches that match no entry fault,
cause 1), `[7] LOCK` (freezes mpmppol until reset). Reset 0 = the standard PMP
subset (no match → allowed). A matching entry — locked or unlocked — still
decides exactly as in the standard (lowest-numbered match wins; unlocked
entries do not restrict M-mode). Misaligned accesses keep their priority
(cause 4 / 6 before 5 / 7). The denied access never reaches memory or the bus.
Separate data / execute bits allow turning on data protection without having
described the code region yet. Firmware must configure covering entries first
(otherwise the next fetch / access faults — e.g. the trap handler itself).
Accesses are word-aligned (misaligned ones trap first), so an access cannot
straddle a permitted / denied boundary.

## 8. Limitations and future work

* The golden model does not model the SAPMU policy timing (EN = 1); those
  behaviours are covered by directed self-checking tests.
* Two configurable periods; CRITICAL uses the warning period. A third
  (critical) period and a sliding ECC window are straightforward extensions.
* Power numbers are Vivado vectorless estimates; a switching-activity (SAIF)
  based power flow on the synthesised netlist was not run.
* The SAPMU response time is bounded and measured in simulation for the tested
  paths (5 cycles e-stop → CRITICAL); the application-level response (relay)
  depends on firmware, and no formal worst-case proof was done.
* `mapack` can be written by any M-mode code (single privilege level); LOCK
  protects the configuration, not the acknowledgement.
