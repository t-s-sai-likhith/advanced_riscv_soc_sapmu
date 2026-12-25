#!/usr/bin/env python3
"""
rv32_iss.py - GOLDEN REFERENCE MODEL (instruction-set simulator) of our CPU

A cycle-counting, instruction-accurate Python model of the Verilog CPU:
  * RV32I + Zicsr, machine-mode traps and interrupts (exact same priorities,
    mcause / mtval / mepc values, CSR side effects as the RTL)
  * security unit: hardware shadow stack (CSRs 0x7C0, 0xFC0-0xFC3, cause 24)
  * low-power CPU: mlpctl / mcountinhibit / sleep counters, WFI sleep timing
  * custom instructions: mac, crc16, isqrt (17 cycles), min(u), max(u)
  * memory map of cpu_top: IMEM 0x0000_0000, DMEM 0x2000_0000, everything else
    goes to the external bus. The bus device is the "test device" of
    testbench_codes/cpu/cpu_top_tb.v (TOHOST, CONSOLE, IRQ_EXT, SCRATCH, MSIP)
    with the same number of wait states.

It writes a COMMIT LOG with one line per instruction slot, in the same
format the Verilog testbench writes with +LOG=<file>:

    I <pc> <instr> [x<rd>=<value>] [S <addr> <wdata> <wstrb>]   retired
    T <pc> <cause> <tval>                                         trap taken

scripts/random_test.py compares the two logs line by line.

    python tools/rv32_iss.py program.mem [-o log.txt] [--max N]
"""

import argparse
import sys

M32 = 0xFFFFFFFF
M64 = (1 << 64) - 1


def sx(v, bits):
    """sign-extend a 'bits'-wide value to Python int"""
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


def s32(v):
    return sx(v, 32)


# CSR addresses (cpu_parameters.vh)
MSTATUS, MISA, MIE, MTVEC, MSCRATCH, MEPC, MCAUSE, MTVAL, MIP = \
    0x300, 0x301, 0x304, 0x305, 0x340, 0x341, 0x342, 0x343, 0x344
MCYCLE, MINSTRET, MCYCLEH, MINSTRETH = 0xB00, 0xB02, 0xB80, 0xB82
CYCLE, INSTRET, CYCLEH, INSTRETH = 0xC00, 0xC02, 0xC80, 0xC82
MSECCTL, MSECSTAT, MSECFAULTS, MSECEXP, MSECGOT = 0x7C0, 0xFC0, 0xFC1, 0xFC2, 0xFC3
MCOUNTINHIBIT, MLPCTL, MLPSLEEP, MLPWAKE, MLPGATED = 0x320, 0x7C1, 0xFC4, 0xFC5, 0xFC6
MECCINJ, MECCCORR, MECCUNC = 0x7C2, 0xFC7, 0xFC8
PMPCFG0, PMPADDR0 = 0x3A0, 0x3B0
MPMPPOL = 0x7C8                        # project extension: PMP default-deny policy
# SAPMU (adaptive_power_ctrl.v)
MAPCTL, MAPCFG, MAPNPER, MAPWPER, MAPACK = 0x7C3, 0x7C4, 0x7C5, 0x7C6, 0x7C7
MAPSTAT, MAPCYCN, MAPCYCW, MAPCYCC, MAPTRANS = 0xFC9, 0xFCA, 0xFCB, 0xFCC, 0xFCD
EXC_INSTR_ACCESS, EXC_LOAD_ACCESS, EXC_STORE_ACCESS = 1, 5, 7
EXC_ECC_REG, EXC_ECC_MEM = 25, 26

EXC_INSTR_MISALIGNED, EXC_ILLEGAL, EXC_BREAKPOINT = 0, 2, 3
EXC_LOAD_MISALIGNED, EXC_STORE_MISALIGNED, EXC_ECALL_M, EXC_SECURITY = 4, 6, 11, 24


class Trap(Exception):
    def __init__(self, cause, tval=0):
        self.cause, self.tval = cause, tval


