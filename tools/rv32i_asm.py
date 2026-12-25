#!/usr/bin/env python3
"""
rv32i_asm.py - small two-pass RV32I + Zicsr assembler for this project.

Usage:
    python rv32i_asm.py program.s                -> program.mem + program.lst
    python rv32i_asm.py program.s -o out.mem

Output .mem : one 32-bit word per line, for Verilog $readmemh
              (Vivado copies .mem files into the simulation folder).
Output .lst : address, machine code and source line (for debugging).

Supports
  * all RV32I instructions, FENCE/FENCE.I, ECALL, EBREAK, MRET, WFI
  * custom instructions: mac crc16 isqrt min minu max maxu (custom-0 opcode)
  * CSRRW/CSRRS/CSRRC/CSRRWI/CSRRSI/CSRRCI with CSR names (mstatus, mepc, ...)
  * pseudo-instructions: nop li la mv not neg seqz snez sltz sgtz
        j jal(label) jr jalr(rs) ret call
        beqz bnez blez bgez bltz bgtz bgt ble bgtu bleu
        csrr csrw csrs csrc csrwi csrsi csrci
  * directives: .equ NAME, value   .word ...   .asciz/.ascii/.string "text"   .byte ...
               .text/.globl (ignored)
               .include "file"     (textual include, path relative to the source)
  * print "text
"  - SoC helper: prints a string on the UART. Expands to
               (lui a0 / addi a0 / jal ra, putw) per 4 characters, so the
               program must contain a 'putw' routine (see programs/soc_lib.s).
               Clobbers a0, ra and whatever putw uses.
  * comments with  #  ;  //
  * expressions: numbers (dec/hex/bin/'c'), labels, .equ names, + - * << >> | &
"""

import argparse
import ast
import operator
import os
import re
import sys

# ----------------------------------------------------------------------------
# Registers / CSRs
# ----------------------------------------------------------------------------

ABI = ["zero", "ra", "sp", "gp", "tp", "t0", "t1", "t2",
       "s0", "s1", "a0", "a1", "a2", "a3", "a4", "a5",
       "a6", "a7", "s2", "s3", "s4", "s5", "s6", "s7",
       "s8", "s9", "s10", "s11", "t3", "t4", "t5", "t6"]

REGS = {name: i for i, name in enumerate(ABI)}
REGS.update({f"x{i}": i for i in range(32)})
REGS["fp"] = 8

CSRS = {
    "mstatus": 0x300, "misa": 0x301, "mie": 0x304, "mtvec": 0x305,
    "mscratch": 0x340, "mepc": 0x341, "mcause": 0x342, "mtval": 0x343,
    "mip": 0x344, "mcycle": 0xB00, "minstret": 0xB02, "mcycleh": 0xB80,
    "minstreth": 0xB82, "cycle": 0xC00, "instret": 0xC02, "cycleh": 0xC80,
    "instreth": 0xC82, "mvendorid": 0xF11, "marchid": 0xF12,
    "mimpid": 0xF13, "mhartid": 0xF14,
    # security unit (hardware shadow stack)
    "msecctl": 0x7C0, "msecstat": 0xFC0, "msecfaults": 0xFC1,
    "msecexp": 0xFC2, "msecgot": 0xFC3,
    # low-power CPU
    "mcountinhibit": 0x320, "mlpctl": 0x7C1, "mlpsleep": 0xFC4, "mlpwake": 0xFC5,
    "mlpgated": 0xFC6,
    # SEC-DED ECC
    "meccinj": 0x7C2, "mecccorr": 0xFC7, "meccunc": 0xFC8,
    # memory protection (PMP)
    "pmpcfg0": 0x3A0, "pmpaddr0": 0x3B0, "pmpaddr1": 0x3B1, "pmpaddr2": 0x3B2, "pmpaddr3": 0x3B3,
    "mpmppol": 0x7C8,                     # project extension: PMP default-deny policy
    # SAPMU: safety-aware adaptive power / reliability manager
    "mapctl": 0x7C3, "mapcfg": 0x7C4, "mapnper": 0x7C5, "mapwper": 0x7C6, "mapack": 0x7C7,
    "mapstat": 0xFC9, "mapcycn": 0xFCA, "mapcycw": 0xFCB, "mapcycc": 0xFCC, "maptrans": 0xFCD,
}

