#!/usr/bin/env python3
"""
run_all.py - assemble all programs and run EVERY testbench of the SoC
             with Vivado XSIM (no GUI needed).

  python scripts/run_all.py                    # everything + summary
  python scripts/run_all.py --group soc        # cpu | peripherals | soc | golden
  python scripts/run_all.py --group golden     # CPU vs golden model (lock-step + random)
  python scripts/run_all.py --group sapmu      # SAPMU: unit, CPU, SoC and application tests
  python scripts/run_all.py --group strict     # strict shadow-stack overflow mode
  python scripts/run_all.py --group pmpdd      # PMP default-deny extension
  python scripts/run_all.py --tb uart_apb_tb   # one testbench
  python scripts/run_all.py --prog soc_demo    # one program on the SoC
  python scripts/run_all.py --prog test_rv32i --trace   # CPU-only program, traced
  python scripts/run_all.py --synth            # synthesis report of soc_top

Vivado is found automatically (or set VIVADO_BIN to its bin folder).
"""

import argparse
import glob
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
D = lambda *p: os.path.join(ROOT, *p)
PROGRAMS = D("programs")
ASM = D("tools", "rv32i_asm.py")
INCLUDES = [D("design_codes", "cpu"), D("design_codes", "peripherals"),
            D("testbench_codes", "peripherals"), D("testbench_codes", "app"), D("testbench_codes", "common")]

# Vivado's internal C compiler fails on long Windows paths -> short build dir
BUILD = os.environ.get("RV_BUILD") or (
    os.path.join(tempfile.gettempdir(), "soc_build") if os.name == "nt" and len(ROOT) > 60
    else D("build"))

CPU_PROGRAMS = ["test_rv32i", "test_security", "test_lowpower_cpu", "test_custom", "test_ecc", "test_pmp", "sensor_avg",
                "test_sapmu", "test_sec_strict", "test_pmp_dd", "test_wfi_isqrt"]
# programs also checked instruction-by-instruction against the golden model
# (test_lowpower_cpu uses the clock divider, which the golden model does not time;
#  test_sapmu enables the SAPMU policy, which the golden model does not model)
GOLDEN_PROGRAMS = ["test_rv32i", "test_security", "test_custom", "test_ecc", "test_pmp", "sensor_avg",
                   "test_sec_strict", "test_pmp_dd", "test_wfi_isqrt"]
SOC_PROGRAMS = ["attack_demo", "soc_demo", "hello_uart", "blink_gpio", "timer_isr"]
LIBRARY_FILES = ["soc_lib"]                                  # included, not run

# feature groups (--group sapmu / strict / pmpdd): jobs whose label contains one of these
FEATURE_GROUPS = {
    "sapmu":  ["adaptive_power_ctrl_tb", "(test_sapmu)", "sapmu_soc_tb", "timer_adapt_tb", "gpio_safe_tb",
               "app_motor_sapmu_tb", "app_bms_sapmu_tb", "(test_wfi_isqrt)", "isqrt_corner_tb",
               "SAPMU absent"],
    "strict": ["security_strict_tb", "(test_sec_strict)"],
    "pmpdd":  ["(test_pmp_dd)"],
}


def find_vivado_bin():
    env = os.environ.get("VIVADO_BIN")
    if env and os.path.isdir(env):
        return env
    hits = []
    for p in ["E:/VIVADO/*/Vivado/bin", "D:/Vivado/*/Vivado/bin", "C:/Xilinx/Vivado/*/bin", "D:/Xilinx/Vivado/*/bin",
              "C:/AMDDesignTools/*/Vivado/bin", "C:/Xilinx/*/Vivado/bin",
              "/tools/Xilinx/Vivado/*/bin", "/opt/Xilinx/Vivado/*/bin"]:
        hits += glob.glob(p)
    if not hits:
        sys.exit("Vivado not found - set VIVADO_BIN to the folder that contains xvlog")
    return sorted(hits)[-1]


VBIN = None


def tool(name):
    return os.path.join(VBIN, name + (".bat" if os.name == "nt" else ""))


def run(cmd):
    proc = subprocess.run(cmd, cwd=BUILD, capture_output=True, text=True)
    out = proc.stdout + proc.stderr
    if proc.returncode != 0:
        print("\n".join(l for l in out.splitlines() if "ERROR" in l) or out)
        sys.exit(f"command failed: {os.path.basename(cmd[0])}")
    return out