class ShadowStack:
    """security_unit.v"""

    def __init__(self, depth=16):
        self.depth = depth
        self.stack = [0] * depth
        self.ptr = self.count = self.lost = 0
        self.overflowed = 0
        self.enable, self.trap_mode = 1, 1
        self.strict = 0                 # msecctl[3]: strict overflow mode
        self.ovf_seen = self.last_ovf = 0
        self.faults = self.last_exp = self.last_got = 0

    def top(self):
        return self.stack[(self.ptr - 1) % self.depth]

    def bad(self, target):
        if self.count == 0:
            return bool(self.strict) or self.lost == 0
        return target != self.top()

    def ovf(self):
        """strict mode: a call with a full shadow stack is a violation"""
        return bool(self.strict) and self.count == self.depth

    def log_ovf(self, link, target):
        self.faults = (self.faults + 1) & M32
        self.last_exp, self.last_got = link, target
        self.ovf_seen = self.last_ovf = 1

    def commit(self, is_call, is_ret, link, target, fault):
        if not self.enable:
            return
        if is_call:
            if fault:                   # strict overflow in monitor mode
                self.log_ovf(link, target)
            self.stack[self.ptr] = link
            self.ptr = (self.ptr + 1) % self.depth
            if self.count == self.depth:
                self.overflowed = 1
                self.lost = (self.lost + 1) & 0xFFFF
            else:
                self.count += 1
        elif is_ret:
            empty = self.count == 0
            exp = 0 if empty else self.top()
            if not empty:
                self.ptr = (self.ptr - 1) % self.depth
                self.count -= 1
            elif self.lost:
                self.lost -= 1
            if fault:
                self.faults = (self.faults + 1) & M32
                self.last_exp, self.last_got = exp, target
                self.last_ovf = 0
            return

    def csr_write(self, v):
        self.enable, self.trap_mode, self.strict = v & 1, (v >> 1) & 1, (v >> 3) & 1
        if v & 4:
            self.ptr = self.count = self.lost = self.overflowed = self.faults = 0
            self.ovf_seen = self.last_ovf = 0

    def csr_read(self, addr):
        aw = self.depth.bit_length() - 1
        if addr == MSECCTL:
            return (self.strict << 3) | (self.trap_mode << 1) | self.enable
        if addr == MSECSTAT:
            return ((self.lost << 16) | (self.last_ovf << 10) | (self.ovf_seen << 9) |
                    (self.overflowed << 8) | self.count)
        if addr == MSECFAULTS:
            return self.faults
        if addr == MSECEXP:
            return self.last_exp
        if addr == MSECGOT:
            return self.last_got
        return None


class PMP:
    """pmp_unit.v: 4 entries, TOR / NA4 / NAPOT, lock bit applies to M-mode"""

    def __init__(self):
        self.cfg = [0] * 4
        self.addr = [0] * 4
        self.pol = 0                           # mpmppol: [0] DENY_DATA [1] DENY_EXEC [7] LOCK

    def match(self, a, n):
        wa = a >> 2
        mode = self.cfg[n] >> 3 & 3
        if mode == 1:
            lo = 0 if n == 0 else self.addr[n - 1]
            return lo <= wa < self.addr[n]
        if mode == 2:
            return wa == self.addr[n]
        if mode == 3:
            x = self.addr[n] ^ ((self.addr[n] + 1) & M32)
            return (wa | x) == (self.addr[n] | x)
        return False

    def allow(self, a, perm):                  # perm bit: 1 R, 2 W, 4 X
        for n in range(4):
            if self.match(a, n):
                return not (self.cfg[n] & 0x80) or bool(self.cfg[n] & perm)
        # no entry matches: allowed, unless the default-deny extension says otherwise
        deny = self.pol & 2 if perm == 4 else self.pol & 1
        return not deny

    def read(self, csr):
        if csr == PMPCFG0:
            return self.cfg[0] | self.cfg[1] << 8 | self.cfg[2] << 16 | self.cfg[3] << 24
        if csr == MPMPPOL:
            return self.pol
        return self.addr[csr - PMPADDR0]

    def write(self, csr, v):
        if csr == MPMPPOL:
            if not self.pol & 0x80:
                self.pol = v & 0x83
            return
        if csr == PMPCFG0:
            for n in range(4):
                if not self.cfg[n] & 0x80:
                    b = v >> (8 * n) & 0xFF
                    w = (b >> 1 & 1) & (b & 1)                 # W without R -> 0
                    self.cfg[n] = (b & 0x80) | (b & 0x18) | (b & 4) | (w << 1) | (b & 1)
        else:
            n = csr - PMPADDR0
            locked = self.cfg[n] & 0x80 or (n < 3 and self.cfg[n + 1] & 0x80 and
                                            (self.cfg[n + 1] >> 3 & 3) == 1)
            if not locked:
                self.addr[n] = v


