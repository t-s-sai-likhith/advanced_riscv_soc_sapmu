#!/usr/bin/env python3
"""
sapmu_eval.py - repeatable BASELINE vs ENHANCED evaluation of the SAPMU project

Simulates the SAME application programs / scenarios (identical sensor models,
gateway commands and clocks) on:

  A   original project RTL + original firmware             (eval_*_tb, original folder)
  B   enhanced RTL built with SAPMU = 0 + original firmware (eval_*_sap0_tb)
  B'  enhanced RTL with the SAPMU built but disabled (reset state) + original
      firmware                                              (eval_*_tb, enhanced)
  C-E enhanced RTL + SAPMU firmware: NORMAL / WARNING / CRITICAL phases of one
      run (time per mode from the SAPMU counters)           (eval_*_sapmu_tb)
  F   strict shadow-stack overflow mode (BMS SAPMU firmware runs strict;
      test_sec_strict: zero-overhead check)
  G   PMP default-deny (test_pmp_dd: zero-overhead check)

and collects, from monitors OUTSIDE the design (evaluation/eval_monitor.vh):
cycles to complete the workload, core-clock edges (= cycles the core is
clocked), sleep cycles, gated cycles, wake-ups, instructions, interrupt latency,
e-stop -> relay and fault round -> contactor latency, CRC errors; plus the
SoC integration metrics (sapmu_soc_tb), the custom-instruction benchmark
(test_custom) and the synthesis results of scripts/sapmu_ppa.py (if run).

  python scripts/sapmu_eval.py                 # original = ../advanced_riscv_soc
  python scripts/sapmu_eval.py --orig <path>

Output: results/sapmu_eval/summary.json and results/sapmu_eval/report.txt
"""

import argparse
import glob
import json
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
from run_all import find_vivado_bin  # noqa: E402

FWD = lambda p: p.replace("\\", "/")
WORK = os.environ.get("RV_EVAL_BUILD") or os.path.join(tempfile.gettempdir(), "rv_sapmu_eval")
VBIN = None


def tool(n):
    return os.path.join(VBIN, n + (".bat" if os.name == "nt" else ""))


def run(cmd, cwd):
    p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    out = p.stdout + p.stderr
    if p.returncode != 0:
        print("\n".join(l for l in out.splitlines() if "ERROR" in l) or out[-3000:])
        sys.exit(f"failed: {os.path.basename(cmd[0])}")
    return out


def prepare(root, wd, with_sapmu):
    """assemble the programs of 'root' into wd and compile its RTL + benches"""
    os.makedirs(wd, exist_ok=True)
    for s in glob.glob(os.path.join(root, "programs", "*.s")):
        name = os.path.basename(s)[:-2]
        if name == "soc_lib":
            continue
        subprocess.run([sys.executable, os.path.join(root, "tools", "rv32i_asm.py"), s, "-o",
                        os.path.join(wd, name + ".mem")], check=True, stdout=subprocess.DEVNULL)
    srcs = []
    for g in ("cpu", "peripherals", "soc"):
        srcs += sorted(glob.glob(os.path.join(root, "design_codes", g, "*.v")))
    srcs += sorted(glob.glob(os.path.join(root, "testbench_codes", "app", "*.v")))
    if with_sapmu:
        srcs += [os.path.join(root, "testbench_codes", "cpu", "cpu_top_tb.v"),
                 os.path.join(root, "testbench_codes", "soc", "sapmu_soc_tb.v"),
                 os.path.join(ROOT, "evaluation", "eval_sapmu_tb.v")]
    srcs.append(os.path.join(ROOT, "evaluation", "eval_apps_tb.v"))
    inc = []
    for i in (("design_codes", "cpu"), ("design_codes", "peripherals"),
              ("testbench_codes", "peripherals"), ("testbench_codes", "app")):
        inc += ["-i", os.path.join(root, *i)]
    inc += ["-i", os.path.join(ROOT, "evaluation")]
    if os.path.isdir(os.path.join(root, "testbench_codes", "common")):     # testbench report library
        inc += ["-i", os.path.join(root, "testbench_codes", "common")]
    run([tool("xvlog")] + inc + srcs, wd)


