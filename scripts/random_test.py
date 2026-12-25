#!/usr/bin/env python3
"""
random_test.py - RANDOM VERIFICATION of the CPU against the GOLDEN MODEL

For every seed:
  1. tools/rv_randgen.py  writes a random test program (.s)
  2. tools/rv32i_asm.py   assembles it (.mem)
  3. tools/rv32_iss.py    runs it on the golden model    -> expected commit log
  4. Vivado XSIM          runs it on the Verilog CPU     -> actual commit log
                          (cpu_top_tb +IMEM=... +LOG=...)
  5. the two logs are compared instruction by instruction: PC, instruction,
     register written + value, store address / data / byte strobes,
     every trap with its mcause and mtval.

  python scripts/random_test.py                  # 40 random programs
  python scripts/random_test.py --count 200 --items 400
  python scripts/random_test.py --seed 17        # one seed (prints the mismatch)
  python scripts/random_test.py --prog test_rv32i   # lock-step check of a directed program
  python scripts/random_test.py --lp 0 --cx 0 --ecc 0 --pmp 0   # baseline CPU (original RV32I + shadow stack)
"""

import argparse
import collections
import glob
import os
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
D = lambda *p: os.path.join(ROOT, *p)
sys.path.insert(0, D("tools"))
import rv32_iss  # noqa: E402

BUILD = os.environ.get("RV_RANDOM_BUILD") or (
    os.path.join(tempfile.gettempdir(), "rv_random") if os.name == "nt" and len(ROOT) > 60
    else D("build", "random"))
FWD = lambda p: p.replace("\\", "/")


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
        sys.exit("Vivado not found - set VIVADO_BIN")
    return sorted(hits)[-1]


VBIN = find_vivado_bin()
tool = lambda n: os.path.join(VBIN, n + (".bat" if os.name == "nt" else ""))


def run(cmd):
    p = subprocess.run(cmd, cwd=BUILD, capture_output=True, text=True)
    out = p.stdout + p.stderr
    if p.returncode != 0:
        print("\n".join(l for l in out.splitlines() if "ERROR" in l) or out[-3000:])
        sys.exit(f"failed: {os.path.basename(cmd[0])}")
    return out


LP = 1                 # build under test (set from --lp)
CX = 1                 # custom instructions (set from --cx)
ECC = 1                # SEC-DED ECC (set from --ecc)
PMP = 1                # memory protection (set from --pmp)
SAPMU = 1              # adaptive power / reliability manager present (set from --sapmu)
SNAP = lambda: f"rand_snap_lp{LP}_cx{CX}_ecc{ECC}_pmp{PMP}_sap{SAPMU}"


def build_rtl():
    srcs = sorted(glob.glob(D("design_codes", "cpu", "*.v"))) + [D("testbench_codes", "cpu", "cpu_top_tb.v")]
    run([tool("xvlog"), "-i", D("design_codes", "cpu"), "-i", D("testbench_codes", "common")] + srcs)
    # options through a file: the Windows .bat wrappers split arguments at '='
    with open(os.path.join(BUILD, "xelab_opts.txt"), "w") as f:
        f.write(f"cpu_top_tb -s {SNAP()} -timescale 1ns/1ps -generic_top LOW_POWER={LP} -generic_top CUSTOM_EXT={CX} -generic_top ECC={ECC} -generic_top PMP={PMP} -generic_top SAPMU={SAPMU}\n")
    run([tool("xelab"), "-f", "xelab_opts.txt"])


def run_rtl(mem, log, timeout):
    with open(os.path.join(BUILD, "xsim_opts.txt"), "w") as f:
        f.write(f"-testplusarg IMEM={FWD(mem)}\n-testplusarg LOG={FWD(log)}\n"
                f"-testplusarg TIMEOUT={timeout}\n-R\n")
    if os.path.exists(log):
        os.remove(log)
    run([tool("xsim"), SNAP(), "-f", "xsim_opts.txt"])
    return open(log).read().splitlines() if os.path.exists(log) else []


def tohost_index(lines):
    """the RTL log may contain one extra slot after the final TOHOST store"""
    for i, l in enumerate(lines):
        if " S 4000f000 " in l:
            return i
    return None


def compare(exp, act):
    """returns None if equal, else a description of the first difference"""
    e_end, a_end = tohost_index(exp), tohost_index(act)
    if a_end is not None:
        act = act[:a_end + 1]
    if e_end is not None:
        exp = exp[:e_end + 1]
    for i, (e, a) in enumerate(zip(exp, act)):
        if e != a:
            ctx = "\n".join(f"           {l}" for l in exp[max(0, i - 4):i])
            return (f"first difference at slot {i}:\n{ctx}\n"
                    f"  GOLDEN : {e}\n  RTL    : {a}")
    if len(exp) != len(act):
        return f"length differs: golden {len(exp)} slots, RTL {len(act)} slots"
    return None


def stats(lines):
    c = collections.Counter()
    for l in lines:
        f = l.split()
        if f[0] == "T":
            cause = int(f[2], 16)
            c["interrupts" if cause >> 31 else "exceptions"] += 1
            if cause == 24:
                c["shadow-stack traps"] += 1
        else:
            c["instructions"] += 1
            if " S " in l:
                c["stores"] += 1
    return c