class TestDevice:
    """the external-bus device of cpu_top_tb.v (address decoded by addr[7:0])"""

    def __init__(self, wait_states=2):
        self.wait = wait_states
        self.scratch = 0
        self.irq_ext = self.irq_sw = self.irq_timer = 0
        self.timer_cnt = self.timer_armed = 0
        self.done = False
        self.tohost = 0
        self.console = []

    def read(self, addr):
        off = addr & 0xFF
        return {0x08: self.irq_ext, 0x10: self.scratch, 0x14: self.irq_sw}.get(off, 0)

    def tick(self):
        """one clock edge of the timer countdown"""
        if self.timer_armed:
            if self.timer_cnt <= 1:
                self.irq_timer, self.timer_armed = 1, 0
            else:
                self.timer_cnt -= 1

    def write(self, addr, wdata, wstrb):
        """performed on the clock edge that ends the access (after tick)"""
        off = addr & 0xFF
        if off == 0x00:
            self.tohost, self.done = wdata, True
        elif off == 0x04:
            self.console.append(chr(wdata & 0xFF))
        elif off == 0x08:
            self.irq_ext = wdata & 1
        elif off == 0x0C:
            self.irq_timer, self.timer_cnt, self.timer_armed = 0, wdata, int(wdata != 0)
        elif off == 0x10:
            for b in range(4):
                if wstrb >> b & 1:
                    m = 0xFF << (8 * b)
                    self.scratch = (self.scratch & ~m) | (wdata & m)
        elif off == 0x14:
            self.irq_sw = wdata & 1


