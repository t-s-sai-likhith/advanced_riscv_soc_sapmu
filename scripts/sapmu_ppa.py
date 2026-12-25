#!/usr/bin/env python3
"""
sapmu_ppa.py - area / timing / power of the SAPMU project versus the ORIGINAL
               project, with exactly the synthesis settings of scripts/ppa.py
               (Artix-7 xc7a35tcpg236-1, out-of-context, 10 ns clock,
               report_utilization / report_timing_summary / report_power)

  A   original RTL (the unmodified project folder), all five features on
  B   enhanced RTL, all five features, SAPMU = 0  (SAPMU not built)
  C   enhanced RTL, all five features, SAPMU = 1  (SAPMU built; C/D/E/F/G of
      the evaluation are run-time modes of this same hardware)
  A0  original RTL, base RV32I (all features 0)
  B0  enhanced RTL, base RV32I (all features 0, SAPMU 0)
  and the same A / B / C comparison for the whole SoC (soc_top, which also
  contains the timer ADAPT and GPIO SAFE additions)

  python scripts/sapmu_ppa.py                       # original = ../advanced_riscv_soc
  python scripts/sapmu_ppa.py --orig D:/path/to/original_project
  python scripts/sapmu_ppa.py --only C,B

Power is Vivado's VECTORLESS estimate (default switching activity, no
simulation data): it is NOT a measurement and does not see the run-time
clock gating / sleep behaviour. Output: results/sapmu_eval/ppa.json + .txt
"""

import argparse
import json
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ppa  # noqa: E402  (same Vivado lookup, report parsing and PERIOD)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(tempfile.gettempdir(), "rv_sapmu_ppa")
FWD = lambda p: p.replace("\\", "/")

#          name  source  top       SEC LP CX ECC PMP SAPMU
CONFIGS = [("A0", "orig", "cpu_top", 0, 0, 0, 0, 0, None),
           ("B0", "enh",  "cpu_top", 0, 0, 0, 0, 0, 0),
           ("A",  "orig", "cpu_top", 1, 1, 1, 1, 1, None),
           ("B",  "enh",  "cpu_top", 1, 1, 1, 1, 1, 0),
           ("C",  "enh",  "cpu_top", 1, 1, 1, 1, 1, 1),
           ("SoC-A", "orig", "soc_top", 1, 1, 1, 1, 1, None),
           ("SoC-B", "enh",  "soc_top", 1, 1, 1, 1, 1, 0),
           ("SoC-C", "enh",  "soc_top", 1, 1, 1, 1, 1, 1)]


def synth(cfg, root, wd):
    name, _, top, sec, lp, cx, ecc, pmp, sap = cfg
    root = FWD(root)
    if top == "cpu_top":
        files = "[glob $root/design_codes/cpu/*.v]"
        incs = "$root/design_codes/cpu"
    else:
        files = "[glob $root/design_codes/cpu/*.v $root/design_codes/peripherals/*.v $root/design_codes/soc/*.v]"
        incs = "$root/design_codes/cpu $root/design_codes/peripherals"
    gens = f"-generic SECURITY={sec} -generic LOW_POWER={lp} -generic CUSTOM_EXT={cx} -generic ECC={ecc} -generic PMP={pmp}"
    if sap is not None:
        gens += f" -generic SAPMU={sap}"
    tcl = f"""
set root {root}
read_verilog {files}
set_property include_dirs [list {incs}] [current_fileset]
synth_design -top {top} -part xc7a35tcpg236-1 -mode out_of_context -flatten_hierarchy none \\
    -generic IMEM_FILE=$root/programs/test_rv32i.mem {gens}
create_clock -name clk -period {ppa.PERIOD:.3f} [get_ports clk]
report_utilization    -file util.rpt
report_utilization    -hierarchical -file util_hier.rpt
report_timing_summary -file timing.rpt
report_power          -file power.rpt
"""
    open(os.path.join(wd, "synth.tcl"), "w").write(tcl)
    p = ppa.subprocess.run([ppa.vivado, "-mode", "batch", "-nojournal", "-nolog", "-source", "synth.tcl"],
                           cwd=wd, capture_output=True, text=True)
    if p.returncode != 0:
        print("\n".join(l for l in (p.stdout + p.stderr).splitlines() if "ERROR" in l)[-3000:])
        sys.exit(f"synthesis failed for {name}")


