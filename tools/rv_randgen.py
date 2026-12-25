#!/usr/bin/env python3
"""
rv_randgen.py - RANDOM TEST-PROGRAM GENERATOR for the RV32I CPU

Creates a random but always-terminating assembly program (for
tools/rv32i_asm.py) that exercises:
  * every RV32I ALU / immediate / shift instruction with random and corner values
  * LUI, AUIPC, loads and stores of every width to data memory (incl. sign cases)
  * loads / stores to the slow external bus device (wait states -> stalls)
  * forward branches of every type, counted loops, JAL / JALR jumps
  * function calls through ra (x1) and t0 (x5), nested calls
  * return-address ATTACKS (shadow stack: trap mode, monitor mode, disabled)
  * CSR instructions (all 6 forms, counters, read-only / unknown CSRs)
  * exceptions: ECALL, EBREAK, illegal instructions, misaligned load / store / jump
  * interrupts: software, external and timer (timer fires at random cycles)
  * direct and vectored trap mode
  * strict shadow-stack overflow mode (recursion at / beyond the capacity)
  * PMP default-deny for data accesses (project extension, mpmppol)
  * SAPMU registers with the adaptive policy disabled (mapctl.EN = 0)

The program ends by writing 1 to TOHOST of the cpu_top_tb test device.
The result is not self-checking: scripts/random_test.py runs it on the RTL
and on the golden model (tools/rv32_iss.py) and compares every instruction.

    python tools/rv_randgen.py --seed 7 -n 400 -o build/rand_7.s
"""

import argparse
import random

# register plan
GP, SP, TP = 3, 2, 4                  # DMEM data base, DMEM stack, test device
LOOP = 31                             # loop counter
REC = 28                              # recursion depth counter
H1, H2 = 29, 30                       # trap handler scratch
LINKS = (1, 5)
RESERVED = {0, GP, SP, TP, LOOP, REC, H1, H2, *LINKS}
FREE = [r for r in range(32) if r not in RESERVED]

R_OPS = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
I_OPS = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SH_OPS = ["slli", "srli", "srai"]
BR_OPS = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]
LOADS = {"lb": 1, "lh": 2, "lw": 4, "lbu": 1, "lhu": 2}
STORES = {"sb": 1, "sh": 2, "sw": 4}

CORNER = [0, 1, -1, 2, 0x7FFFFFFF, -0x80000000, 0x80000000, 0xFFFF, 0x8000, 0x7F, 0x80,
          0xFF, 0x55555555, 0xAAAAAAAA, 31, 32, 0x12345678]
CSR_READ = ["mstatus", "misa", "mie", "mip", "mscratch", "mepc", "mcause", "mtval", "mtvec",
            "mcycle", "minstret", "mcycleh", "minstreth", "cycle", "instret", "mhartid",
            "msecctl", "msecstat", "msecfaults", "msecexp", "msecgot"]
ILLEGAL_WORDS = [
    lambda r: 0x0000000B | (r.getrandbits(25) << 7),        # custom-0, random fields
    lambda r: 0x0000500B | (r.getrandbits(13) << 15) | (r.choice([5, 6, 7]) << 12) & 0x7000,  # undefined funct3
    lambda r: 0x0000000B | (r.choice([0x02, 0x20, 0x40]) << 25) | (r.getrandbits(3) << 12),  # bad funct7
    lambda r: 0x0000000B | (r.choice([0x02, 0x03, 0x20, 0x40, 0x7F]) << 25) | (r.choice([3, 4]) << 12)
              | (r.getrandbits(10) << 15),                    # min/max with a bad funct7
    lambda r: 0x00000033 | (0x01 << 25) | (r.getrandbits(13) << 7) & 0x01FFFF80,   # funct7 = 1 (M ext)
    lambda r: 0x00003003 | (r.getrandbits(5) << 15),         # load funct3 = 3
    lambda r: 0x00004023,                                    # store funct3 = 4
    lambda r: 0x00002063,                                    # branch funct3 = 2
    lambda r: 0x00001067,                                    # jalr funct3 = 1
    lambda r: 0x00004073,                                    # system funct3 = 4
    lambda r: 0x00200073,                                    # unknown system (uret)
    lambda r: 0x0000007F,                                    # unknown opcode
    lambda r: 0xFFFFFFFF,
    lambda r: 0x00000000,
    lambda r: 0x00001013 | (1 << 25),                        # slli with funct7 != 0
]


