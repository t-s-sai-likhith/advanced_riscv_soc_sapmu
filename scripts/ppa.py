#!/usr/bin/env python3
"""
ppa.py  -  Power / Performance / Area of the CPU, feature by feature

Synthesizes cpu_top (Artix-7 xc7a35t, out-of-context) in a cumulative ladder of
configurations and reports, for each:
   * area      : LUTs and flip-flops (report_utilization)
   * frequency : max clock = 1 / (T - WNS) at a 10 ns target (report_timing)
   * power     : total on-chip power, vectorless estimate (report_power)

   base -> +security -> +low power -> +custom ISA -> +ECC -> +memory protection

Writes build/ppa/ppa_summary.txt and a per-config report folder.

   python scripts/ppa.py                 # all configs (several minutes each)
   python scripts/ppa.py --only base,full
"""

import argparse
import glob
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
D = lambda *p: os.path.join(ROOT, *p).replace("\\", "/")
OUT = os.path.join(tempfile.gettempdir(), "rv_ppa").replace("\\", "/")
PERIOD = 10.0                                   # ns (100 MHz target)

# cumulative feature ladder: (name, SECURITY, LOW_POWER, CUSTOM_EXT, ECC, PMP)
CONFIGS = [
    ("base",        0, 0, 0, 0, 0),
    ("+security",   1, 0, 0, 0, 0),
    ("+lowpower",   1, 1, 0, 0, 0),
    ("+custom",     1, 1, 1, 0, 0),
    ("+ecc",        1, 1, 1, 1, 0),
    ("+pmp(full)",  1, 1, 1, 1, 1),
]


def find_vivado_bin():
    env = os.environ.get("VIVADO_BIN")
    if env and os.path.isdir(env):
        return env
    hits = []
    for p in ["E:/VIVADO/*/Vivado/bin", "D:/Vivado/*/Vivado/bin", "C:/Xilinx/Vivado/*/bin", "D:/Xilinx/Vivado/*/bin",
              "C:/AMDDesignTools/*/Vivado/bin", "/tools/Xilinx/Vivado/*/bin", "/opt/Xilinx/Vivado/*/bin"]:
        hits += glob.glob(p)
    if not hits:
        sys.exit("Vivado not found - set VIVADO_BIN")
    return sorted(hits)[-1]


VBIN = find_vivado_bin()
vivado = os.path.join(VBIN, "vivado" + (".bat" if os.name == "nt" else ""))


def synth(name, sec, lp, cx, ecc, pmp, wd):
    tcl = f"""
set root {D()}
read_verilog [glob $root/design_codes/cpu/*.v]
set_property include_dirs [list $root/design_codes/cpu] [current_fileset]
synth_design -top cpu_top -part xc7a35tcpg236-1 -mode out_of_context -flatten_hierarchy none \\
    -generic IMEM_FILE=$root/programs/test_rv32i.mem \\
    -generic SECURITY={sec} -generic LOW_POWER={lp} -generic CUSTOM_EXT={cx} \\
    -generic ECC={ecc} -generic PMP={pmp}
create_clock -name clk -period {PERIOD:.3f} [get_ports clk]
report_utilization    -file util.rpt
report_timing_summary -file timing.rpt
report_power          -file power.rpt
"""
    open(os.path.join(wd, "synth.tcl"), "w").write(tcl)
    p = subprocess.run([vivado, "-mode", "batch", "-nojournal", "-nolog", "-source", "synth.tcl"],
                       cwd=wd, capture_output=True, text=True)
    if p.returncode != 0:
        print("\n".join(l for l in (p.stdout + p.stderr).splitlines() if "ERROR" in l)[-3000:])
        sys.exit(f"synthesis failed for {name}")


def num(pat, text, grp=1, default=0.0, flt=True):
    m = re.search(pat, text)
    if not m:
        return default
    v = m.group(grp).replace("<", "").strip()
    return float(v) if flt else int(v)