# ----------------------------------------------------------------------------
# Instruction tables
# ----------------------------------------------------------------------------

R_TYPE = {  # name: (funct7, funct3)
    "add": (0x00, 0), "sub": (0x20, 0), "sll": (0x00, 1), "slt": (0x00, 2),
    "sltu": (0x00, 3), "xor": (0x00, 4), "srl": (0x00, 5), "sra": (0x20, 5),
    "or": (0x00, 6), "and": (0x00, 7),
}
I_ALU = {"addi": 0, "slti": 2, "sltiu": 3, "xori": 4, "ori": 6, "andi": 7}
I_SHIFT = {"slli": (0x00, 1), "srli": (0x00, 5), "srai": (0x20, 5)}
LOADS = {"lb": 0, "lh": 1, "lw": 2, "lbu": 4, "lhu": 5}
STORES = {"sb": 0, "sh": 1, "sw": 2}
BRANCHES = {"beq": 0, "bne": 1, "blt": 4, "bge": 5, "bltu": 6, "bgeu": 7}
CSR_OPS = {"csrrw": 1, "csrrs": 2, "csrrc": 3, "csrrwi": 5, "csrrsi": 6, "csrrci": 7}
# custom-0 application-specific instructions (custom_unit.v): name: (funct7, funct3)
CUSTOM = {"mac": (0x00, 0), "crc16": (0x00, 1), "min": (0x00, 3), "minu": (0x01, 3),
          "max": (0x00, 4), "maxu": (0x01, 4)}
OP_CUSTOM0 = 0x0B

FIXED = {"ecall": 0x00000073, "ebreak": 0x00100073, "mret": 0x30200073,
         "wfi": 0x10500073, "fence": 0x0FF0000F, "fence.i": 0x0000100F}

OP_LUI, OP_AUIPC, OP_JAL, OP_JALR = 0x37, 0x17, 0x6F, 0x67
OP_BRANCH, OP_LOAD, OP_STORE = 0x63, 0x03, 0x23
OP_IMM, OP_REG, OP_SYSTEM = 0x13, 0x33, 0x73


class AsmError(Exception):
    pass


# ----------------------------------------------------------------------------
# Expression evaluation (safe: only numbers, names and a few operators)
# ----------------------------------------------------------------------------

_BINOPS = {ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul,
           ast.LShift: operator.lshift, ast.RShift: operator.rshift,
           ast.BitOr: operator.or_, ast.BitAnd: operator.and_,
           ast.BitXor: operator.xor, ast.FloorDiv: operator.floordiv}


def eval_expr(text, symbols):
    text = text.strip()
    # character literals: 'A'  '\n'
    text = re.sub(r"'(\\?.)'",
                  lambda m: str(ord(bytes(m.group(1), "utf-8").decode("unicode_escape"))),
                  text)
    text = text.replace(".", "_DOT_")

    def ev(node):
        if isinstance(node, ast.Expression):
            return ev(node.body)
        if isinstance(node, ast.Constant) and isinstance(node.value, int):
            return node.value
        if isinstance(node, ast.Name):
            name = node.id.replace("_DOT_", ".")
            if name in symbols:
                return symbols[name]
            raise AsmError(f"undefined symbol '{name}'")
        if isinstance(node, ast.UnaryOp) and isinstance(node.op, (ast.USub, ast.UAdd, ast.Invert)):
            v = ev(node.operand)
            return -v if isinstance(node.op, ast.USub) else (~v if isinstance(node.op, ast.Invert) else v)
        if isinstance(node, ast.BinOp) and type(node.op) in _BINOPS:
            return _BINOPS[type(node.op)](ev(node.left), ev(node.right))
        raise AsmError(f"bad expression '{text}'")

    try:
        tree = ast.parse(text, mode="eval")
    except SyntaxError:
        raise AsmError(f"bad expression '{text}'")
    return ev(tree)


# ----------------------------------------------------------------------------
# Encoders
# ----------------------------------------------------------------------------

def check_signed(value, bits, what):
    lo, hi = -(1 << (bits - 1)), (1 << (bits - 1)) - 1
    if not lo <= value <= hi:
        raise AsmError(f"{what} {value} out of range [{lo}, {hi}]")