def sim(wd, top, plus=(), tag=None):
    with open(os.path.join(wd, "xelab_opts.txt"), "w") as f:
        f.write(f"{top} -s {top}_snap -timescale 1ns/1ps\n")
    run([tool("xelab"), "-f", "xelab_opts.txt"], wd)
    with open(os.path.join(wd, "xsim_opts.txt"), "w") as f:
        f.write("\n".join([f"-testplusarg {p}" for p in plus] + ["-R"]) + "\n")
    out = run([tool("xsim"), f"{top}_snap", "-f", "xsim_opts.txt"], wd)
    open(os.path.join(wd, f"{tag or top}.log"), "w").write(out)          # one log per run
    ok = re.search(r"RESULT\s*:\s*PASS", out) is not None
    ev = {}
    for m in re.finditer(r"^EVAL (\S+) (\S+) (-?\d+)", out, re.M):
        ev[m.group(2)] = int(m.group(3))
    for m in re.finditer(r"^METRIC (\S+) (-?\d+)", out, re.M):
        ev[m.group(1)] = int(m.group(2))
    return ok, ev, out


def main():
    global VBIN
    ap = argparse.ArgumentParser()
    ap.add_argument("--orig", default=os.path.join(os.path.dirname(ROOT), "advanced_riscv_soc"))
    a = ap.parse_args()
    if not os.path.isdir(os.path.join(a.orig, "design_codes")):
        sys.exit(f"original project not found at {a.orig} (use --orig)")
    VBIN = find_vivado_bin()
    wo, we = os.path.join(WORK, "orig"), os.path.join(WORK, "enh")
    print(f"Vivado   : {VBIN}\noriginal : {a.orig}\nenhanced : {ROOT}\nwork     : {WORK}\n")
    res = {"runs": {}, "checks": {}}

    print("compiling the ORIGINAL project ...", flush=True)
    prepare(a.orig, wo, False)
    print("compiling the ENHANCED project ...", flush=True)
    prepare(ROOT, we, True)

    jobs = [("A",  "motor", wo, "eval_motor_tb"),       ("A",  "bms", wo, "eval_bms_tb"),
            ("B",  "motor", we, "eval_motor_sap0_tb"),  ("B",  "bms", we, "eval_bms_sap0_tb"),
            ("B'", "motor", we, "eval_motor_tb"),       ("B'", "bms", we, "eval_bms_tb"),
            ("C-E", "motor", we, "eval_motor_sapmu_tb"), ("C-E", "bms", we, "eval_bms_sapmu_tb")]
    for cfg, app, wd, top in jobs:
        print(f"[{cfg:3s}] {app:5s} {top} ...", flush=True)
        ok, ev, _ = sim(wd, top)
        ev["pass"] = ok
        res["runs"][f"{cfg}/{app}"] = ev
        print(f"       {'PASS' if ok else 'FAIL'}  cycles {ev.get('cycles')}  core edges {ev.get('core_edges')}  "
              f"sleep {ev.get('sleep_cycles')}", flush=True)

    print("[SoC] sapmu_soc_tb ...", flush=True)
    ok, ev, _ = sim(we, "sapmu_soc_tb")
    ev["pass"] = ok
    res["runs"]["SoC/sapmu_soc"] = ev
    for prog in ("test_custom", "test_sec_strict", "test_pmp_dd", "test_sapmu"):
        print(f"[CPU] cpu_top_tb {prog} ...", flush=True)
        ok, ev, out = sim(we, "cpu_top_tb", [f"IMEM={FWD(os.path.join(we, prog + '.mem'))}", "TIMEOUT=200000"],
                          tag=f"cpu_top_tb_{prog}")
        if prog == "test_custom":
            bench = {}
            # program console lines: raw ("  B1 ...") or, from the reporting
            # testbench, prefixed with "  [  time ns] PROGRAM> "
            for m in re.finditer(r"^(?:\s*\[[^\]]*\]\s*PROGRAM>)?\s+(B\d) (.+?)\s+(\d+)\s+(\d+)\s+([\d.]+) x", out, re.M):
                bench[m.group(1)] = dict(name=m.group(2).strip(), software=int(m.group(3)),
                                         custom=int(m.group(4)), speedup=float(m.group(5)))
            ev["benchmark"] = bench
        ev["pass"] = ok
        res["runs"][f"CPU/{prog}"] = ev

    # ---- equivalence of the original behaviour: A == B == B' (same workload) ----
    keys = ("cycles", "core_edges", "sleep_cycles", "gated_cycles", "wake_count", "instructions",
            "interrupts", "frames", "crc_errors")
    for app in ("motor", "bms"):
        A, B, Bp = (res["runs"][f"{c}/{app}"] for c in ("A", "B", "B'"))
        diff = {k: (A.get(k), B.get(k), Bp.get(k)) for k in keys if not (A.get(k) == B.get(k) == Bp.get(k))}
        res["checks"][f"{app}: A == B == B' (cycle-exact)"] = "identical" if not diff else diff

    ppa_json = os.path.join(ROOT, "results", "sapmu_eval", "ppa.json")
    if os.path.exists(ppa_json):
        res["ppa"] = json.load(open(ppa_json))

    outdir = os.path.join(ROOT, "results", "sapmu_eval")
    os.makedirs(outdir, exist_ok=True)
    json.dump(res, open(os.path.join(outdir, "summary.json"), "w"), indent=2)
    report(res, outdir)