def check_program(name, mem, timeout, verbose):
    cpu = rv32_iss.CPU(rv32_iss.load_mem(mem), low_power=bool(LP), custom=bool(CX), ecc=bool(ECC), pmp=bool(PMP),
                       sapmu=bool(SAPMU))
    done = cpu.run(timeout)
    exp = cpu.log
    act = run_rtl(mem, os.path.join(BUILD, f"{name}.rtl.log"), timeout)
    open(os.path.join(BUILD, f"{name}.iss.log"), "w").write("\n".join(exp) + "\n")
    diff = compare(exp, act) if done else "golden model did not finish"
    if diff is None and tohost_index(act) is None:
        diff = "RTL did not reach the end of the program"
    if diff and verbose:
        print(diff)
    return diff is None, stats(exp[:(tohost_index(exp) or len(exp)) + 1])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--count", type=int, default=40)
    ap.add_argument("--items", type=int, default=300)
    ap.add_argument("--seed", type=int, help="run only this seed")
    ap.add_argument("--first", type=int, default=1, help="first seed")
    ap.add_argument("--prog", help="directed program from programs/ instead of random ones")
    ap.add_argument("--timeout", type=int, default=200000)
    ap.add_argument("--lp", type=int, choices=[0, 1], default=1, help="LOW_POWER of the CPU under test")
    ap.add_argument("--cx", type=int, choices=[0, 1], default=1, help="CUSTOM_EXT of the CPU under test")
    ap.add_argument("--ecc", type=int, choices=[0, 1], default=1, help="ECC of the CPU under test")
    ap.add_argument("--pmp", type=int, choices=[0, 1], default=1, help="PMP of the CPU under test")
    ap.add_argument("--sapmu", type=int, choices=[0, 1], default=1, help="SAPMU present in the CPU under test")
    a = ap.parse_args()
    global LP, CX, ECC, PMP, SAPMU
    LP, CX, ECC, PMP, SAPMU = a.lp, a.cx, a.ecc, a.pmp, a.sapmu

    os.makedirs(BUILD, exist_ok=True)
    print(f"Vivado : {VBIN}\nBuild  : {BUILD}\nCPU    : LOW_POWER = {LP}, CUSTOM_EXT = {CX}, ECC = {ECC}, PMP = {PMP}, SAPMU = {SAPMU}")
    print("Compiling the CPU RTL + cpu_top_tb ...")
    t0 = time.time()
    build_rtl()

    if a.prog:
        src = D("programs", a.prog + ".s")
        mem = os.path.join(BUILD, a.prog + ".mem")
        subprocess.run([sys.executable, D("tools", "rv32i_asm.py"), src, "-o", mem],
                       check=True, stdout=subprocess.DEVNULL)
        ok, st = check_program(a.prog, mem, a.timeout, True)
        print(f"\n{a.prog}: {dict(st)}")
        print(f"RESULT : {'PASS' if ok else 'FAIL'}  (RTL == golden model, lock-step)")
        sys.exit(0 if ok else 1)

    seeds = [a.seed] if a.seed is not None else list(range(a.first, a.first + a.count))
    total = collections.Counter()
    fails = []
    print(f"Running {len(seeds)} random programs ({a.items} random items each)\n")
    print(f"  {'seed':>5}  {'result':6}  {'instr':>6}  {'exc':>4}  {'irq':>4}  {'sec':>4}  {'stores':>6}")
    for s in seeds:
        name = f"rand_{s}"
        src = os.path.join(BUILD, name + ".s")
        mem = os.path.join(BUILD, name + ".mem")
        subprocess.run([sys.executable, D("tools", "rv_randgen.py"), "--seed", str(s),
                        "-n", str(a.items), "-o", src], check=True)
        subprocess.run([sys.executable, D("tools", "rv32i_asm.py"), src, "-o", mem],
                       check=True, stdout=subprocess.DEVNULL)
        ok, st = check_program(name, mem, a.timeout, a.seed is not None or True)
        total += st
        total["programs"] += 1
        if not ok:
            fails.append(s)
        print(f"  {s:>5}  {'PASS' if ok else 'FAIL':6}  {st['instructions']:>6}  {st['exceptions']:>4}  "
              f"{st['interrupts']:>4}  {st['shadow-stack traps']:>4}  {st['stores']:>6}")

    print("\n================ RANDOM VERIFICATION SUMMARY ================")
    print(f"  CPU build           : LOW_POWER = {LP}, CUSTOM_EXT = {CX}, ECC = {ECC}, PMP = {PMP}, SAPMU = {SAPMU}")
    print(f"  programs            : {total['programs']}")
    print(f"  instructions checked: {total['instructions']}")
    print(f"  exceptions checked  : {total['exceptions']}  (of which shadow-stack: {total['shadow-stack traps']})")
    print(f"  interrupts checked  : {total['interrupts']}")
    print(f"  stores checked      : {total['stores']}")
    print(f"  mismatches          : {len(fails)}" + (f"  seeds {fails}" if fails else ""))
    print(f"  time                : {time.time() - t0:.0f} s")
    print("=============================================================")
    print(f"RESULT : {'PASS' if not fails else 'FAIL'}")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
