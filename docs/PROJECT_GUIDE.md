# Advanced RISC-V RV32I SoC — Project Guide

A complete, self-contained explanation of the whole project: the architecture, every subsystem, how
it is verified, how to run it, and a viva (oral-exam) question bank. This is a **Vivado-simulation**
project — everything is proven by simulation and synthesis; no FPGA board is required.

---

## 1. Overview

The chip is an RV32I processor plus five advanced subsystems, wired over an AMBA-APB bus to a standard
set of peripherals, and exercised by two realistic embedded applications.

| Layer | Contents |
|-------|----------|
| **Core** | RV32I base integer ISA + Zicsr; machine mode; traps and interrupts |
| **Security** | Hardware shadow stack (return-address protection) |
| **Low power** | 10 techniques under software control (`mlpctl` CSR) |
| **Custom ISA** | `mac`, `crc16`, `isqrt`, `min/max` (custom-0 opcode) |
| **Reliability** | SEC-DED ECC on register file and data memory |
| **Protection** | RISC-V PMP subset (TOR / NA4 / NAPOT + lock) |
| **Peripherals** | UART, SPI, GPIO, Timer, Interrupt Controller on APB |
| **Applications** | Predictive-maintenance motor node; EV battery management system |

Every advanced feature is behind a Verilog `parameter` (default `1`), so the same source builds a
plain RV32I core or any combination of features — this is what the PPA study (Section 9) exploits.

---

## 2. Core microarchitecture

**Single-cycle** RV32I: each instruction completes fetch → decode → execute → memory → write-back in
one clock. **Harvard** memory: instruction memory (IMEM) and data memory (DMEM) are separate, so IMEM
is **not** readable as data — program constants and strings live in DMEM.

Datapath blocks (`design_codes/cpu/`):

| Module | Role |
|--------|------|
| `pc.v`, `pc_select_mux.v` | program counter and next-PC selection (seq / branch / jump / trap) |
| `instr_mem.v` | instruction memory (loads the `.mem` image) |
| `main_control.v`, `cpu_control.v`, `alu_control.v` | instruction decode and control signals |
| `immediate_generator.v` | I/S/B/U/J immediate forming |
| `reg_file.v` | 32×32 register file (**ECC-protected**) |
| `alu.v`, `alu_operand_mux.v` | arithmetic/logic unit and operand selection |
| `branch_unit.v` | branch condition evaluation |
| `load_store_unit.v`, `data_mem.v` | memory access (DMEM **ECC-protected**) |
| `wb_mux.v` | write-back source selection |
| `csr_unit.v` | control/status registers, trap/interrupt entry, `mret` |
| `security_unit.v` | shadow stack |
| `custom_unit.v` | custom instructions |
| `cpu_power_ctrl.v`, `clock_gate.v` | low-power control and clock gating |
| `pmp_unit.v` | physical memory protection |
| `cpu_datapath.v`, `cpu_core.v`, `cpu_top.v` | datapath, core, and top-level assembly |
| `cpu_parameters.vh`, `secded.vh` | shared parameters; SEC-DED ECC functions |

**Parameters** (all default `1`): `SECURITY`, `LOW_POWER`, `CUSTOM_EXT`, `ECC`, `PMP`. They thread
through `cpu_datapath → cpu_core → cpu_top → soc_top`.

**Traps and interrupts (Zicsr, machine mode):** standard CSRs `mstatus`, `mie`, `mip`, `mtvec`,
`mepc`, `mcause`, `mtval`, `mscratch`; `ecall`, `ebreak`, `mret`, and `wfi`. External interrupts
arrive from the INTC peripheral.

---

## 3. Security — hardware shadow stack

A normal RISC-V core cannot detect a **stack-smashing attack**: a buffer overflow that overwrites a
saved return address redirects `ret` to attacker-chosen code (ROP/return hijack). `security_unit.v`
keeps a hidden, on-chip **shadow stack** (depth 16) of return addresses:

- On a **call** (`jal`/`jalr` that writes `ra`) it pushes the link address.
- On a **return** it compares the popped shadow value with the actual target.
- A mismatch raises a **security fault (`mcause 24`)** and recovers at the true return address.

Properties: transparent (unmodified programs run as-is), on by default, **0 extra clock cycles**, and
~6 % more logic (measured: +202 LUT / +124 FF in Section 9). CSRs `msecctl 0x7C0` (enable/clear),
`msecstat 0xFC0` (status/fault count). Demonstrated by `programs/attack_demo.s` and asserted in the
SoC and application testbenches.

---

## 4. Low power — 10 techniques

Controlled by the custom `mlpctl` CSR (`0x7C1`) plus status CSRs `mlpsleep 0xFC4`, `mlpwake 0xFC5`,
`mlpgated 0xFC6`, and the standard `mcountinhibit 0x320`:

1. **Architectural clock gating** of idle datapath blocks (`clock_gate.v`).
2. **Operand isolation** — hold ALU/mul operands stable when the result is unused, killing switching.
3. **WFI sleep** — `wfi` stops the pipeline clock until an enabled interrupt wakes it.
4. **Counter inhibit** — `mcountinhibit` freezes `mcycle`/`minstret` when not needed.
5. **Unit-level enables** — the custom unit, ECC logic, etc. are clock-gated when their feature is idle.
6. **Memory-enable gating** — DMEM/reg-file activity only when a real access occurs.
7. **Branch/PC logic quiescing** on stalls.
8. **CSR-selectable aggressiveness** — software trades power for latency via `mlpctl` bits.
9. **Idle-detect** — automatic gating when the core is waiting on memory/peripherals.
10. **Sleep/wake bookkeeping** — `mlpsleep`/`mlpwake` count sleeps and wake events for measurement.

The PPA sweep shows the net effect: even with the added gating logic, **total power drops 178 → 149
mW** (dynamic 109 → 81). Under real application activity the saving is larger (`cpu_power_tb`, and the
motor/BMS idle periods).

---

## 5. Custom instructions (custom-0 opcode)

`custom_unit.v` adds single-instruction primitives that would otherwise be multi-instruction loops:

| Instruction | Function |
|-------------|----------|
| `mac rd, rs1, rs2` | multiply-accumulate (`rd += rs1*rs2`) — DSP/filters |
| `crc16 rd, rs1, rs2` | CRC-16 step — used by the telemetry framing in both applications |
| `isqrt rd, rs1` | integer square root (multi-cycle, stalls the pipeline until done) |
| `min/max rd, rs1, rs2` | signed min / max |

`isqrt` is the only multi-cycle op; it asserts a pipeline stall until complete. A **real bug** found
during random testing — `isqrt` losing an interrupt when cancelled by a trap in its very first cycle —
was fixed here (`assign stall = do_isqrt && !sq_done && !trap_taken;`) and preserved as regression
mutant #54. Tested by `programs/test_custom.s` and checked lock-step against the golden model.

---

## 6. Reliability — SEC-DED ECC

`secded.vh` implements a **Hsiao (39,32)** single-error-correcting, double-error-detecting code:
7 check bits protect each 32-bit word. ECC is applied to **both** the register file (`reg_file.v`) and
data memory (`data_mem.v`): encode on write, decode+correct on read.

- **1-bit error** → silently corrected; `mecccorr 0xFC7` correction counter increments.
- **2-bit error** → detected and trapped (`mcause 25` register, `26` memory); `meccunc 0xFC8` counts.
- `meccinj 0x7C2` injects faults for the campaign.

A **fault-injection campaign** (`programs/fi_workload.s`, `programs/test_ecc.s`) sweeps injected
errors and confirms every single-bit error is corrected and every double-bit error is detected. The
BMS application runs an ECC self-test on the SoC that reports exactly one correction.

---

## 7. Memory protection — PMP subset

`pmp_unit.v` implements a RISC-V-compatible **Physical Memory Protection** subset: 4 regions with
`pmpcfg0 0x3A0` and `pmpaddr0–3 0x3B0–0x3B3`, address-matching modes **TOR / NA4 / NAPOT**, R/W/X
permission bits, and a **lock bit** that freezes a region until reset. A disallowed access raises the
standard access-fault causes (`1` instruction, `5` load, `7` store). Tested by `programs/test_pmp.s`
and used in the BMS app to lock the over-voltage safety limit read-only, so a malicious "raise the
limit" command is rejected (`$NAK`).

---

## 8. SoC and peripherals (AMBA APB)

`soc_top.v` connects `cpu_top` to an APB bus (`apb_bus.v`) and five peripherals:

| Peripheral | Module(s) | Base addr |
|------------|-----------|-----------|
| UART (TX/RX, FIFO) | `uart_apb.v`, `uart_tx.v`, `uart_rx.v`, `sync_fifo.v` | `0x4000_0000` |
| SPI master | `spi_apb.v`, `spi_master.v` | `0x4000_1000` |
| GPIO (with edge detect) | `gpio_apb.v` | `0x4000_2000` |
| Timer | `timer_apb.v` | `0x4000_3000` |
| Interrupt controller | `intc_apb.v` | `0x4000_4000` |

Memory map: `0x0000_0000` IMEM · `0x2000_0000` DMEM · `0x4000_xxxx` peripherals.

---

## 9. PPA — cost of each feature

Real Vivado synthesis (`scripts/ppa.py`), Artix-7 `xc7a35tcpg236-1`, out-of-context, 10 ns target.
Fmax = 1 / (T − WNS). Cumulative feature ladder:

| configuration | LUT | FF | Fmax (MHz) | power (mW) | ΔLUT | ΔFF |
|---|--:|--:|--:|--:|--:|--:|
| base (plain RV32I) | 3429 | 1351 | 55 | 178 | – | – |
| + security | 3631 | 1475 | 51 | 181 | +202 | +124 |
| + low power | 4166 | 1702 | 38 | 149 | +535 | +227 |
| + custom ISA | 4518 | 1772 | 37 | 166 | +352 | +70 |
| + ECC | 6524 | 2055 | 24 | 252 | +2006 | +283 |
| + PMP (full) | 7167 | 2207 | 24 | 263 | +643 | +152 |