def collect(wd):
    util = open(os.path.join(wd, "util.rpt")).read()
    timing = open(os.path.join(wd, "timing.rpt")).read()
    power = open(os.path.join(wd, "power.rpt")).read()
    luts = int(num(r"\|\s*Slice LUTs\*?\s*\|\s*(\d+)", util, flt=False) or
               num(r"\|\s*CLB LUTs\*?\s*\|\s*(\d+)", util, flt=False))
    ffs = int(num(r"\|\s*Slice Registers\s*\|\s*(\d+)", util, flt=False) or
              num(r"\|\s*CLB Registers\s*\|\s*(\d+)", util, flt=False))
    # header line "WNS(ns) TNS(ns) ...", then a dashes line, then the data row
    wns = num(r"WNS\(ns\)[^\n]*\n[^\n]*-+[^\n]*\n\s*(-?[\d.]+)", timing, default=None)
    if wns is None:
        wns = num(r"Worst Negative Slack.*?:\s*(-?[\d.]+)", timing)
    fmax = 1000.0 / (PERIOD - wns) if (PERIOD - wns) > 0 else 0.0
    total = num(r"Total On-Chip Power \(W\)\s*\|\s*([\d.]+)", power)
    dyn = num(r"Dynamic \(W\)\s*\|\s*([\d.]+)", power)
    return dict(luts=luts, ffs=ffs, wns=wns, fmax=fmax, power=total, dyn=dyn)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", help="comma-separated config names")
    a = ap.parse_args()
    os.makedirs(OUT, exist_ok=True)
    cfgs = CONFIGS
    if a.only:
        want = set(a.only.split(","))
        cfgs = [c for c in CONFIGS if c[0] in want]
    print(f"Vivado : {VBIN}\nOutput : {OUT}\n")

    res = {}
    for (name, sec, lp, cx, ecc, pmp) in cfgs:
        wd = os.path.join(OUT, name.strip("+()").replace("(", "_"))
        os.makedirs(wd, exist_ok=True)
        print(f"[{name}] synthesizing (SEC={sec} LP={lp} CX={cx} ECC={ecc} PMP={pmp}) ...")
        synth(name, sec, lp, cx, ecc, pmp, wd)
        res[name] = collect(wd)
        r = res[name]
        print(f"   LUT {r['luts']}  FF {r['ffs']}  Fmax {r['fmax']:.0f} MHz  "
              f"power {r['power']*1000:.0f} mW (dyn {r['dyn']*1000:.0f})")

    names = [c[0] for c in cfgs]
    base = res[names[0]]
    lines = [
        "=================================================================================",
        " RISC-V CPU  -  PPA by feature  (Artix-7 xc7a35t, OOC, 100 MHz target)",
        "=================================================================================",
        f" {'configuration':16s} {'LUT':>6s} {'FF':>6s} {'Fmax(MHz)':>10s} {'power(mW)':>10s} {'dLUT':>6s} {'dFF':>6s}",
        "---------------------------------------------------------------------------------",
    ]
    prev = None
    for n in names:
        r = res[n]
        dl = f"{r['luts']-prev['luts']:+d}" if prev else "-"
        df = f"{r['ffs']-prev['ffs']:+d}" if prev else "-"
        lines.append(f" {n:16s} {r['luts']:>6d} {r['ffs']:>6d} {r['fmax']:>10.0f} "
                     f"{r['power']*1000:>10.0f} {dl:>6s} {df:>6s}")
        prev = r
    full = res[names[-1]]
    lines += [
        "---------------------------------------------------------------------------------",
        f" all five features add {full['luts']-base['luts']:+d} LUT ({100.0*(full['luts']-base['luts'])/base['luts']:+.0f} %) "
        f"and {full['ffs']-base['ffs']:+d} FF ({100.0*(full['ffs']-base['ffs'])/base['ffs']:+.0f} %) over the base RV32I core",
        f" Fmax: base {base['fmax']:.0f} MHz -> full {full['fmax']:.0f} MHz",
        "=================================================================================",
        " (power is a vectorless estimate; the switching-activity savings of the low-power",
        "  CPU are measured separately in cpu_power_tb and the IIoT/BMS applications)",
    ]
    text = "\n".join(lines)
    print("\n" + text)
    outdir = D("build", "ppa")
    os.makedirs(outdir, exist_ok=True)
    open(os.path.join(outdir, "ppa_summary.txt"), "w").write(text + "\n")
    print(f"\nsaved: {outdir}/ppa_summary.txt")


if __name__ == "__main__":
    main()