class CPU:
    def __init__(self, imem_words, imem_depth=1024, dmem_depth=1024, device=None, low_power=True,
                 custom=True, ecc=True, pmp=True, sapmu=True):
        self.imem = list(imem_words) + [0x13] * (imem_depth - len(imem_words))
        self.imem_depth, self.dmem_depth = imem_depth, dmem_depth
        self.dmem = [0] * dmem_depth
        self.dev = device or TestDevice()
        self.x = [0] * 32
        self.pc = 0
        self.mie_bit = self.mpie = 0
        self.mie = self.mtvec = self.mscratch = self.mepc = self.mcause = self.mtval = 0
        self.mcycle = self.minstret = 0
        self.sec = ShadowStack()
        self.log = []
        self.dev_write = None
        self.slot_cycles = 1
        # low-power CPU (cpu_power_ctrl.v, csr_unit.v)
        self.lp = low_power
        self.cx = custom                       # custom instructions (CUSTOM_EXT)
        # SEC-DED ECC (ECC): the model only tracks which DMEM words hold an
        # injected error (1 = single, 2 = double); stored data stays correct
        self.ecc = ecc
        self.meccinj = self.ecc_corr = self.ecc_unc = 0
        self.dmem_bad = {}
        self.pmp = PMP() if pmp else None      # memory protection (PMP)
        self.mcountinhibit = 0
        self.mlpctl = 0x06 if low_power else 0
        self.lp_sleep = self.lp_wake = self.lp_gated = 0
        self.wfi = False
        # SAPMU (adaptive_power_ctrl.v, exists with LOW_POWER = 1 and SAPMU = 1).
        # Modelled exactly while mapctl.EN = 0 (registers, WARL masks, LOCK,
        # status / counters constant). The adaptive policy itself (EN = 1) is
        # cycle-timing behaviour and is NOT modelled: enabling it stops the model.
        self.sap = low_power and sapmu
        self.sap_en = self.sap_lock = self.sap_risk = 0
        self.sap_cfg, self.sap_nper, self.sap_wper = 0x10, 0, 0

    # ---------------- CSRs ----------------
    def mip(self):
        return (self.dev.irq_ext << 11) | (self.dev.irq_timer << 7) | (self.dev.irq_sw << 3)

    def csr_read(self, a):
        if a == MSTATUS:
            return (3 << 11) | (self.mpie << 7) | (self.mie_bit << 3)
        if a == MISA:
            return 0x40000100
        if a == MIE:
            return self.mie
        if a == MTVEC:
            return self.mtvec
        if a == MSCRATCH:
            return self.mscratch
        if a == MEPC:
            return self.mepc
        if a == MCAUSE:
            return self.mcause
        if a == MTVAL:
            return self.mtval
        if a == MIP:
            return self.mip()
        if a in (MCYCLE, CYCLE):
            return self.mcycle & M32
        if a in (MCYCLEH, CYCLEH):
            return self.mcycle >> 32 & M32
        if a in (MINSTRET, INSTRET):
            return self.minstret & M32
        if a in (MINSTRETH, INSTRETH):
            return self.minstret >> 32 & M32
        if a in (0xF11, 0xF12, 0xF13, 0xF14):
            return 0
        if self.pmp and (a in (PMPCFG0, MPMPPOL) or PMPADDR0 <= a <= PMPADDR0 + 3):
            return self.pmp.read(a)
        if self.sap and MAPCTL <= a <= MAPACK:
            return {MAPCTL: (self.sap_risk << 2) | (self.sap_lock << 1) | self.sap_en,
                    MAPCFG: self.sap_cfg, MAPNPER: self.sap_nper, MAPWPER: self.sap_wper,
                    MAPACK: 0}[a]
        if self.sap and a == MAPSTAT:               # EN = 0: NORMAL, DIV = mlpctl.DIV, sleep allowed
            return (self.sap_lock << 6) | (1 << 4) | ((self.mlpctl >> 4 & 3) << 2)
        if self.sap and MAPCYCN <= a <= MAPTRANS:   # counters only run while EN = 1
            return 0
        if self.ecc and a in (MECCINJ, MECCCORR, MECCUNC):
            return {MECCINJ: self.meccinj, MECCCORR: self.ecc_corr, MECCUNC: self.ecc_unc}[a]
        if self.lp:
            lp = {MCOUNTINHIBIT: self.mcountinhibit, MLPCTL: self.mlpctl, MLPSLEEP: self.lp_sleep,
                  MLPWAKE: self.lp_wake, MLPGATED: self.lp_gated}
            if a in lp:
                return lp[a] & M32
        return self.sec.csr_read(a)          # None = CSR does not exist

    def csr_write(self, a, v):
        """returns True if the instruction-retired increment of minstret is overridden"""
        if a == MSTATUS:
            self.mie_bit, self.mpie = v >> 3 & 1, v >> 7 & 1
        elif a == MIE:
            self.mie = v & 0x888
        elif a == MTVEC:
            self.mtvec = v & 0xFFFFFFFD
        elif a == MSCRATCH:
            self.mscratch = v
        elif a == MEPC:
            self.mepc = v & 0xFFFFFFFC
        elif a == MCAUSE:
            self.mcause = v
        elif a == MTVAL:
            self.mtval = v
        # 64-bit counters: the RTL increments the whole counter and the CSR
        # write then replaces one half (so the other half still counts)
        elif a == MCYCLE:
            self.mcycle = ((self.mcycle + self.cy_on) & ~M32 & M64) | v
            return "cyc"
        elif a == MCYCLEH:
            self.mcycle = ((self.mcycle + self.cy_on) & M32) | (v << 32)
            return "cyc"
        elif a == MINSTRET:
            self.minstret = ((self.minstret + self.ir_on) & ~M32 & M64) | v
            return "ret"
        elif a == MINSTRETH:
            self.minstret = ((self.minstret + self.ir_on) & M32) | (v << 32)
            return "ret"
        elif a == MSECCTL:
            self.sec.csr_write(v)
        elif a == MCOUNTINHIBIT:
            self.mcountinhibit = v & 0x5
        elif self.pmp and (a in (PMPCFG0, MPMPPOL) or PMPADDR0 <= a <= PMPADDR0 + 3):
            self.pmp.write(a, v)
        elif self.sap and a == MAPCTL:
            r = v >> 2 & 3
            self.sap_risk = 2 if r == 3 else r
            if not self.sap_lock:
                self.sap_en, self.sap_lock = v & 1, v >> 1 & 1
            if self.sap_en:
                raise RuntimeError("SAPMU policy (mapctl.EN = 1) is not modelled by the ISS")
        elif self.sap and a in (MAPCFG, MAPNPER, MAPWPER):
            if not self.sap_lock:
                if a == MAPCFG:
                    self.sap_cfg = v & 0xFFFFFF3F
                elif a == MAPNPER:
                    self.sap_nper = v
                else:
                    self.sap_wper = v
        elif a == MECCINJ:
            self.meccinj = v & 3
        elif a == MLPCTL:
            self.mlpctl = v & 0x37
        return None

    # ---------------- memory ----------------
    def fetch(self):
        return self.imem[(self.pc >> 2) % self.imem_depth]

    @staticmethod
    def is_dmem(addr):
        return addr >> 28 == 0x2

    def bus_read(self, addr):
        if self.is_dmem(addr):
            return self.dmem[(addr >> 2) % self.dmem_depth], 0
        return self.dev.read(addr), self.dev.wait

    def bus_write(self, addr, wdata, wstrb):
        if self.is_dmem(addr):
            i = (addr >> 2) % self.dmem_depth
            for b in range(4):
                if wstrb >> b & 1:
                    m = 0xFF << (8 * b)
                    self.dmem[i] = (self.dmem[i] & ~m) | (wdata & m)
            return 0
        self.dev_write = (addr, wdata, wstrb)        # done at the end of the slot
        return self.dev.wait

    # ---------------- traps ----------------
    def take_trap(self, cause, tval, interrupt):
        self.mepc = self.pc
        self.mcause = (1 << 31 | cause) if interrupt else cause
        if not interrupt and cause in (EXC_ECC_REG, EXC_ECC_MEM):
            self.ecc_unc = (self.ecc_unc + 1) & M32
        self.mtval = 0 if interrupt else tval & M32
        self.mpie, self.mie_bit = self.mie_bit, 0
        base = self.mtvec & ~3
        self.log.append(f"T {self.pc:08x} {self.mcause:08x} {self.mtval:08x}")
        self.pc = (base + 4 * cause) & M32 if (interrupt and self.mtvec & 1) else base
        self.mcycle = (self.mcycle + self.cy_on) & M64
        self.slot_cycles = 1

    def pending_irq(self):
        if not self.mie_bit:
            return None
        p = self.mip() & self.mie
        if p == 0:
            return None
        if p & (1 << 11):
            return 11
        if p & (1 << 3):
            return 3
        return 7

    # ---------------- one instruction slot ----------------
    @property
    def cy_on(self):
        return 0 if (self.lp and self.mcountinhibit & 1) else 1

    @property
    def ir_on(self):
        return 0 if (self.lp and self.mcountinhibit & 4) else 1

    def step(self):
        self.dev_write = None
        self.wfi = False
        wake_before = (self.mip() & self.mie) != 0          # irq_pending during this cycle
        sleep_en = self.lp and self.mlpctl & 1
        irq = self.pending_irq()
        if irq is not None:
            self.take_trap(irq, 0, True)
        else:
            try:
                self.execute(self.fetch())
            except Trap as t:
                self.take_trap(t.cause, t.tval, False)
        # advance the bus device by the clock edges this slot took;
        # a device write happens on the last edge (it wins over the countdown)
        for _ in range(self.slot_cycles):
            self.dev.tick()
        if self.dev_write:
            self.dev.write(*self.dev_write)
        # (1) WFI sleep: the core clock stops until (mip & mie) != 0
        if self.wfi and sleep_en and not wake_before:
            while True:
                wake = (self.mip() & self.mie) != 0
                self.dev.tick()
                self.lp_sleep += 1
                self.lp_gated += 1
                if wake:
                    self.lp_wake += 1
                    break

    def execute(self, ins):
        x = self.x
        op = ins & 0x7F
        rd = ins >> 7 & 31
        f3 = ins >> 12 & 7
        rs1 = ins >> 15 & 31
        rs2 = ins >> 20 & 31
        f7 = ins >> 25
        a, b = x[rs1], x[rs2]
        imm_i = sx(ins >> 20, 12)
        pc = self.pc
        if self.pmp and not self.pmp.allow(pc, 4):
            raise Trap(EXC_INSTR_ACCESS, pc)          # PMP: highest priority
        npc = (pc + 4) & M32
        wb = None                      # value written to rd
        store = None                   # (addr, wdata, wstrb)
        cycles = 1
        self.slot_cycles = 1
        csr_side = None
        illegal = Trap(EXC_ILLEGAL, ins)

        def alu(fn, va, vb, sub_ok):
            if fn == 0:
                return (va - vb) & M32 if sub_ok else (va + vb) & M32
            if fn == 1:
                return (va << (vb & 31)) & M32
            if fn == 2:
                return int(s32(va) < s32(vb))
            if fn == 3:
                return int(va < vb)
            if fn == 4:
                return va ^ vb
            if fn == 5:
                return (s32(va) >> (vb & 31)) & M32 if f7 & 0x20 else va >> (vb & 31)
            if fn == 6:
                return va | vb
            return va & vb

        is_call = is_ret = False
        link_rd = rd in (1, 5)
        redirect = False

        if op == 0x33:                                        # R-type
            if not (f7 == 0 or (f7 == 0x20 and f3 in (0, 5))):
                raise illegal
            wb = alu(f3, a, b, f7 & 0x20)
        elif op == 0x13:                                      # I-type
            if (f3 == 1 and f7 != 0) or (f3 == 5 and f7 not in (0, 0x20)):
                raise illegal
            wb = alu(f3, a, imm_i & M32, False)
        elif op == 0x37:                                      # LUI
            wb = ins & 0xFFFFF000
        elif op == 0x17:                                      # AUIPC
            wb = (pc + (ins & 0xFFFFF000)) & M32
        elif op == 0x6F:                                      # JAL
            off = sx(((ins >> 31) << 20) | ((ins >> 12 & 0xFF) << 12) |
                     ((ins >> 20 & 1) << 11) | ((ins >> 21 & 0x3FF) << 1), 21)
            npc = (pc + off) & M32
            wb = (pc + 4) & M32
            redirect = True
            is_call = link_rd
        elif op == 0x67:                                      # JALR
            if f3 != 0:
                raise illegal
            npc = (a + imm_i) & M32 & ~1
            wb = (pc + 4) & M32
            redirect = True
            is_call = link_rd
            is_ret = rs1 in (1, 5) and not link_rd
        elif op == 0x63:                                      # branches
            if f3 in (2, 3):
                raise illegal
            take = {0: a == b, 1: a != b, 4: s32(a) < s32(b), 5: s32(a) >= s32(b),
                    6: a < b, 7: a >= b}[f3]
            if take:
                off = sx(((ins >> 31) << 12) | ((ins >> 7 & 1) << 11) |
                         ((ins >> 25 & 0x3F) << 5) | ((ins >> 8 & 0xF) << 1), 13)
                npc = (pc + off) & M32
                redirect = True
        elif op == 0x03:                                      # loads
            if f3 in (3, 6, 7):
                raise illegal
            addr = (a + imm_i) & M32
            if (f3 & 3 == 1 and addr & 1) or (f3 & 3 == 2 and addr & 3):
                raise Trap(EXC_LOAD_MISALIGNED, addr)
            if self.pmp and not self.pmp.allow(addr, 1):
                raise Trap(EXC_LOAD_ACCESS, addr)
            if self.ecc and self.is_dmem(addr):
                idx = (addr >> 2) % self.dmem_depth
                bad = self.dmem_bad.get(idx, 0)
                if bad == 2:
                    raise Trap(EXC_ECC_MEM, addr)         # uncorrectable
                if bad == 1:                              # corrected + scrubbed
                    self.ecc_corr = (self.ecc_corr + 1) & M32
                    del self.dmem_bad[idx]
            word, ws = self.bus_read(addr)
            cycles += ws
            sh = word >> (8 * (addr & 3))
            wb = {0: sx(sh, 8) & M32, 1: sx(sh, 16) & M32, 2: word,
                  4: sh & 0xFF, 5: sh & 0xFFFF}[f3]
        elif op == 0x23:                                      # stores
            if f3 & 4 or f3 == 3:
                raise illegal
            addr = (a + sx(((ins >> 25) << 5) | rd, 12)) & M32
            if (f3 == 1 and addr & 1) or (f3 == 2 and addr & 3):
                raise Trap(EXC_STORE_MISALIGNED, addr)
            if f3 == 0:
                wdata, wstrb = (b & 0xFF) * 0x01010101, 1 << (addr & 3)
            elif f3 == 1:
                wdata, wstrb = (b & 0xFFFF) * 0x00010001, 0b1100 if addr & 2 else 0b0011
            else:
                wdata, wstrb = b, 0xF
            store = (addr, wdata, wstrb)
            if self.pmp and not self.pmp.allow(addr, 2):
                raise Trap(EXC_STORE_ACCESS, addr)
            if (self.ecc and self.is_dmem(addr) and wstrb != 0xF and
                    self.dmem_bad.get((addr >> 2) % self.dmem_depth, 0) == 2):
                raise Trap(EXC_ECC_MEM, addr)             # read-modify-write of a bad word
        elif op == 0x0F:                                      # FENCE / FENCE.I
            if f3 not in (0, 1):
                raise illegal
        elif op == 0x73:                                      # SYSTEM
            if f3 == 0:
                if ins == 0x00000073:
                    raise Trap(EXC_ECALL_M, 0)
                if ins == 0x00100073:
                    raise Trap(EXC_BREAKPOINT, pc)
                if ins == 0x30200073:                         # MRET
                    npc = self.mepc
                    self.mie_bit, self.mpie = self.mpie, 1
                elif ins == 0x10500073:                       # WFI (sleep: see step)
                    self.wfi = True
                else:
                    raise illegal
            elif f3 == 4:
                raise illegal
            else:
                csr = ins >> 20
                old = self.csr_read(csr)
                src = rs1 if f3 & 4 else a
                wreq = (f3 & 3) == 1 or rs1 != 0
                if old is None or (wreq and csr >> 10 == 3):
                    raise illegal
                wb = old
                if wreq:
                    new = {1: src, 2: old | src, 3: old & ~src & M32}[f3 & 3]
                    csr_side = (csr, new)
        elif op == 0x0B and self.cx:                          # custom-0 (custom_unit.v)
            if not ((f3 <= 2 and f7 == 0) or (f3 in (3, 4) and f7 >> 1 == 0)):
                raise illegal
            if f3 == 0:                                       # mac
                wb = (x[rd] + a * b) & M32
            elif f3 == 1:                                     # crc16 (Modbus)
                crc = (a ^ (b & 0xFF)) & 0xFFFF
                for _ in range(8):
                    crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
                wb = crc
            elif f3 == 2:                                     # isqrt: 17 cycles
                wb = isqrt(a)
                cycles += 16
            else:                                             # min(u) / max(u)
                less = a < b if f7 & 1 else s32(a) < s32(b)
                wb = (a if less else b) if f3 == 3 else (b if less else a)
        else:
            raise illegal

        # ---- traps detected after decode (same priority as the RTL) ----
        if is_ret and self.sec.enable and self.sec.bad(npc):
            if self.sec.trap_mode:
                self.sec.commit(False, True, 0, npc, True)
                raise Trap(EXC_SECURITY, npc)
        if is_call and self.sec.enable and self.sec.ovf():
            if self.sec.trap_mode:                    # strict overflow: precise trap,
                self.sec.log_ovf((pc + 4) & M32, npc)  # the call does not execute
                raise Trap(EXC_SECURITY, npc)
        if redirect and npc & 3:
            raise Trap(EXC_INSTR_MISALIGNED, npc)

        # ---- commit ----
        sec_fault = self.sec.enable and ((is_ret and self.sec.bad(npc)) or
                                         (is_call and self.sec.ovf()))
        self.sec.commit(is_call, is_ret, (pc + 4) & M32, npc, sec_fault)
        if store:
            cycles += self.bus_write(*store)
            if self.ecc and self.is_dmem(store[0]):
                idx = (store[0] >> 2) % self.dmem_depth
                if store[2] != 0xF and self.dmem_bad.get(idx, 0) == 1:
                    self.ecc_corr = (self.ecc_corr + 1) & M32   # old word corrected
                self.dmem_bad.pop(idx, None)
                if self.meccinj:                                # error injection
                    self.dmem_bad[idx] = self.meccinj
                    self.meccinj = 0
        ovr = None
        cy_on, ir_on = self.cy_on, self.ir_on          # counter inhibit of THIS cycle
        if csr_side:
            ovr = self.csr_write(*csr_side)
        if wb is not None and rd != 0:
            x[rd] = wb & M32
        line = f"I {pc:08x} {ins:08x}"
        if wb is not None and rd != 0:
            line += f" x{rd}={wb & M32:08x}"
        if store:
            line += f" S {store[0]:08x} {store[1]:08x} {store[2]:x}"
        self.log.append(line)
        self.pc = npc
        if ovr != "ret":
            self.minstret = (self.minstret + ir_on) & M64
        if ovr != "cyc":
            self.mcycle = (self.mcycle + cycles * cy_on) & M64
        self.slot_cycles = cycles

    def run(self, max_slots=200000):
        n = 0
        while not self.dev.done and n < max_slots:
            self.step()
            n += 1
        return self.dev.done