def report(res, outdir):
    R = res["runs"]
    L = ["SAPMU evaluation (simulation: Vivado XSIM; same programs, sensor models and commands per row)", ""]
    for app, n in (("motor", 16), ("bms", 14)):
        L.append(f"== {app}: {n} sensor rounds ==")
        L.append(f"{'config':6s} {'pass':5s} {'cycles':>9s} {'core edges':>11s} {'edges/round':>12s} "
                 f"{'sleep':>8s} {'wake':>5s} {'irq lat avg/max':>16s} {'fault->GPIO':>12s}")
        for c in ("A", "B", "B'", "C-E"):
            e = R.get(f"{c}/{app}", {})
            lat = (f"{e.get('irq_latency_avg_x10', 0) / 10:.1f}/{e.get('irq_latency_max', 0)}"
                   if "irq_latency_max" in e else "-")
            fg = e.get("estop_to_relay_cycles", e.get("round_to_contactor_cycles", "-"))
            L.append(f"{c:6s} {str(e.get('pass')):5s} {e.get('cycles', 0):>9d} {e.get('core_edges', 0):>11d} "
                     f"{e.get('core_edges', 0) / n:>12.0f} {e.get('sleep_cycles', 0):>8d} {e.get('wake_count', 0):>5d} "
                     f"{lat:>16s} {str(fg):>12s}")
        e = R.get(f"C-E/{app}", {})
        if "mode_cycles_n" in e:
            L.append(f"   SAPMU modes (C/D/E): NORMAL {e['mode_cycles_n']}  WARNING {e['mode_cycles_w']}  "
                     f"CRITICAL {e['mode_cycles_c']} cycles, {e['transitions']} transitions")
        L.append("")
    for k, v in res["checks"].items():
        L.append(f"check {k}: {v}")
    s = R.get("SoC/sapmu_soc", {})
    L += ["", "== SoC integration (sapmu_soc_tb) ==",
          f"pass {s.get('pass')}  e-stop -> CRITICAL {s.get('estop_to_critical_cycles')} cycles, "
          f"-> relay open {s.get('estop_to_relay_cycles')} cycles",
          f"irq latency NORMAL (clk/4) avg {s.get('irq_latency_mode0_avg_x10', 0) / 10:.1f} max {s.get('irq_latency_mode0_max')}, "
          f"WARNING (clk/2) avg {s.get('irq_latency_mode1_avg_x10', 0) / 10:.1f} max {s.get('irq_latency_mode1_max')} cycles"]
    b = R.get("CPU/test_custom", {}).get("benchmark", {})
    if b:
        L += ["", "== custom instructions vs software (test_custom, cycles) =="]
        for k, v in b.items():
            L.append(f"{k} {v['name']:24s} software {v['software']:6d}  custom {v['custom']:5d}  x{v['speedup']}")
    for p in ("test_sec_strict", "test_pmp_dd", "test_sapmu"):
        L.append(f"{p}: {'PASS' if R.get('CPU/' + p, {}).get('pass') else 'FAIL'}")
    if "ppa" in res:
        L += ["", "== synthesis (scripts/sapmu_ppa.py, vectorless power) =="]
        for k, r in res["ppa"].items():
            L.append(f"{k:6s} {r['top']:8s} {r['source']:5s} SAPMU={str(r['sapmu']):5s} LUT {r['luts']:5d} FF {r['ffs']:5d} "
                     f"Fmax {r['fmax']:5.1f} MHz  power {r['power'] * 1000:4.0f} mW (dyn {r['dyn'] * 1000:4.0f})")
    text = "\n".join(L)
    open(os.path.join(outdir, "report.txt"), "w").write(text + "\n")
    print("\n" + text + f"\n\nsaved: {outdir}")


if __name__ == "__main__":
    main()
