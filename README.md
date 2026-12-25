# Advanced RISC-V SoC with SAPMU

How quickly can a sleeping processor respond to a motor emergency stop? In our RTL simulation, the relay opened in **28 clock cycles**, down from 11,285 with the original firmware. The same RISC-V SoC also monitors an eight-cell EV battery pack.

This academic team project was developed at Sir M. Visvesvaraya Institute of Technology, Bengaluru. It combines a single-cycle RV32I + Zicsr processor, AMBA APB peripherals, hardware security, reliability mechanisms, and a Safety-Aware Adaptive Power and Reliability Management Unit (SAPMU). This repository is the portfolio copy maintained by **T S Sai Likhith**.

> The processor and applications were validated through RTL simulation and Vivado synthesis. Sensors, motor, battery cells, relay, contactor and gateway are testbench models. No physical prototype was built or tested in this study.

## Architecture

![SoC architecture](diagrams/09_soc_architecture.svg)

The single-cycle RV32I processor uses separate instruction and data memories and connects to UART, SPI, GPIO, Timer and Interrupt Controller through AMBA APB.

![Processor architecture](diagrams/01_complete_cpu_architecture.svg)

## Key features

| Subsystem | Function |
| --- | --- |
| RV32I + Zicsr | Single-cycle core, machine-mode CSRs, traps and interrupts |
| Hardware shadow stack | Checks return addresses and supports precise overflow traps in strict mode |
| Low-power control | Clock gating, operand isolation, WFI sleep and counter inhibit |
| Custom ISA | MAC, CRC-16, integer square root, minimum/maximum |
| SEC-DED ECC | Single-bit correction and double-bit detection on the register file and data memory |
| Physical memory protection | TOR/NA4/NAPOT region matching with lock and optional default-deny |
| SAPMU | Selects NORMAL, WARNING or CRITICAL modes from application risk and hardware fault events |

## Safety-aware adaptive power management

![SAPMU modes](diagrams/05_sapmu_modes.svg)

The SAPMU controls clock division, permission to enter WFI sleep and an adaptive timer interval. Hardware critical events take priority over software risk reports. A safety input can wake the sleeping CPU. Existing ECC, shadow-stack and PMP exception behavior is retained. SAPMU is disabled at reset until firmware enables it.

## Applications

### 1. Industrial motor predictive maintenance

![Motor node](diagrams/10_application1_motor_node.svg)

The firmware uses vibration RMS, peak and crest factor to estimate machine health, adapts its sampling behavior, and sends CRC-framed UART telemetry. The e-stop and hardware fault inputs trigger safety responses.

![Emergency-stop waveform](results/demo_waves/m3_estop_zoom.png)

### 2. Electric-vehicle battery management

![Battery management](diagrams/11_application2_ev_bms.svg)

The testbench models an eight-cell battery pack. Firmware monitors cell voltage, temperature and current, estimates state of charge, and opens the contactor on unsafe conditions before issuing fault telemetry.

![Contactor waveform](results/demo_waves/b2z_contactor_zoom.png)

## Recorded verification and evaluation results

The results below come from the team’s archived Vivado 2025.2 XSIM and synthesis runs.

| Metric | Recorded outcome |
| --- | ---: |
| Full regression | 68 / 68 passed |
| Mutation tests | 67 / 67 detected |
| Motor emergency-stop to relay open | 11,285 → 28 clock cycles |
| EV BMS fault round to contactor open | 1,987 clock cycles (19.87 µs at the simulated 100 MHz clock) |
| EV BMS normal → critical sampling interval | 4,000 → 1,000 clocks |
| Full SoC LUT utilization, original → enhanced | 7,854 → 8,277 (+5.4%) |
| Full SoC FF utilization, original → enhanced | 2,784 → 3,076 |
| Full SoC estimated Fmax, original → enhanced | 23.8 → 23.1 MHz |

The testbench uses a 100 MHz clock. Out-of-context synthesis for the Artix-7 xc7a35tcpg236-1 estimated 23.1 MHz for the enhanced SoC, so the simulation times do not establish physical response times. The power figures are Vivado vectorless estimates. With SAPMU disabled, both applications ran the original firmware in exactly the same number of cycles as the baseline.

See [recorded regression](results/enhanced/run_all_final.txt), [mutation results](results/enhanced/mutation_enhanced.txt), [evaluation report](results/sapmu_eval/report.txt), and [PPA summary](results/sapmu_eval/ppa_summary.txt).

## Repository structure

| Directory | Contents |
| --- | --- |
| [design_codes/](design_codes/) | CPU, peripherals and SoC Verilog RTL and include files |
| [testbench_codes/](testbench_codes/) | Self-checking unit, SoC and application testbenches |
| [programs/](programs/) | Assembly firmware, memory images and listings |
| [tools/](tools/) | Python assembler, instruction-set simulator and random-program generator |
| [scripts/](scripts/) | Vivado project creation, regression, mutation, random testing and PPA scripts |
| [evaluation/](evaluation/) | SAPMU evaluation testbench and monitoring code |
| [docs/](docs/) | Technical architecture, project guide, verification and evaluation notes |
| [diagrams/](diagrams/) | Team-supplied architecture and application illustrations |
| [results/](results/) | Selected simulation logs, comparison reports and waveform images |

## Run the design

Use Vivado 2025.2 with XSIM and Python 3.

Run this command in the Vivado Tcl Console from the repository root.

~~~tcl
source scripts/create_vivado_project.tcl
~~~

Run Behavioral Simulation. To simulate SAPMU applications, select app_motor_sapmu_tb, app_bms_sapmu_tb or sapmu_soc_tb as the simulation top.

Run the following commands from the repository root to verify the design.

~~~bash
python scripts/run_all.py
python scripts/run_all.py --group sapmu
python scripts/run_all.py --group strict
python scripts/run_all.py --group pmpdd
python scripts/mutation_test.py
python scripts/random_test.py
python scripts/ppa.py
~~~

If Vivado is not detected, set VIVADO_BIN to the local Vivado bin directory. Full original-versus-enhanced comparisons in sapmu_eval.py and sapmu_ppa.py require a separate original baseline source directory (supply it with --orig followed by its path). Recorded comparison results are included here.

## Technical documentation

- [Project guide](docs/PROJECT_GUIDE.md)
- [SAPMU architecture](docs/SAPMU_ARCHITECTURE.md)
- [Verification methodology and results](docs/SAPMU_VERIFICATION.md)
- [Evaluation and PPA](docs/SAPMU_EVALUATION.md)
- [Development progress](docs/PROGRESS.md)

## Research work

The following IEEE-format manuscripts describe the two applications. Both PDFs are private.

1. *Adaptive Power Management Driven by Machine Health and Hardware Faults in a Secure RISC-V Motor Monitoring SoC* — **T S Sai Likhith**, Shashank S Bedre, Pradeep Kumar K, Vikas and Sheetal Belaldavar.
2. *A Secure and Fault-Tolerant RISC-V Battery Management SoC with Risk-Driven Power Modes for Electric Vehicles* — Shashank S Bedre, **T S Sai Likhith**, Pradeep Kumar K, Vikas and Sheetal Belaldavar.

## Team and attribution

Department of Electronics and Communication Engineering, Sir M. Visvesvaraya Institute of Technology, Bengaluru.

See the [team repository maintained by Shashank S Bedre](https://github.com/ShashankBedre18/advanced_riscv_soc_sapmu).

This repository preserves the team’s RTL and testbench sources and includes selected verification records.