def isqrt(v):
    """floor(sqrt(v)), the same digit-by-digit algorithm as custom_unit.v"""
    op, res = v, 0
    for cnt in range(16):
        one = 0x40000000 >> (2 * cnt)
        if op >= res + one:
            op -= res + one
            res = (res >> 1) + one
        else:
            res >>= 1
    return res


def load_mem(path):
    words = []
    for line in open(path):
        line = line.split("//")[0].strip()
        if line and not line.startswith("@"):
            words += [int(w, 16) for w in line.split()]
    return words


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mem")
    ap.add_argument("-o", "--log")
    ap.add_argument("--max", type=int, default=200000)
    ap.add_argument("--wait", type=int, default=2, help="wait states of the bus device")
    ap.add_argument("--lp", type=int, default=1, help="LOW_POWER build (1) or baseline (0)")
    ap.add_argument("--cx", type=int, default=1, help="CUSTOM_EXT build (1) or not (0)")
    ap.add_argument("--ecc", type=int, default=1, help="ECC build (1) or not (0)")
    ap.add_argument("--pmp", type=int, default=1, help="PMP build (1) or not (0)")
    ap.add_argument("--sapmu", type=int, default=1, help="SAPMU build (1) or not (0)")
    args = ap.parse_args()
    cpu = CPU(load_mem(args.mem), device=TestDevice(args.wait), low_power=bool(args.lp),
              custom=bool(args.cx), ecc=bool(args.ecc),
              pmp=bool(args.pmp), sapmu=bool(args.sapmu))
    done = cpu.run(args.max)
    if args.log:
        open(args.log, "w").write("\n".join(cpu.log) + "\n")
    print("".join(cpu.dev.console), end="")
    print(f"\nISS: {'finished' if done else 'TIMEOUT'}  tohost={cpu.dev.tohost:#x}  "
          f"slots={len(cpu.log)}  minstret={cpu.minstret}  mcycle={cpu.mcycle}")
    sys.exit(0 if done and cpu.dev.tohost == 1 else 1)


if __name__ == "__main__":
    main()