def assemble_all():
    for src in sorted(glob.glob(os.path.join(PROGRAMS, "*.s"))):
        name = os.path.basename(src)[:-2]
        if name in LIBRARY_FILES:
            continue
        mem = src[:-2] + ".mem"
        subprocess.run([sys.executable, ASM, src, "-o", mem], check=True, stdout=subprocess.DEVNULL)
        shutil.copy(mem, BUILD)


def compile_all():
    srcs = []
    for grp in ("cpu", "peripherals", "soc"):
        srcs += sorted(glob.glob(D("design_codes", grp, "*.v")))
    for grp in ("cpu", "peripherals", "soc", "app"):
        srcs += sorted(glob.glob(D("testbench_codes", grp, "*.v")))
    inc = []
    for i in INCLUDES:
        inc += ["-i", i]
    out = run([tool("xvlog")] + inc + srcs)
    for line in out.splitlines():
        if line.startswith("WARNING"):
            print("  " + line)


def simulate(top, plusargs=()):
    snap = top + "_snap"
    if not os.path.isdir(os.path.join(BUILD, "xsim.dir", snap)) or top not in elaborated:
        run([tool("xelab"), top, "-s", snap, "-timescale", "1ns/1ps"])
        elaborated.add(top)
    # plusargs go through a file: xsim.bat splits command-line arguments at '='
    with open(os.path.join(BUILD, "xsim_opts.txt"), "w") as f:
        f.write("\n".join([f"-testplusarg {p}" for p in plusargs] + ["-R"]) + "\n")
    out = run([tool("xsim"), snap, "-f", "xsim_opts.txt"])
    keep = [l for l in out.splitlines()
            if not re.match(r"^(INFO|#|\*{4}|Vivado|\s+\*\*|start_gui|source|Time resolution|"
                            r"run -all|quit|exit|Exiting|xsim%|\$finish called)", l)]
    return "\n".join(keep).strip("\n")


elaborated = set()


def synthesize():
    print("Running Vivado synthesis of soc_top (a few minutes) ...")
    out = run([tool("vivado"), "-mode", "batch", "-nojournal", "-nolog",
               "-source", D("scripts", "synth.tcl"), "-tclargs", BUILD.replace("\\", "/")])
    for line in out.splitlines():
        if re.search(r"^\| (Slice LUTs|  LUT as|Slice Registers|Block RAM Tile|DSPs)", line):
            print(line)
    m = re.search(r"WNS\(ns\).*?\n\s*-+.*?\n\s*(-?[\d.]+)", out)
    if m:
        wns = float(m.group(1))
        print(f"Worst slack @ 50 MHz: {wns:+.3f} ns -> estimated Fmax ~ {1000 / (20 - wns):.0f} MHz")