All five features: **+3738 LUT (+109 %), +856 FF (+63 %)**; Fmax 55 → 24 MHz.
Takeaways: security is cheap; low power lowers power despite adding gates; **ECC dominates** area and
timing because the Hsiao decode sits in the single-cycle critical path; the ~55 MHz base is the
expected price of a single-cycle core (whole datapath in one clock). Full table in
`build/ppa/ppa_summary.txt`.

---

## 10. Verification strategy

1. **Golden reference model** — `tools/rv32_iss.py`, a Python RV32I instruction-set simulator that
   models traps, CSRs, sleep, ECC and PMP. The RTL runs **lock-step** against it, register and PC
   compared every retired instruction, on directed tests and on random programs.
2. **Random program generation** — `tools/rv_randgen.py` emits random but legal programs (with fuzz,
   interrupt-priority, ECC and PMP scenarios); `scripts/random_test.py` runs batches against the model.
3. **Self-checking testbenches** — 37 benches (`testbench_codes/cpu|peripherals|soc|app`), each ends
   in `RESULT : PASS/FAIL`.
4. **Mutation testing** — `scripts/mutation_test.py` injects 54 deliberate bugs; the suite catches
   **54/54 (100 %)**. One mutant is a real bug this process discovered (the `isqrt` interrupt loss).
5. **Assembler** — `tools/rv32i_asm.py` builds the `.mem` images (supports `.asciz/.ascii/.byte`
   directives and quote-aware argument parsing).

Regression status: **52/52 simulations pass; 54/54 mutants caught.**

---

## 11. Applications

### 11.1 Predictive-maintenance motor node (`app_motor_tb`)
Reads vibration and current from a sensor model over SPI, computes health metrics, and streams
CRC-16-framed telemetry over UART. Interrupt-driven; sleeps (`wfi`) between samples for low power;
handles an emergency stop; and a planted attack is blocked by the shadow stack. Every telemetry field
is checked against an independently computed expected value and every frame's CRC verified.

### 11.2 EV battery management system (`app_bms_tb`)
Monitors 8 cells (voltages, pack current, temperature) over SPI, estimates state-of-charge, decides
cell balancing, and detects over-voltage / under-voltage / over-temperature / over-current faults. On
a sustained over-voltage it **opens the contactor before** the fault telemetry is even sent (measured
response time). The over-voltage safety limit is **PMP-locked** read-only, so a malicious "raise the
limit" command is rejected (`$NAK`); a malformed oversized command is blocked by the shadow stack
(`$SEC`); and an ECC self-test corrects an injected bit error (`$ECC`). All checked against the
independently computed scenario.

---

## 12. How to run

**Vivado GUI**
```tcl
source /path/to/advanced_riscv_soc_sapmu/scripts/create_vivado_project.tcl
```
Then Run Simulation → Run Behavioral Simulation. Set `app_motor_tb` / `app_bms_tb` as top for the
applications; edit `PROGRAM` in `soc_top_tb.v` for the other SoC programs.

**Command line (XSIM)**
```bash
python scripts/run_all.py        # 52/52
python scripts/mutation_test.py  # 54/54
python scripts/random_test.py    # random vs golden
python scripts/ppa.py            # PPA sweep -> build/ppa/ppa_summary.txt
```

---

## 13. Viva question bank

- **Why a shadow stack and not stack canaries?** A canary can be leaked or guessed and only detects
  contiguous overwrites; the shadow stack keeps return addresses in storage the program cannot
  address, and checks every return — it catches ROP as well, with zero cycle cost.
- **Why does ECC hurt Fmax the most?** It is single-cycle: the Hsiao decode-and-correct is combinational
  and sits in the register-file/DMEM read path, extending the critical path.
- **How does low power reduce power while adding gates?** The gating/operand-isolation logic is small,
  but it suppresses switching in much larger blocks; dynamic power scales with switching activity, so
  the net is a reduction (178 → 149 mW).
- **Why is IMEM not readable as data?** True Harvard architecture — separate instruction/data memories.
  Constants and strings are placed in DMEM; the assembler packs them accordingly.
- **How do you know the CPU is correct, not just "passing"?** Lock-step comparison against an
  independent golden ISS on directed *and* randomly generated programs, plus mutation testing proving
  the tests actually detect injected faults (54/54).
- **What is the difference between TOR, NA4 and NAPOT in PMP?** Address-matching modes: TOR = top of
  range (region ends at `pmpaddr`, starts at the previous), NA4 = a fixed 4-byte region, NAPOT =
  naturally-aligned power-of-two region encoded in the low bits of `pmpaddr`.
- **What happens on a double-bit error?** SEC-DED detects (cannot correct) it and traps —
  `mcause 25` for the register file, `26` for memory — so corruption is never used silently.
- **Why single-cycle and not pipelined?** Simplicity and exact golden-model equivalence for this
  study; the PPA numbers show the Fmax cost, which a pipeline would recover at the price of hazard
  logic — a natural future extension.