def sapmu_share(wd):
    """LUT / FF of the adaptive_power_ctrl instance from the hierarchical report"""
    try:
        for line in open(os.path.join(wd, "util_hier.rpt")):
            if "sapmu_inst" in line:
                f = [x.strip() for x in line.split("|")]
                return int(f[3]), int(f[7])        # Total LUTs, FFs columns
    except (OSError, ValueError, IndexError):
        pass
    return None, None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--orig", default=os.path.join(os.path.dirname(ROOT), "advanced_riscv_soc"),
                    help="root of the ORIGINAL (unmodified) project")
    ap.add_argument("--only", help="comma-separated config names")
    a = ap.parse_args()
    if not os.path.isdir(os.path.join(a.orig, "design_codes")):
        sys.exit(f"original project not found at {a.orig} (use --orig)")
    cfgs = [c for c in CONFIGS if not a.only or c[0] in a.only.split(",")]
    print(f"Vivado   : {ppa.VBIN}\noriginal : {a.orig}\nenhanced : {ROOT}\nwork     : {OUT}\n")
    res = {}
    for c in cfgs:
        wd = os.path.join(OUT, c[0])
        os.makedirs(wd, exist_ok=True)
        print(f"[{c[0]}] {c[2]} from the {'ORIGINAL' if c[1] == 'orig' else 'enhanced'} RTL "
              f"(SEC/LP/CX/ECC/PMP = {c[3]}{c[4]}{c[5]}{c[6]}{c[7]}, SAPMU = {c[8]}) ...", flush=True)
        synth(c, a.orig if c[1] == "orig" else ROOT, wd)
        r = ppa.collect(wd)
        r["sapmu_luts"], r["sapmu_ffs"] = sapmu_share(wd)
        r.update(source=c[1], top=c[2], sapmu=c[8])
        res[c[0]] = r
        print(f"     LUT {r['luts']}  FF {r['ffs']}  WNS {r['wns']:+.3f} ns  Fmax {r['fmax']:.1f} MHz  "
              f"power {r['power']*1000:.0f} mW (dyn {r['dyn']*1000:.0f})", flush=True)

    outdir = os.path.join(ROOT, "results", "sapmu_eval")
    os.makedirs(outdir, exist_ok=True)
    old = {}
    jp = os.path.join(outdir, "ppa.json")
    if a.only and os.path.exists(jp):
        old = json.load(open(jp))
    old.update(res)
    json.dump(old, open(jp, "w"), indent=2)
    lines = ["config  top      source  SAPMU    LUT     FF   WNS(ns)  Fmax(MHz)  power(mW)  dyn(mW)  SAPMU LUT/FF",
             "-" * 100]
    for k in [c[0] for c in CONFIGS if c[0] in old]:
        r = old[k]
        sh = f"{r['sapmu_luts']}/{r['sapmu_ffs']}" if r.get("sapmu_luts") is not None else "-"
        lines.append(f"{k:7s} {r['top']:8s} {r['source']:7s} {str(r['sapmu']):6s} {r['luts']:6d} {r['ffs']:6d} "
                     f"{r['wns']:+8.3f} {r['fmax']:10.1f} {r['power']*1000:10.0f} {r['dyn']*1000:8.0f}  {sh}")
    lines += ["", "Artix-7 xc7a35tcpg236-1, out-of-context synthesis, 10 ns clock, Fmax = 1 / (T - WNS).",
              "power = Vivado vectorless estimate (default activity), NOT a measurement."]
    text = "\n".join(lines)
    open(os.path.join(outdir, "ppa_summary.txt"), "w").write(text + "\n")
    print("\n" + text + f"\n\nsaved: {outdir}")


if __name__ == "__main__":
    main()