def main():
    global VBIN
    ap = argparse.ArgumentParser()
    ap.add_argument("--group", choices=["cpu", "peripherals", "soc", "golden", "app"] + list(FEATURE_GROUPS))
    ap.add_argument("--random", type=int, default=40, help="random programs in the golden group")
    ap.add_argument("--tb", help="run only this testbench")
    ap.add_argument("--prog", help="run only this program")
    ap.add_argument("--trace", action="store_true", help="instruction trace (cpu_top_tb)")
    ap.add_argument("--synth", action="store_true")
    ap.add_argument("--quiet", action="store_true", help="summary only")
    args = ap.parse_args()

    VBIN = find_vivado_bin()
    os.makedirs(BUILD, exist_ok=True)
    print(f"Vivado : {VBIN}\nBuild  : {BUILD}")
    assemble_all()
    if args.synth:
        synthesize()
        return
    print("Compiling CPU + peripherals + SoC + all testbenches ...")
    compile_all()

    jobs = []           # (group, testbench, plusargs, label)
    for grp in ("cpu", "peripherals"):
        for p in sorted(glob.glob(D("testbench_codes", grp, "*_tb.v"))):
            tb = os.path.basename(p)[:-2]
            if tb == "cpu_top_tb":
                for prog in CPU_PROGRAMS:
                    jobs.append((grp, tb, [f"IMEM={BUILD}/{prog}.mem".replace("\\", "/"), "TIMEOUT=200000"]
                                 + (["TRACE"] if args.trace else []), f"cpu_top_tb ({prog})"))
            else:
                jobs.append((grp, tb, [], tb))
    for prog in SOC_PROGRAMS:
        jobs.append(("soc", "soc_top_tb", [f"IMEM={BUILD}/{prog}.mem".replace("\\", "/")],
                     f"soc_top_tb ({prog})"))
    for tbp in sorted(glob.glob(D("testbench_codes", "soc", "*_tb.v"))):   # other SoC benches
        tb = os.path.basename(tbp)[:-2]
        if tb != "soc_top_tb":
            jobs.append(("soc", tb, [], tb))
    for tbp in sorted(glob.glob(D("testbench_codes", "app", "*_tb.v"))):
        tb = os.path.basename(tbp)[:-2]
        jobs.append(("app", tb, [], tb))

    feature = FEATURE_GROUPS.get(args.group)
    if feature:
        jobs = [j for j in jobs if any(k in j[3] for k in feature)]
    elif args.group:
        jobs = [j for j in jobs if j[0] == args.group]
    if args.tb:
        jobs = [j for j in jobs if j[1] == args.tb]
    if args.prog:
        jobs = [j for j in jobs if f"({args.prog})" in j[3]]
    golden = not args.tb and not args.prog and (args.group in (None, "golden") or feature is not None)
    if not jobs and not golden:
        sys.exit("nothing selected")

    results = []
    logdir = D("results", "tb_logs")              # copy of every testbench console log
    os.makedirs(logdir, exist_ok=True)
    for grp, tb, plus, label in jobs:
        src_log = os.path.join(BUILD, tb + "_console.log")
        if os.path.exists(src_log):
            os.remove(src_log)                    # never copy a stale log
        text = simulate(tb, plus)
        if os.path.exists(src_log):
            shutil.copy(src_log, os.path.join(logdir, re.sub(r"[^A-Za-z0-9_]+", "_", label).strip("_") + ".log"))
        ok = re.search(r"RESULT\s*:\s*PASS", text) is not None
        results.append((grp, label, ok))
        if not args.quiet or not ok:
            print(f"\n######## {label}\n{text}")

    # ---- golden reference model: lock-step on the directed programs + random programs
    if golden:
        rt = D("scripts", "random_test.py")
        for prog in GOLDEN_PROGRAMS:
            label = f"lock-step vs golden model ({prog})"
            if feature and not any(k in label for k in feature):
                continue
            out = subprocess.run([sys.executable, rt, "--prog", prog], capture_output=True, text=True).stdout
            ok = "RESULT : PASS" in out
            results.append(("golden", label, ok))
            if not args.quiet or not ok:
                print(f"\n######## {label}\n{out[out.find(prog + ':'):]}")
        # full CPU, baseline CPU (no LP / custom ISA / ECC / PMP) and the full CPU
        # built WITHOUT the SAPMU (proves the SAPMU = 1 build changes nothing)
        for name, lp, sap in (("full CPU", 1, 1), ("baseline CPU", 0, 1), ("full CPU, SAPMU absent", 1, 0)):
            label = f"random programs vs golden model ({args.random}, {name})"
            if feature and not any(k in label for k in feature):
                continue
            out = subprocess.run([sys.executable, rt, "--count", str(args.random), "--lp", str(lp), "--cx", str(lp),
                                  "--ecc", str(lp), "--pmp", str(lp), "--sapmu", str(sap)],
                                 capture_output=True, text=True).stdout
            ok = "RESULT : PASS" in out
            results.append(("golden", label, ok))
            if not args.quiet or not ok:
                print(f"\n######## {label}\n{out[out.find('================ RANDOM'):]}")

    print("\n===================== SUMMARY =====================")
    for grp, label, ok in results:
        print(f"  {'PASS' if ok else 'FAIL'}   [{grp:11s}] {label}")
    n_fail = sum(not ok for _, _, ok in results)
    print("===================================================")
    print(f"{len(results) - n_fail}/{len(results)} passed" + ("  -  ALL PASSED" if n_fail == 0 else ""))
    sys.exit(1 if n_fail else 0)


if __name__ == "__main__":
    main()
