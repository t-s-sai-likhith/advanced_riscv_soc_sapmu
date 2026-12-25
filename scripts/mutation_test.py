#!/usr/bin/env python3
"""
mutation_test.py - is the random verification strong enough?

Injects one deliberate bug ("mutant") at a time into a temporary copy of the
CPU RTL and runs scripts/random_test.py on it. A good verification flow must
FAIL on every mutant ("mutant killed"). A mutant that passes ("survived")
shows a hole in the tests.

  python scripts/mutation_test.py               # all mutants, 10 seeds each
  python scripts/mutation_test.py --seeds 20
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# (file, original text, mutated text, description)
MUTANTS = [
    ("alu.v", "`ALU_SRA:  Result = $signed(A) >>> B[4:0];", "`ALU_SRA:  Result = A >> B[4:0];",
     "ALU: SRA behaves like SRL"),
    ("alu.v", "`ALU_SLTU: Result = (A < B)", "`ALU_SLTU: Result = ($signed(A) < $signed(B))",
     "ALU: SLTU compares signed"),
    ("branch_unit.v", "branch_taken = (rs1_data >= rs2_data);",
     "branch_taken = ($signed(rs1_data) >= $signed(rs2_data));", "branch: BGEU compares signed"),
    ("immediate_generator.v", "instruction[30:25], instruction[11:8], 1'b0};",
     "instruction[30:25], instruction[11:8], 1'b1};", "immediate: B-type bit 0 set"),
    ("load_store_unit.v", "load_data = {{16{shifted[15]}}, shifted[15:0]};",
     "load_data = {{16{shifted[7]}}, shifted[15:0]};", "LSU: LH sign-extends from bit 7"),
    ("load_store_unit.v", "bus_wdata = {4{store_data[7:0]}};", "bus_wdata = {24'b0, store_data[7:0]};",
     "LSU: SB data only on byte lane 0"),
    ("main_control.v", "if (funct7 == 7'b0000000 ||", "if (funct7[6:1] == 6'b000000 ||",
     "decoder: R-type funct7 bit 0 ignored"),
    ("main_control.v", "(funct3 == 3'b101 && funct7 != 7'b0000000 && funct7 != 7'b0100000))",
     "(funct3 == 3'b101 && funct7 != 7'b0000000 && funct7 != 7'b0100000 && funct7 != 7'b0000001))",
     "decoder: SRLI with funct7 = 1 accepted"),
    ("main_control.v", "if (funct3 != 3'b000 && funct3 != 3'b001)", "if (funct3 == 3'b111)",
     "decoder: FENCE funct3 not checked"),
    ("csr_unit.v", "mtval        <= interrupt_taken ? 32'b0 : exc_tval;", "mtval        <= exc_tval;",
     "CSR: mtval not cleared on interrupts"),
    ("csr_unit.v", "if      (irq_pending[11]) irq_cause = `IRQ_M_EXTERNAL;",
     "if      (irq_pending[3]) irq_cause = `IRQ_M_SOFTWARE; else if (irq_pending[11]) irq_cause = `IRQ_M_EXTERNAL;",
     "CSR: wrong interrupt priority"),
    ("csr_unit.v", "mstatus_mpie <= 1'b1;", "mstatus_mpie <= 1'b0;", "CSR: MRET clears MPIE"),
    ("csr_unit.v", "if (instr_retire && cnt_ir)", "if ((instr_retire || trap_taken) && cnt_ir)",
     "CSR: minstret counts traps"),
    ("csr_unit.v", "`CSR_MEPC:         mepc          <= {csr_wdata[31:2], 2'b00};",
     "`CSR_MEPC:         mepc          <= csr_wdata;", "CSR: mepc low bits writable"),
    ("cpu_datapath.v", ".irq_allow       (!bus_busy),", ".irq_allow       (1'b1),",
     "datapath: interrupt allowed during a bus stall"),
    ("cpu_datapath.v", "else if (misaligned_target) begin", "else if (1'b0) begin",
     "datapath: misaligned jump not trapped"),
    # (pattern updated for the strict-overflow extension; same mutation as before)
    ("security_unit.v", "wire bad = is_ret && ( empty ? (strict || lost == 0) : (ret_target != top) );",
     "wire bad = is_ret && !empty && (ret_target != top);", "shadow stack: empty-stack return allowed"),
    ("security_unit.v", "lost <= lost - 1'b1;", "lost <= lost;", "shadow stack: lost count not decremented"),
    ("security_unit.v", "wire commit = instr_retired || sec_trap_taken;", "wire commit = instr_retired;",
     "shadow stack: not popped on a security trap"),
    # ---- low-power CPU (Phase 2) ----
    ("cpu_power_ctrl.v", "sleeping <= 1'b1;                  // WFI: go to sleep",
     "sleeping <= 1'b0;", "power: WFI never sleeps"),
    ("cpu_power_ctrl.v", "else if (core_en && wfi_retire && sleep_en && !irq_pending)",
     "else if (core_en && wfi_retire && sleep_en)", "power: sleeps although an interrupt is pending"),
    ("cpu_power_ctrl.v", "mlpctl <= {csr_wdata[5:4], 1'b0, csr_wdata[2:0]} & 6'b11_0111;",
     "mlpctl <= {csr_wdata[5:4], 1'b0, 1'b1, csr_wdata[1:0]};", "power: mlpctl.ISO_EN stuck at 1"),
    ("csr_unit.v", "wire cnt_cy = !(LOW_POWER && mcountinhibit[0]);", "wire cnt_cy = 1'b1;",
     "counters: mcountinhibit.CY ignored"),
    ("csr_unit.v", ".en   (!cg_en || reset || trap_taken || mret || csr_write),",
     ".en   (!cg_en || reset || trap_taken || csr_write),", "clock gating: CSR clock off during MRET"),
    ("cpu_datapath.v", ".en   (!cg_en || reset || is_call || is_ret || csr_wr_en),",
     ".en   (!cg_en || reset || is_call || is_ret),", "clock gating: security clock off on CSR write"),
    ("reg_file.v", "wire [4:0]  wr_addr = normal_wr ? rd         : (corr1 ? rs1  : rs2);",
     "wire [4:0]  wr_addr = normal_wr ? rs1        : (corr1 ? rs1  : rs2);",
     "register file: write goes to rs1 instead of rd"),
    ("cpu_datapath.v", "wire rs2_used = (opcode == `OPCODE_RTYPE) || (opcode == `OPCODE_STORE)  ||",
     "wire rs2_used = (opcode == `OPCODE_RTYPE) ||", "read gating: rs2 gated for stores"),
    ("cpu_datapath.v", "(opcode == `OPCODE_JALR)  || (opcode == `OPCODE_AUIPC);",
     "(opcode == `OPCODE_JALR);", "operand isolation: ALU isolated for AUIPC"),
    ("cpu_top.v", "wire [31:0] dmem_addr = (iso && !dmem_access) ? dmem_addr_q : dbus_addr;",
     "wire [31:0] dmem_addr = iso ? dmem_addr_q : dbus_addr;", "memory gating: DMEM address always held"),
    ("cpu_top.v", "assign ext_addr  = (iso && !ext_req) ? ext_addr_q  : dbus_addr;",
     "assign ext_addr  = iso ? ext_addr_q  : dbus_addr;", "quiet bus: address held during a transfer"),
    ("instr_mem.v", "wire read = !gate_en || !valid || (index != last_index);",
     "wire read = !gate_en || (index != last_index);", "fetch gating: stale word after reset"),
    # ---- custom instructions (Phase 3) ----
    ("custom_unit.v", "(crc >> 1) ^ 16'hA001", "(crc >> 1) ^ 16'hA003", "custom: wrong CRC polynomial"),
    ("custom_unit.v", "wire [31:0] mac_result = mac_c + mac_a * mac_b;",
     "wire [31:0] mac_result = mac_a * mac_b;", "custom: mac ignores the accumulator"),
    ("custom_unit.v", "if (cnt_in == 4'd15) begin", "if (cnt_in == 4'd14) begin",
     "custom: isqrt stops one iteration early"),
    ("custom_unit.v", "wire a_less = funct7_0 ? (cmp_a < cmp_b)", "wire a_less = 1'b0 ? (cmp_a < cmp_b)",
     "custom: minu/maxu compare signed"),
    ("custom_unit.v", "wire sq_start = do_isqrt && !sq_busy && !sq_done && !trap_taken;",
     "wire sq_start = do_isqrt && !sq_busy && !sq_done;", "custom: isqrt starts although it trapped"),
    ("cpu_datapath.v", "wire rs3_used = IsCustom && funct3 == 3'b000;",
     "wire rs3_used = IsCustom && funct3 == 3'b001;", "read gating: mac accumulator port gated"),
    ("main_control.v", "((funct3 == 3'b011 || funct3 == 3'b100) && funct7[6:1] == 6'b000000))",
     "((funct3 == 3'b011 || funct3 == 3'b100)))", "decoder: min/max accept any funct7"),
    # ---- SEC-DED ECC (Phase 4) ----
    ("secded.vh", "32'h7E0781E1", "32'h7E0781E0", "ECC: data bit 0 missing from a check bit"),
    ("secded.vh", "7'h01, 7'h02, 7'h04, 7'h08, 7'h10, 7'h20, 7'h40: ecc_single",
     "7'h01, 7'h02, 7'h04, 7'h08, 7'h10, 7'h20: ecc_single", "ECC: check-bit 6 error not correctable"),
    ("reg_file.v", "wire [31:0] wr_data = normal_wr ? write_data : (corr1 ? fix1 : fix2);",
     "wire [31:0] wr_data = normal_wr ? write_data : (corr1 ? raw1 : raw2);",
     "ECC: register scrub writes the uncorrected word"),
    ("data_mem.v", "else if (load && sgl) begin", "else if (1'b0) begin", "ECC: DMEM not scrubbed after a load"),
    ("data_mem.v", "wstrb[0] ? write_data[7:0]   : fix[7:0] };", "wstrb[0] ? write_data[7:0]   : raw[7:0] };",
     "ECC: byte store merges an uncorrected byte"),
    ("cpu_datapath.v", "(MemRead || (MemWrite && funct3[1:0] != 2'b10));", "MemRead;",
     "ECC: byte store into a bad word not trapped"),
    ("cpu_datapath.v", "            meccinj <= 2'b00;                    // injected into this store",
     "            meccinj <= meccinj;", "ECC: meccinj not cleared after the store"),
    # ---- memory protection (Phase 5) ----
    ("pmp_unit.v", "x  = addr[n] ^ (addr[n] + 32'd1);", "x  = addr[n] & ~(addr[n] + 32'd1);",
     "PMP: NAPOT region half the size"),
    ("pmp_unit.v", "2'd1:    match = (wa >= lo) && (wa < addr[n]);", "2'd1:    match = (wa >= lo) && (wa <= addr[n]);",
     "PMP: TOR upper bound included"),
    ("pmp_unit.v", "                if (cfg[n][7])", "                if (1'b1)",
     "PMP: unlocked entries restrict M-mode"),
    ("pmp_unit.v", "                if (!cfg[i][7])", "                if (1'b1)",
     "PMP: locked pmpcfg byte still writable"),
    ("pmp_unit.v", "if (!found && match(a, n)) begin", "if (match(a, n)) begin",
     "PMP: last matching entry decides"),
    ("cpu_datapath.v", "else if (MemRead && pmp_r_fault) begin", "else if (MemRead && pmp_w_fault) begin",
     "PMP: loads checked against W permission"),
    ("cpu_datapath.v", ".fetch_addr (current_pc),", ".fetch_addr (alu_result),",
     "PMP: fetch checked at the data address"),
    ("pmp_unit.v", "cfg_warl = {v[7], 2'b00, v[4:3], v[2], v[1] & v[0], v[0]};",
     "cfg_warl = {v[7], 2'b00, v[4:3], v[2], v[1], v[0]};", "PMP: W without R accepted"),
    # bug found by the random test in Phase 5 (kept as a regression mutant)
    ("custom_unit.v", "assign stall = do_isqrt && !sq_done && !trap_taken;",
     "assign stall = do_isqrt && !sq_done;", "custom: isqrt stalls although it trapped (lost trap)"),
    # ---- SAPMU project: adaptive power manager, strict shadow stack, PMP default-deny ----
    ("adaptive_power_ctrl.v", "crit_n ? M_CRITICAL :\n                        warn_n ? M_WARNING  : M_NORMAL;",
     "warn_n ? M_WARNING  :\n                        crit_n ? M_CRITICAL : M_NORMAL;", "SAPMU: WARNING checked before CRITICAL"),
    ("adaptive_power_ctrl.v", "wire crit_n = (|flags_n[3:1]) || (risk_n == 2'd2);", "wire crit_n = (risk_n == 2'd2);",
     "SAPMU: hardware faults do not force CRITICAL"),
    ("adaptive_power_ctrl.v", "wire [3:0] flags_n = en ? (evt | (flags & ~ack)) : 4'b0;",
     "wire [3:0] flags_n = en ? ((evt | flags) & ~ack) : 4'b0;", "SAPMU: acknowledge wins over a new event"),
    ("adaptive_power_ctrl.v", "{core_en && sec_fault,    core_en && ecc_unc,", "{sec_fault,    core_en && ecc_unc,",
     "SAPMU: core event not qualified by a core edge"),
    ("adaptive_power_ctrl.v", "wire [1:0]  div_w      = (div_w_raw > div_n) ? div_n : div_w_raw;",
     "wire [1:0]  div_w      = div_w_raw;", "SAPMU: WARNING divider slower than NORMAL"),
    ("cpu_power_ctrl.v", "if (irq_pending || sap_wake) begin", "if (irq_pending) begin",
     "power: SAPMU wake-up from sleep lost"),
    ("cpu_power_ctrl.v", "if (irq_pending || sap_wake) begin", "if (sap_wake) begin",
     "power: interrupt wake-up from sleep lost"),
    ("security_unit.v", "wire ovf = is_call && full && strict;", "wire ovf = 1'b0;",
     "strict shadow stack: overflow not enforced"),
    ("security_unit.v", "                if (instr_retired) begin\n                ptr        <= ptr + 1'b1;",
     "                if (1'b1) begin\n                ptr        <= ptr + 1'b1;", "strict shadow stack: trapped call pushes"),
    ("security_unit.v", "empty ? (strict || lost == 0)", "empty ? (lost == 0)",
     "strict shadow stack: unverifiable return accepted"),
    ("pmp_unit.v", "wire d_nomatch = pol_dd && !any_match(data_addr);", "wire d_nomatch = 1'b0;",
     "PMP default-deny: data policy ignored"),
    ("pmp_unit.v", "wire d_nomatch = pol_dd && !any_match(data_addr);", "wire d_nomatch = pol_dd;",
     "PMP default-deny: also denies matched accesses"),
    ("../peripherals/timer_apb.v", "if (adapt && adapt_escalate && enable && value_reg > adapt_period)",
     "if (1'b0)", "timer: escalation does not shorten the interval"),
]


# mutants whose effect cannot be seen in the architectural state of the CPU
# (e.g. wasted work): checked by a unit testbench instead
UNIT_TB = {
    "custom: isqrt starts although it trapped": "custom_unit_tb",
    "ECC: check-bit 6 error not correctable": "ecc_tb",
    "ECC: register scrub writes the uncorrected word": "ecc_tb",
    "ECC: DMEM not scrubbed after a load": "ecc_tb",
    "PMP: TOR upper bound included": "pmp_unit_tb",
    "PMP: last matching entry decides": "pmp_unit_tb",
    "custom: isqrt stalls although it trapped (lost trap)": "custom_unit_tb",
    # SAPMU policy is disabled in the random programs (the golden model does not
    # model it): its mutants are checked by the SAPMU unit / CPU-level tests
    "SAPMU: WARNING checked before CRITICAL": "adaptive_power_ctrl_tb",
    "SAPMU: hardware faults do not force CRITICAL": "adaptive_power_ctrl_tb",
    "SAPMU: acknowledge wins over a new event": "adaptive_power_ctrl_tb",
    "SAPMU: core event not qualified by a core edge": "adaptive_power_ctrl_tb",
    "SAPMU: WARNING divider slower than NORMAL": "adaptive_power_ctrl_tb",
    "power: SAPMU wake-up from sleep lost": "cpu_top_tb",
    "strict shadow stack: trapped call pushes": "security_strict_tb",
    "strict shadow stack: overflow not enforced": "security_strict_tb",
    "strict shadow stack: unverifiable return accepted": "security_strict_tb",
    "timer: escalation does not shorten the interval": "timer_adapt_tb",
}



def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=10)
    ap.add_argument("--only", help="comma-separated mutant numbers")
    a = ap.parse_args()
    work = os.path.join(tempfile.gettempdir(), "rv_mutation")
    shutil.rmtree(work, ignore_errors=True)
    for d in ("design_codes", "testbench_codes", "tools", "scripts"):
        shutil.copytree(os.path.join(ROOT, d), os.path.join(work, d))
    env = dict(os.environ, RV_RANDOM_BUILD=os.path.join(tempfile.gettempdir(), "rv_mutation_build"))
    uenv = dict(os.environ, RV_BUILD=os.path.join(tempfile.gettempdir(), "rv_mutation_unit"))
    killed = 0
    print(f"{len(MUTANTS)} mutants, {a.seeds} random programs each\n")
    only = {int(x) for x in a.only.split(",")} if a.only else None
    for i, (f, old, new, desc) in enumerate(MUTANTS, 1):
        if only and i not in only:
            continue
        path = os.path.join(work, "design_codes", "cpu", f)
        orig = open(path).read()
        if old not in orig:
            sys.exit(f"mutant {i}: pattern not found in {f}")
        open(path, "w").write(orig.replace(old, new, 1))
        for attempt in range(2):                    # retry once after a tool error
            p = subprocess.run([sys.executable, os.path.join(work, "scripts", "random_test.py"),
                                "--count", str(a.seeds)], capture_output=True, text=True, env=env)
            if re.search(r"mismatches\s*:", p.stdout):
                break
        m = re.search(r"mismatches\s*:\s*(\d+)", p.stdout)
        n = int(m.group(1)) if m else -1
        how = f"{n}/{a.seeds} random programs detected it"
        if n < 0:                                   # the script stopped with an error
            lines = (p.stdout + p.stderr).strip().splitlines() or ["?"]
            how = "random test ERROR: " + lines[-1][:70]
        dead = n > 0
        unit_tb = UNIT_TB.get(desc)
        if not dead and unit_tb:                    # invisible at CPU level: unit testbench
            u = subprocess.run([sys.executable, os.path.join(work, "scripts", "run_all.py"),
                                "--tb", unit_tb, "--quiet"], capture_output=True, text=True, env=uenv)
            dead = "ALL PASSED" not in u.stdout
            how += f"; {unit_tb}: {'FAIL -> detected' if dead else 'pass'}"
        open(path, "w").write(orig)
        killed += dead
        print(f"  {i:2d}. {desc:48s} {'KILLED' if dead else 'SURVIVED'}  ({how})")
    total = len(only) if only else len(MUTANTS)
    print(f"\nmutation score: {killed}/{total} = {100 * killed / total:.0f} %")
    print(f"RESULT : {'PASS' if killed == total else 'FAIL'}")


if __name__ == "__main__":
    main()