def enc_r(f7, rs2, rs1, f3, rd, op):
    return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def enc_i(imm, rs1, f3, rd, op):
    check_signed(imm, 12, "immediate")
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def enc_s(imm, rs2, rs1, f3, op):
    check_signed(imm, 12, "store offset")
    imm &= 0xFFF
    return ((imm >> 5) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | ((imm & 0x1F) << 7) | op


def enc_b(off, rs2, rs1, f3):
    if off & 1:
        raise AsmError(f"branch offset {off} not even")
    check_signed(off, 13, "branch offset")
    o = off & 0x1FFF
    return (((o >> 12) & 1) << 31) | (((o >> 5) & 0x3F) << 25) | (rs2 << 20) | (rs1 << 15) | \
           (f3 << 12) | (((o >> 1) & 0xF) << 8) | (((o >> 11) & 1) << 7) | OP_BRANCH


def enc_u(imm20, rd, op):
    return ((imm20 & 0xFFFFF) << 12) | (rd << 7) | op


def enc_j(off, rd):
    if off & 1:
        raise AsmError(f"jump offset {off} not even")
    check_signed(off, 21, "jump offset")
    o = off & 0x1FFFFF
    return (((o >> 20) & 1) << 31) | (((o >> 1) & 0x3FF) << 21) | (((o >> 11) & 1) << 20) | \
           (((o >> 12) & 0xFF) << 12) | (rd << 7) | OP_JAL


def hi_lo(value):
    """Split a 32-bit value for LUI/ADDI (lo is sign-extended by ADDI)."""
    value &= 0xFFFFFFFF
    lo = value & 0xFFF
    if lo & 0x800:
        lo -= 0x1000
    hi = ((value - lo) >> 12) & 0xFFFFF
    return hi, lo


# ----------------------------------------------------------------------------
# Assembler
# ----------------------------------------------------------------------------

class Assembler:

    def __init__(self):
        self.symbols = {}
        self.items = []      # (addr, mnemonic, args, source_line, line_no, size)
        self.cur_size = 1

    # ---------------------------------------------------------------- parsing
    @staticmethod
    def strip_comment(line):
        out, quote = [], None
        i = 0
        while i < len(line):
            c = line[i]
            if quote:
                if c == "\\":                       # keep escaped char
                    out.append(c)
                    i += 1
                    c = line[i] if i < len(line) else ""
                elif c == quote:
                    quote = None
            elif c in "'\"":
                quote = c
            if not quote:
                if c in "#;":
                    break
                if line.startswith("//", i):
                    break
            out.append(c)
            i += 1
        return "".join(out).strip()

    @staticmethod
    def split_args(text):
        # split on commas, but not inside '...' or "..." (char / string literals)
        if not text.strip():
            return []
        out, cur, quote, i = [], [], None, 0
        while i < len(text):
            c = text[i]
            if quote:
                cur.append(c)
                if c == "\\" and i + 1 < len(text):
                    cur.append(text[i + 1])
                    i += 1
                elif c == quote:
                    quote = None
            elif c in "'\"":
                quote = c
                cur.append(c)
            elif c == ",":
                out.append("".join(cur).strip())
                cur = []
            else:
                cur.append(c)
            i += 1
        out.append("".join(cur).strip())
        return out

    def reg(self, name):
        name = name.strip().lower()
        if name not in REGS:
            raise AsmError(f"unknown register '{name}'")
        return REGS[name]

    def csr(self, name):
        key = name.strip().lower()
        if key in CSRS:
            return CSRS[key]
        return eval_expr(name, self.symbols) & 0xFFF

    def value(self, text):
        return eval_expr(text, self.symbols)

    def mem_operand(self, text):
        m = re.fullmatch(r"(.*)\(\s*([\w]+)\s*\)", text.strip())
        if not m:
            raise AsmError(f"expected offset(reg), got '{text}'")
        off = m.group(1).strip() or "0"
        return self.value(off), self.reg(m.group(2))

    # ---------------------------------------------------------------- sizing
    def li_size(self, expr):
        try:
            v = eval_expr(expr, self.symbols)
        except AsmError:
            return 2
        return 1 if -2048 <= v <= 2047 else 2

    @staticmethod
    def string_bytes(literal, nul):
        literal = literal.strip()
        if len(literal) < 2 or literal[0] != '"' or literal[-1] != '"':
            raise AsmError(f'expected a "string", got {literal}')
        data = bytes(literal[1:-1], "utf-8").decode("unicode_escape").encode("latin-1")
        if nul:
            data += bytes([0])
        while len(data) % 4:
            data += bytes([0])
        return [int.from_bytes(data[i:i + 4], "little") for i in range(0, len(data), 4)]

    @staticmethod
    def string_chunks(literal):
        """'"text"' -> list of little-endian 32-bit words, 4 chars each."""
        literal = literal.strip()
        if len(literal) < 2 or literal[0] != '"' or literal[-1] != '"':
            raise AsmError(f'print expects a "string", got {literal}')
        data = bytes(literal[1:-1], "utf-8").decode("unicode_escape").encode("latin-1")
        return [int.from_bytes(data[i:i + 4], "little") for i in range(0, len(data), 4)]

    def size_of(self, mnem, args):
        if mnem == "print":
            return 3 * len(self.string_chunks(args[0]))
        if mnem == "li":
            return self.li_size(args[1])
        if mnem in ("la", "call_far"):
            return 2
        if mnem == ".word":
            return len(args)
        if mnem in (".asciz", ".string"):
            return len(self.string_bytes(args[0], True))
        if mnem == ".ascii":
            return len(self.string_bytes(args[0], False))
        if mnem == ".byte":
            return (len(args) + 3) // 4
        return 1

    # ---------------------------------------------------------------- pass 1
    def pass1(self, lines):
        addr = 0
        for no, raw in enumerate(lines, 1):
            line = self.strip_comment(raw)
            while True:
                m = re.match(r"^([A-Za-z_.$][\w.$]*)\s*:\s*(.*)$", line)
                if not m:
                    break
                label = m.group(1)
                if label in self.symbols:
                    raise AsmError(f"line {no}: duplicate label '{label}'")
                self.symbols[label] = addr
                line = m.group(2)
            if not line:
                continue
            parts = line.split(None, 1)
            mnem = parts[0].lower()
            if mnem in ("print", ".asciz", ".ascii", ".string"):   # keep the quoted string whole
                args = [parts[1] if len(parts) > 1 else ""]
            else:
                args = self.split_args(parts[1] if len(parts) > 1 else "")
            if mnem in (".text", ".globl", ".global", ".section", ".align"):
                continue
            if mnem in (".equ", ".set"):
                if len(args) != 2:
                    raise AsmError(f"line {no}: .equ NAME, value")
                try:
                    self.symbols[args[0]] = eval_expr(args[1], self.symbols)
                except AsmError as e:
                    raise AsmError(f"line {no}: {e}")
                continue
            try:
                size = self.size_of(mnem, args)
            except (AsmError, IndexError) as e:
                raise AsmError(f"line {no}: {e}")
            self.items.append((addr, mnem, args, raw.rstrip(), no, size))
            addr += 4 * size

    # ---------------------------------------------------------------- pass 2
    def encode(self, addr, mnem, a):
        rel = lambda target: self.value(target) - addr

        if mnem == ".word":
            return [self.value(x) & 0xFFFFFFFF for x in a]
        if mnem in (".asciz", ".string"):
            return self.string_bytes(a[0], True)
        if mnem == ".ascii":
            return self.string_bytes(a[0], False)
        if mnem == ".byte":
            vals = [self.value(x) & 0xFF for x in a]
            vals += [0] * ((-len(vals)) % 4)
            return [int.from_bytes(bytes(vals[i:i+4]), "little") for i in range(0, len(vals), 4)]
        if mnem in FIXED:
            return [FIXED[mnem]]
        if mnem in R_TYPE:
            f7, f3 = R_TYPE[mnem]
            return [enc_r(f7, self.reg(a[2]), self.reg(a[1]), f3, self.reg(a[0]), OP_REG)]
        if mnem in CUSTOM:
            f7, f3 = CUSTOM[mnem]
            return [enc_r(f7, self.reg(a[2]), self.reg(a[1]), f3, self.reg(a[0]), OP_CUSTOM0)]
        if mnem == "isqrt":
            return [enc_r(0x00, 0, self.reg(a[1]), 2, self.reg(a[0]), OP_CUSTOM0)]
        if mnem in I_ALU:
            return [enc_i(self.value(a[2]), self.reg(a[1]), I_ALU[mnem], self.reg(a[0]), OP_IMM)]
        if mnem in I_SHIFT:
            f7, f3 = I_SHIFT[mnem]
            sh = self.value(a[2])
            if not 0 <= sh <= 31:
                raise AsmError(f"shift amount {sh} out of range")
            return [enc_r(f7, sh, self.reg(a[1]), f3, self.reg(a[0]), OP_IMM)]
        if mnem in LOADS:
            off, rs1 = self.mem_operand(a[1])
            return [enc_i(off, rs1, LOADS[mnem], self.reg(a[0]), OP_LOAD)]
        if mnem in STORES:
            off, rs1 = self.mem_operand(a[1])
            return [enc_s(off, self.reg(a[0]), rs1, STORES[mnem], OP_STORE)]
        if mnem in BRANCHES:
            return [enc_b(rel(a[2]), self.reg(a[1]), self.reg(a[0]), BRANCHES[mnem])]
        if mnem == "lui":
            return [enc_u(self.value(a[1]), self.reg(a[0]), OP_LUI)]
        if mnem == "auipc":
            return [enc_u(self.value(a[1]), self.reg(a[0]), OP_AUIPC)]
        if mnem == "jal":
            if len(a) == 1:
                return [enc_j(rel(a[0]), 1)]
            return [enc_j(rel(a[1]), self.reg(a[0]))]
        if mnem == "jalr":
            if len(a) == 1:                                   # jalr rs
                return [enc_i(0, self.reg(a[0]), 0, 1, OP_JALR)]
            if len(a) == 2:                                   # jalr rd, off(rs1)
                off, rs1 = self.mem_operand(a[1])
                return [enc_i(off, rs1, 0, self.reg(a[0]), OP_JALR)]
            return [enc_i(self.value(a[2]), self.reg(a[1]), 0, self.reg(a[0]), OP_JALR)]
        if mnem in CSR_OPS:
            f3 = CSR_OPS[mnem]
            src = self.value(a[2]) & 0x1F if f3 >= 5 else self.reg(a[2])
            return [(self.csr(a[1]) << 20) | (src << 15) | (f3 << 12) | (self.reg(a[0]) << 7) | OP_SYSTEM]

        # ------------------------------------------------ pseudo-instructions
        if mnem == "nop":
            return [enc_i(0, 0, 0, 0, OP_IMM)]
        if mnem == "li":
            rd, v = self.reg(a[0]), self.value(a[1])
            if self.cur_size == 1:          # size fixed in pass 1
                return [enc_i(v, 0, 0, rd, OP_IMM)]
            hi, lo = hi_lo(v)
            return [enc_u(hi, rd, OP_LUI), enc_i(lo, rd, 0, rd, OP_IMM)]
        if mnem == "print":
            if "putw" not in self.symbols:
                raise AsmError("print needs a 'putw' routine (include soc_lib.s)")
            codes = []
            for i, word in enumerate(self.string_chunks(a[0])):
                hi, lo = hi_lo(word)
                jal_addr = addr + 4 * (3 * i + 2)
                codes += [enc_u(hi, 10, OP_LUI), enc_i(lo, 10, 0, 10, OP_IMM),
                          enc_j(self.symbols["putw"] - jal_addr, 1)]
            return codes
        if mnem == "la":
            rd = self.reg(a[0])
            hi, lo = hi_lo(self.value(a[1]))
            return [enc_u(hi, rd, OP_LUI), enc_i(lo, rd, 0, rd, OP_IMM)]
        if mnem == "mv":
            return [enc_i(0, self.reg(a[1]), 0, self.reg(a[0]), OP_IMM)]
        if mnem == "not":
            return [enc_i(-1, self.reg(a[1]), 4, self.reg(a[0]), OP_IMM)]
        if mnem == "neg":
            return [enc_r(0x20, self.reg(a[1]), 0, 0, self.reg(a[0]), OP_REG)]
        if mnem == "seqz":
            return [enc_i(1, self.reg(a[1]), 3, self.reg(a[0]), OP_IMM)]
        if mnem == "snez":
            return [enc_r(0, self.reg(a[1]), 0, 3, self.reg(a[0]), OP_REG)]
        if mnem == "sltz":
            return [enc_r(0, 0, self.reg(a[1]), 2, self.reg(a[0]), OP_REG)]
        if mnem == "sgtz":
            return [enc_r(0, self.reg(a[1]), 0, 2, self.reg(a[0]), OP_REG)]
        if mnem == "j":
            return [enc_j(rel(a[0]), 0)]
        if mnem == "call":
            return [enc_j(rel(a[0]), 1)]
        if mnem == "jr":
            return [enc_i(0, self.reg(a[0]), 0, 0, OP_JALR)]
        if mnem == "ret":
            return [enc_i(0, 1, 0, 0, OP_JALR)]
        zero_br = {"beqz": ("beq", False), "bnez": ("bne", False), "bltz": ("blt", False),
                   "bgez": ("bge", False), "blez": ("bge", True), "bgtz": ("blt", True)}
        if mnem in zero_br:
            base, swap = zero_br[mnem]
            rs = self.reg(a[0])
            rs1, rs2 = (0, rs) if swap else (rs, 0)
            return [enc_b(rel(a[1]), rs2, rs1, BRANCHES[base])]
        swap_br = {"bgt": "blt", "ble": "bge", "bgtu": "bltu", "bleu": "bgeu"}
        if mnem in swap_br:
            return [enc_b(rel(a[2]), self.reg(a[0]), self.reg(a[1]), BRANCHES[swap_br[mnem]])]
        if mnem == "csrr":
            return [(self.csr(a[1]) << 20) | (2 << 12) | (self.reg(a[0]) << 7) | OP_SYSTEM]
        csr_short = {"csrw": 1, "csrs": 2, "csrc": 3, "csrwi": 5, "csrsi": 6, "csrci": 7}
        if mnem in csr_short:
            f3 = csr_short[mnem]
            src = self.value(a[1]) & 0x1F if f3 >= 5 else self.reg(a[1])
            return [(self.csr(a[0]) << 20) | (src << 15) | (f3 << 12) | OP_SYSTEM]

        raise AsmError(f"unknown instruction '{mnem}'")

    def pass2(self):
        words, listing = [], []
        for addr, mnem, args, src, no, size in self.items:
            self.cur_size = size
            try:
                codes = self.encode(addr, mnem, args)
            except (AsmError, IndexError, ValueError) as e:
                raise AsmError(f"line {no}: {e}  ->  {src.strip()}")
            for i, c in enumerate(codes):
                words.append(c)
                listing.append(f"{addr + 4 * i:08x}:  {c:08x}    {src if i == 0 else ''}")
        return words, listing

    def assemble(self, text):
        self.pass1(text.splitlines())
        return self.pass2()


def load_source(path, depth=0):
    """Read a source file, expanding  .include "file"  lines."""
    if depth > 8:
        raise AsmError("include nesting too deep")
    base = os.path.dirname(os.path.abspath(path))
    out = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            m = re.match(r'\s*\.include\s+"([^"]+)"', line)
            if m:
                out.append(load_source(os.path.join(base, m.group(1)), depth + 1))
            else:
                out.append(line.rstrip("\n"))
    return "\n".join(out)


def main():
    ap = argparse.ArgumentParser(description="RV32I assembler -> $readmemh hex")
    ap.add_argument("source")
    ap.add_argument("-o", "--output", help="output .mem (default: <source>.mem)")
    args = ap.parse_args()

    out = args.output or re.sub(r"\.[sS]$", "", args.source) + ".mem"
    lst = re.sub(r"\.(mem|hex)$", "", out) + ".lst"

    try:
        text = load_source(args.source)
        words, listing = Assembler().assemble(text)
    except AsmError as e:
        print(f"{args.source}: error: {e}", file=sys.stderr)
        sys.exit(1)

    with open(out, "w") as f:
        f.write("\n".join(f"{w:08x}" for w in words) + "\n")
    with open(lst, "w") as f:
        f.write("\n".join(listing) + "\n")
    print(f"{args.source}: {len(words)} words -> {out}")


if __name__ == "__main__":
    main()