class Gen:
    def __init__(self, seed, n):
        self.r = random.Random(seed)
        self.n = n
        self.lines = []
        self.lab = 0
        self.subs = []                 # subroutine bodies, emitted at the end
        self.irq_enabled = False

    # ---------------------------------------------------------------- helpers
    def emit(self, s):
        self.lines.append("    " + s)

    def label(self, name):
        self.lines.append(f"{name}:")

    def new_label(self, p="L"):
        self.lab += 1
        return f"{p}{self.lab}"

    def reg(self):
        return f"x{self.r.choice(FREE)}"

    def src(self):
        # sources may also be the reserved / link registers (read only)
        return f"x{self.r.choice(FREE + [0, 1, 5, GP, LOOP])}"

    def value(self):
        r = self.r
        k = r.random()
        if k < 0.35:
            return r.choice(CORNER)
        if k < 0.6:
            return r.randint(-2048, 2047)
        return r.getrandbits(32)

    def imm12(self):
        return self.r.choice([0, 1, -1, 2047, -2048, self.r.randint(-2048, 2047),
                              self.r.randint(-16, 16)])

    # ---------------------------------------------------------------- simple instructions
    def alu(self):
        r = self.r
        k = r.random()
        if k < 0.35:
            self.emit(f"{r.choice(R_OPS)} {self.reg()}, {self.src()}, {self.src()}")
        elif k < 0.6:
            self.emit(f"{r.choice(I_OPS)} {self.reg()}, {self.src()}, {self.imm12()}")
        elif k < 0.75:
            self.emit(f"{r.choice(SH_OPS)} {self.reg()}, {self.src()}, {r.randint(0, 31)}")
        elif k < 0.83:
            self.emit(f"lui {self.reg()}, {r.getrandbits(20)}")
        elif k < 0.88:
            self.emit(f"auipc {self.reg()}, {r.getrandbits(20)}")
        elif k < 0.94:
            self.emit(f"li {self.reg()}, {self.value()}")
        elif k < 0.985:
            self.emit(r.choice(["nop", "fence", "fence.i", "wfi", f"add x0, {self.src()}, {self.src()}"]))
        else:
            self.emit(f".word {self.fuzz_word():#010x}    # fuzzed encoding")

    def mem(self):
        r = self.r
        if r.random() < 0.55:                                     # load
            op = r.choice(list(LOADS))
            off = r.randrange(0, 256 if r.random() < 0.85 else 2048, LOADS[op])
            self.emit(f"{op} {self.reg()}, {off}(gp)")
        else:
            op = r.choice(list(STORES))
            off = r.randrange(0, 256 if r.random() < 0.85 else 2048, STORES[op])
            self.emit(f"{op} {self.src()}, {off}(gp)")

    def device(self):
        """access to the slow external bus device (stalls the CPU)"""
        r = self.r
        k = r.random()
        if k < 0.4:
            op = r.choice(list(LOADS))
            off = r.choice([0x10, 0x10, 0x08, 0x14, 0x0C, 0x00]) + r.choice([0, 0, LOADS[op] if LOADS[op] < 4 else 0])
            self.emit(f"{op} {self.reg()}, {off}(tp)")
        elif k < 0.75:
            op = r.choice(list(STORES))
            off = 0x10 + r.randrange(0, 4, STORES[op])
            self.emit(f"{op} {self.src()}, {off}(tp)")
        else:
            self.interrupt_source()

    def interrupt_source(self):
        r = self.r
        t = self.reg()
        k = r.random()
        if k < 0.4:                                   # timer: fires a random number of cycles later
            near = r.random() < 0.5
            self.emit(f"li {t}, {r.randint(1, 10) if near else r.randint(1, 60)}")
            self.emit(f"sw {t}, 0x0C(tp)")
            if near:                                  # slow bus accesses while the timer fires
                if r.random() < 0.7:
                    self.emit("csrsi mstatus, 8")
                for _ in range(r.randint(1, 4)):
                    if r.random() < 0.5:
                        self.emit(f"lw {self.reg()}, 0x10(tp)")
                    else:
                        self.emit(f"sw {self.src()}, 0x10(tp)")
        elif k < 0.7:
            self.emit(f"li {t}, 1")
            self.emit(f"sw {t}, 0x14(tp)")            # software interrupt (MSIP)
        else:
            self.emit(f"li {t}, 1")
            self.emit(f"sw {t}, 0x08(tp)")            # external interrupt
        if self.r.random() < 0.3:
            self.exception()                          # interrupt wins over this exception

    def csr(self):
        r = self.r
        k = r.random()
        if k < 0.4:
            self.emit(f"csrr {self.reg()}, {r.choice(CSR_READ)}")
        elif k < 0.75:
            op = r.choice(["csrrw", "csrrs", "csrrc"])
            csr = r.choice(["mscratch", "mscratch", "mepc", "mtval", "mcause"])
            self.emit(f"{op} {r.choice([self.reg(), 'x0'])}, {csr}, {self.src()}")
            if csr != "mscratch":
                self.emit(f"csrr {self.reg()}, {csr}")     # read back (WARL bits)
        elif k < 0.85:
            op = r.choice(["csrrwi", "csrrsi", "csrrci"])
            self.emit(f"{op} {self.reg()}, mscratch, {r.randint(0, 31)}")
        elif k < 0.92:                                 # counter / misc writes
            self.emit(f"csrw {r.choice(['mcycle', 'minstret', 'mcycleh', 'minstreth', 'mtval', 'mcause', 'misa'])}, {self.src()}")
        else:                                          # illegal CSR accesses (trap)
            self.emit(r.choice([f"csrw mhartid, {self.src()}", f"csrrs {self.reg()}, 0x7FF, x0",
                                f"csrw cycle, {self.src()}", f"csrrsi {self.reg()}, msecstat, 1",
                                f"csrr {self.reg()}, 0x123"]))

    def custom(self):
        """custom instructions (illegal-instruction traps when CUSTOM_EXT = 0)"""
        r = self.r
        op = r.choice(["mac", "mac", "crc16", "isqrt", "min", "minu", "max", "maxu"])
        if op == "isqrt":
            self.emit(f"isqrt {self.reg()}, {self.src()}")
        else:
            self.emit(f"{op} {self.reg()}, {self.src()}, {self.src()}")

    def simple(self):
        k = self.r.random()
        if k < 0.5:
            self.alu()
        elif k < 0.75:
            self.mem()
        elif k < 0.85:
            self.csr()
        elif k < 0.92:
            self.custom()
        else:
            self.device()

    # ---------------------------------------------------------------- control flow / traps
    def branch(self):
        L = self.new_label()
        self.emit(f"{self.r.choice(BR_OPS)} {self.src()}, {self.src()}, {L}")
        for _ in range(self.r.randint(1, 4)):
            self.simple()
        self.label(L)

    def loop(self):
        L = self.new_label("loop")
        self.emit(f"li x{LOOP}, {self.r.randint(1, 6)}")
        self.label(L)
        for _ in range(self.r.randint(2, 6)):
            if self.r.random() < 0.2:
                self.branch()
            else:
                self.simple()
        self.emit(f"addi x{LOOP}, x{LOOP}, -1")
        self.emit(f"bnez x{LOOP}, {L}")

    def jump(self):
        r = self.r
        L = self.new_label("J")
        if r.random() < 0.5:
            self.emit(f"jal {self.reg()}, {L}")
        else:
            t = self.reg()
            self.emit(f"la {t}, {L}")
            self.emit(f"jalr {self.reg()}, 0({t})")
        for _ in range(r.randint(0, 2)):
            self.simple()                              # skipped
        self.label(L)

    def exception(self):
        r = self.r
        k = r.random()
        if k < 0.15:
            self.emit("ecall")
        elif k < 0.25:
            self.emit("ebreak")
        elif k < 0.4:
            self.emit(f".word {r.choice(ILLEGAL_WORDS)(r) & 0xFFFFFFFF:#010x}")
        elif k < 0.55:
            self.emit(f".word {self.fuzz_word():#010x}    # fuzzed encoding")
        elif k < 0.7:                                  # misaligned load
            op = r.choice(["lh", "lhu", "lw"])
            self.emit(f"{op} {self.reg()}, {r.choice([1, 3, 2045]) if op == 'lw' else r.choice([1, 3, 2047])}(gp)")
        elif k < 0.85:                                 # misaligned store
            op = r.choice(["sh", "sw"])
            self.emit(f"{op} {self.src()}, {r.choice([1, 3, 2047]) if op == 'sh' else r.choice([1, 2, 3])}(gp)")
        else:                                          # misaligned jump target (JALR +2)
            L = self.new_label("M")
            t = self.reg()
            self.emit(f"la {t}, {L}")
            self.emit(f"jalr {self.reg()}, 2({t})")
            self.label(L)

    def fuzz_word(self):
        """random funct7 / funct3 bits on opcodes whose execution is harmless:
        either a legal ALU op (writes a free register) or an illegal instruction"""
        r = self.r
        rd = r.choice(FREE)
        op = r.choice([0x33, 0x13, 0x13, 0x0F, 0x73])
        f3 = r.getrandbits(3)
        if op == 0x13:
            f3 = r.choice([1, 5])                       # shifts: funct7 must be checked
        if op == 0x73:
            f3 = r.choice([0, 4])                       # never a CSR access
        f7 = r.choice([0, 0x20, 1, 0x21, 0x40, r.getrandbits(7)])
        return (f7 << 25) | (r.getrandbits(10) << 15) | (f3 << 12) | (rd << 7) | op

    def fuzz(self):
        """a burst of fuzzed encodings: decoder legality checks"""
        for _ in range(self.r.randint(2, 4)):
            if self.r.random() < 0.7:
                self.emit(f".word {self.fuzz_word():#010x}    # fuzzed encoding")
            else:
                self.emit(f".word {self.r.choice(ILLEGAL_WORDS)(self.r) & 0xFFFFFFFF:#010x}")

    def call(self):
        """call a subroutine through ra or t0; some subroutines attack the return address"""
        r = self.r
        link = r.choice(["ra", "ra", "ra", "t0"])
        name = self.new_label("sub")
        kind = r.choices(["normal", "attack", "nested"], [0.6, 0.25, 0.15])[0]
        body = []
        for _ in range(r.randint(0, 3)):
            body.append(self.capture(self.alu))
        if kind == "nested" and link == "ra":
            inner = self.new_label("sub")
            self.subs.append([f"{inner}:"] + [self.capture(self.alu)] + ["    ret"])
            body += ["    addi sp, sp, -16", "    sw ra, 12(sp)", f"    jal ra, {inner}",
                     "    lw ra, 12(sp)", "    addi sp, sp, 16"]
        if kind == "attack":                           # "buffer overflow" changes the return address
            body.append(f"    addi {link}, {link}, 4")
        body.append("    ret" if link == "ra" else "    jr t0")
        self.subs.append([f"{name}:"] + body)
        mode = r.random() if kind == "attack" else 1.0
        if mode < 0.2:
            self.emit("csrwi msecctl, 1")              # monitor mode: count only
        elif mode < 0.3:
            self.emit("csrwi msecctl, 0")              # protection off
        self.emit(f"jal {link}, {name}")
        if kind == "attack":
            self.alu()                                 # skipped by the hijacked return
        if mode < 0.3:
            self.emit("csrwi msecctl, 3")

    def naked_return(self):
        """a return without a matching call: the shadow stack is empty -> violation"""
        L = self.new_label("N")
        link = self.r.choice(["ra", "t0"])
        self.emit(f"la {link}, {L}")
        self.emit("ret" if link == "ra" else "jr t0")
        self.alu()                                     # skipped
        self.label(L)

    def recursion(self):
        """recursive calls deeper than the 16-entry shadow stack (overflow / lost entries)"""
        self.emit(f"li x{REC}, {self.r.randint(3, 24)}")
        self.emit("jal ra, recurse")
        self.emit(f"csrr {self.reg()}, msecstat")

    def lowpower(self):
        """low-power CPU features (illegal-instruction traps on the baseline CPU)"""
        r = self.r
        k = r.random()
        if k < 0.25:                                   # (9) counter inhibit
            if r.random() < 0.6:
                self.emit(f"csrwi mcountinhibit, {r.choice([0, 1, 4, 5, 7])}")
            else:
                self.emit(f"csrw mcountinhibit, {self.src()}")
            self.emit(f"csrr {self.reg()}, mcycle")          # counting or frozen?
            self.emit(f"csrr {self.reg()}, minstret")
            self.emit(f"csrr {self.reg()}, mcycle")
        elif k < 0.45:                                 # (3)(4)(5)(6)(7)(8) gating on / off
            self.emit(f"{r.choice(['csrsi', 'csrci'])} mlpctl, {r.choice([2, 4, 6])}")
            self.emit(f"csrr {self.reg()}, mlpctl")          # read back
        elif k < 0.55:                                 # WFI with an interrupt already pending:
            t = self.reg()                             # must NOT sleep (MIE = 0)
            self.emit("csrci mstatus, 8")
            self.emit(f"li {t}, 1")
            self.emit(f"sw {t}, 0x14(tp)")             # software interrupt pending
            self.emit("csrsi mlpctl, 1")
            self.emit(f"li {t}, {r.randint(20, 60)}")
            self.emit(f"sw {t}, 0x0C(tp)")
            self.emit("wfi")
            self.emit("csrci mlpctl, 1")
            self.emit("sw zero, 0x14(tp)")
            self.emit(f"csrr {self.reg()}, mlpsleep")
        elif k < 0.75:                                 # (1) WFI sleep, woken by the timer
            t = self.reg()
            self.emit("csrsi mlpctl, 1")
            self.emit(f"li {t}, {r.randint(5, 80)}")
            self.emit(f"sw {t}, 0x0C(tp)")
            self.emit("wfi")
            self.emit("csrci mlpctl, 1")
        else:
            self.emit(f"csrr {self.reg()}, {r.choice(['mlpctl', 'mlpsleep', 'mlpwake', 'mlpgated', 'mcountinhibit'])}")

    def ecc(self):
        """SEC-DED: inject a 1- or 2-bit error into the next store, then use the
        word (load -> corrected or exception 26, partial store -> RMW) or overwrite it"""
        r = self.r
        k = r.random()
        if k < 0.75:
            off = r.randrange(0, 256, 4)
            self.emit(f"csrwi meccinj, {r.choice([1, 1, 2])}")
            self.emit(f"sw {self.src()}, {off}(gp)")
            follow = r.choice(["lw", "lb", "lhu", "sb", "sh", "sw", "none"])
            if follow in ("lw", "lb", "lhu"):
                self.emit(f"{follow} {self.reg()}, {off + (1 if follow == 'lb' else 0)}(gp)")
            elif follow in ("sb", "sh", "sw"):         # read-modify-write, then read back
                sub = {"sb": r.randint(0, 3), "sh": r.choice([0, 2]), "sw": 0}[follow]
                self.emit(f"{follow} {self.src()}, {off + sub}(gp)")
                self.emit(f"lw {self.reg()}, {off}(gp)")
        else:
            self.emit(f"csrr {self.reg()}, {r.choice(['mecccorr', 'meccunc', 'meccinj'])}")

    def pmp(self):
        """memory protection: accesses to the locked regions, unlocked entries,
        writes to locked entries (ignored)"""
        r = self.r
        k = r.random()
        if k < 0.25:                                   # read-only region: load ok, store faults
            op = r.choice(["lw", "lbu", "sw", "sb", "sh"])
            off = 0x200 + r.randrange(0, 256, 4)
            if op in ("lw", "lbu"):
                self.emit(f"{op} {self.reg()}, {off}(gp)")
            else:
                self.emit(f"{op} {self.src()}, {off}(gp)")
        elif k < 0.4:                                  # no-access device word
            if r.random() < 0.5:
                self.emit(f"lw {self.reg()}, 0x18(tp)")
            else:
                self.emit(f"sw {self.src()}, 0x18(tp)")
        elif k < 0.45:                                 # unlocked no-permission region over the
            t = self.reg()                             # data window: must NOT affect M-mode
            self.emit(f"li {t}, 0x0800001F")
            self.emit(f"csrw pmpaddr2, {t}")
            self.emit(f"li {t}, 0x00189099")
            self.emit(f"csrw pmpcfg0, {t}")
            self.emit(f"lw {self.reg()}, {r.randrange(0, 256, 4)}(gp)")
            self.emit(f"sw {self.src()}, {r.randrange(0, 256, 4)}(gp)")
        elif k < 0.6:                                  # unlocked entries 2 / 3 (no effect on M-mode)
            v = r.getrandbits(32) & 0x7F7FFFFF          # L bits of entries 2 and 3 cleared
            t = self.reg()
            self.emit(f"li {t}, {v}")
            self.emit(f"csrw pmpcfg0, {t}")
            self.emit(f"csrr {self.reg()}, pmpcfg0")
        elif k < 0.85:
            t = self.reg()
            self.emit(f"li {t}, {self.value()}")
            self.emit(f"csrw pmpaddr{r.choice([0, 1, 2, 3])}, {t}")   # 0 / 1 locked: ignored
            self.emit(f"csrr {self.reg()}, pmpaddr{r.choice([0, 1, 2, 3])}")
        else:
            self.emit(f"csrr {self.reg()}, {r.choice(['pmpcfg0', 'pmpaddr0', 'pmpaddr1', 'pmpaddr2', 'pmpaddr3'])}")

    def irq_priority(self):
        """several interrupts pending at once (MIE = 0), then enabled:
        the trap order must be external (11) > software (3) > timer (7)"""
        r = self.r
        t = self.reg()
        self.emit("csrci mstatus, 8")
        self.emit(f"li {t}, 1")
        srcs = r.sample([0x08, 0x14, 0x0C], r.randint(2, 3))
        for off in srcs:
            self.emit(f"sw {t}, {off:#x}(tp)")            # (0x0C = timer fires next cycle)
        self.emit("nop")
        self.emit("csrsi mstatus, 8")                   # handler clears all sources
        if r.random() < 0.5:                            # interrupt lands on the FIRST cycle
            self.emit(f"isqrt {self.reg()}, {self.src()}")   # of a multi-cycle instruction
        self.emit(f"csrr {self.reg()}, mstatus")        # MIE / MPIE after the MRETs

    def strict(self):
        """strict shadow-stack overflow mode: recursion around / beyond the 16-entry
        capacity; an overflow traps precisely and the handler drops to compatible mode"""
        r = self.r
        self.emit(f"csrsi msecctl, 8")                        # strict on
        if r.random() < 0.25:
            self.emit("csrci msecctl, 2")                     # monitor mode: count only
        self.emit(f"li x{REC}, {r.choice([r.randint(3, 15), 16, 17, r.randint(18, 24)])}")
        self.emit("jal ra, recurse")
        self.emit(f"csrr {self.reg()}, msecstat")
        self.emit(f"csrr {self.reg()}, msecfaults")
        self.emit("csrsi msecctl, 2")                         # trap mode again
        if r.random() < 0.6:
            self.emit("csrci msecctl, 8")                     # back to compatible mode

    def pmp_dd(self):
        """project PMP extension: default-deny for data accesses that match no entry
        (interrupts off: the interrupt handler itself would be denied)"""
        r = self.r
        self.emit("csrci mstatus, 8")
        self.emit("csrsi mpmppol, 1")                         # DENY_DATA
        for _ in range(r.randint(1, 4)):
            k = r.random()
            if k < 0.35:
                self.emit(f"lw {self.reg()}, {r.randrange(0, 256, 4)}(gp)")
            elif k < 0.55:
                self.emit(f"sw {self.src()}, {r.randrange(0, 256, 4)}(gp)")
            elif k < 0.7:
                self.emit(f"lw {self.reg()}, {0x200 + r.randrange(0, 256, 4)}(gp)")   # locked R region
            elif k < 0.85:
                self.emit(f"lw {self.reg()}, 0x10(tp)")       # device, no entry
            else:
                self.emit(f"sw {self.src()}, 0x10(tp)")
        self.emit(f"csrr {self.reg()}, mpmppol")
        self.emit("csrci mpmppol, 1")

    def sapmu(self):
        """SAPMU registers with the policy disabled (EN = 0): WARL masks, risk clamp,
        status / counters constant (illegal-instruction traps without SAPMU)"""
        r = self.r
        t = self.reg()
        k = r.random()
        if k < 0.3:
            self.emit(f"li {t}, {self.value()}")
            self.emit(f"csrw {r.choice(['mapcfg', 'mapnper', 'mapwper', 'mapack'])}, {t}")
        elif k < 0.5:
            self.emit(f"li {t}, {r.getrandbits(32) & ~3}")    # EN = LOCK = 0, random RISK
            self.emit(f"csrw mapctl, {t}")
        elif k < 0.6:
            self.emit(f"csrrci {self.reg()}, mapctl, {r.choice([4, 8, 12])}")
        else:
            self.emit(f"csrr {self.reg()}, {r.choice(['mapctl', 'mapcfg', 'mapnper', 'mapwper', 'mapack', 'mapstat', 'mapcycn', 'mapcycw', 'mapcycc', 'maptrans'])}")
        if r.random() < 0.3:
            self.emit(f"csrr {self.reg()}, {r.choice(['mapctl', 'mapcfg', 'mapstat'])}")

    def irq_control(self):
        if self.r.random() < 0.6:
            self.emit("csrsi mstatus, 8")              # global interrupt enable
        else:
            self.emit("csrci mstatus, 8")

    def capture(self, fn):
        saved = self.lines
        self.lines = []
        fn()
        out = "\n".join(self.lines)
        self.lines = saved
        return out

    # ---------------------------------------------------------------- program
    def program(self, seed):
        r = self.r
        vectored = r.random() < 0.4
        out = [f"# random test program, seed {seed}  (tools/rv_randgen.py)",
               "    j start",
               "",
               "# ---- vector table (vectored mode) / trap entry (direct mode) ----",
               "vectors:"]
        out += ["    j trap_handler"] * 16
        out += [
            "trap_handler:",
            f"    csrr x{H1}, mtval                # (logged: checks mtval / mepc registers)",
            f"    csrr x{H1}, mepc",
            f"    csrr x{H2}, mcause",
            f"    bltz x{H2}, irq_handler",
            f"    li x{H1}, 24",
            f"    beq x{H2}, x{H1}, sec_handler",
            f"    csrr x{H1}, mepc                 # exception: skip the instruction",
            f"    addi x{H1}, x{H1}, 4",
            f"    csrw mepc, x{H1}",
            "    mret",
            "sec_handler:                         # shadow-stack violation: continue at the target",
            f"    csrr x{H1}, msecstat",
            f"    srli x{H1}, x{H1}, 10",
            f"    andi x{H1}, x{H1}, 1",
            f"    bnez x{H1}, sec_ovf",
            f"    csrr x{H1}, mtval",
            f"    csrw mepc, x{H1}",
            "    mret",
            "sec_ovf:                             # strict overflow: compatible mode, retry the call",
            "    csrci msecctl, 8",
            "    mret",
            "irq_handler:                         # clear all interrupt sources",
            "    sw zero, 0x14(tp)",
            "    sw zero, 0x08(tp)",
            "    sw zero, 0x0C(tp)",
            "    mret",
            "",
            "start:",
            "    li gp, 0x20000000",
            "    li sp, 0x20000F00",
            "    li tp, 0x4000F000",
            f"    la x{H1}, vectors",
        ]
        if vectored:
            out.append(f"    ori x{H1}, x{H1}, 1")
        out += [f"    csrw mtvec, x{H1}",
                "    li t1, 0x888",
                "    csrw mie, t1",
                # memory protection: lock entry 0 = read-only 256 bytes at gp+0x200
                # (NAPOT), entry 1 = no access to the device word tp+0x18 (NA4).
                # (illegal-instruction traps on a CPU without PMP)
                "    li t1, 0x0800009F",
                "    csrw pmpaddr0, t1",
                "    li t1, 0x10003C06",
                "    csrw pmpaddr1, t1",
                "    li t1, 0x9099",
                "    csrw pmpcfg0, t1"]
        if r.random() < 0.5:        # unlocked no-permission entry 2 over the data window:
            out += ["    li t1, 0x0800001F",         # must have no effect on M-mode
                    "    csrw pmpaddr2, t1",
                    "    li t1, 0x00189099",
                    "    csrw pmpcfg0, t1"]
        for reg in FREE:
            out.append(f"    li x{reg}, {self.value()}")
        for off in range(0, 256, 4):                  # random data in the load / store window
            out.append(f"    sw x{r.choice(FREE)}, {off}(gp)")
        self.lines = []
        steps = [(self.simple, 50), (self.branch, 9), (self.loop, 3), (self.jump, 3),
                 (self.exception, 5), (self.call, 5), (self.irq_control, 3),
                 (self.naked_return, 1), (self.recursion, 1), (self.lowpower, 3),
                 (self.ecc, 2), (self.pmp, 2), (self.fuzz, 2),
                 (self.irq_priority, 1), (self.strict, 1), (self.pmp_dd, 1), (self.sapmu, 1)]
        fns = [f for f, _ in steps]
        weights = [w for _, w in steps]
        for _ in range(self.n):
            r.choices(fns, weights)[0]()
        body = self.lines
        out += body
        out += ["",
                "# ---- end of test ----",
                "    csrci mstatus, 8",
                f"    li x{H1}, 1",
                f"    sw x{H1}, 0(tp)              # TOHOST = 1",
                "end_loop:",
                "    j end_loop",
                "",
                "# ---- subroutines ----"]
        out += ["recurse:",
                "    addi sp, sp, -16",
                "    sw ra, 12(sp)",
                f"    addi x{REC}, x{REC}, -1",
                f"    beqz x{REC}, recurse_end",
                "    jal ra, recurse",
                "recurse_end:",
                "    lw ra, 12(sp)",
                "    addi sp, sp, 16",
                "    ret"]
        for s in self.subs:
            out += s
        return "\n".join(out) + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("-n", type=int, default=300, help="number of random items")
    ap.add_argument("-o", "--out", required=True)
    a = ap.parse_args()
    open(a.out, "w").write(Gen(a.seed, a.n).program(a.seed))


if __name__ == "__main__":
    main()
